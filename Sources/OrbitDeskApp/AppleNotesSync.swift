import AppKit
import Foundation
import OrbitDeskCore

struct RemoteAppleNoteSummary: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let folderName: String
    let modifiedAt: Date
    let isLocked: Bool
}

private struct RemoteAppleNoteFetchResult: Decodable, Sendable {
    let found: Bool
    let locked: Bool?
    let id: String?
    let name: String?
    let body: String?
    let modifiedMs: Double?
}

private struct RemoteAppleNoteWriteResult: Decodable, Sendable {
    let found: Bool?
    let locked: Bool?
    let id: String?
    let name: String?
    let modifiedMs: Double?
}

private struct RemoteAppleNoteListEntry: Decodable, Sendable {
    let id: String
    let name: String
    let folderName: String
    let modifiedMs: Double
    let isLocked: Bool
}

/// Opt-in per-note two-way sync and importer for macOS Apple Notes (`Notes.app`) via safe JXA (`osascript -l JavaScript`).
/// Unlinked OrbitDesk notes remain 100% standalone local Markdown files and never touch Apple Notes.
@MainActor
@Observable
final class AppleNotesSync {
    static let dedicatedFolderName = "OrbitDesk"

    private var operations = 0
    var isBusy: Bool { operations > 0 || !syncingNotePaths.isEmpty }
    var syncingNotePaths: Set<String> = []
    var lastStatus: String = ""
    var showImportSheet: Bool = false

    private var pendingSaveTasks: [String: Task<Void, Never>] = [:]

    func linkedNoteCount(in notes: [NoteItem]) -> Int {
        notes.filter(\.isLinkedToAppleNotes).count
    }

    func isSyncing(_ relativePath: String) -> Bool {
        syncingNotePaths.contains(relativePath)
    }

    /// Schedules a debounced push/sync when the user saves edits to an already-linked note.
    func hasPendingSave(_ path: String) -> Bool { pendingSaveTasks[path] != nil }

    func cancelPending() {
        for task in pendingSaveTasks.values { task.cancel() }
        pendingSaveTasks.removeAll()
    }

    func scheduleSyncIfLinked(for note: NoteItem, model: AppModel) {
        guard note.isLinkedToAppleNotes else { return }
        let path = note.relativePath
        pendingSaveTasks[path]?.cancel()
        pendingSaveTasks[path] = Task { [weak self, weak model] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, let self, let model else { return }
            self.pendingSaveTasks[path] = nil
            guard let latest = model.notes.first(where: { $0.relativePath == path }),
                  latest.isLinkedToAppleNotes else { return }
            await self.syncNote(latest, model: model, quietSuccess: true)
        }
    }

    /// Links a standalone OrbitDesk note to a newly created Apple Note inside the `OrbitDesk` folder.
    func linkNote(_ note: NoteItem, model: AppModel) async {
        guard !note.isLinkedToAppleNotes else {
            await syncNote(note, model: model, quietSuccess: false)
            return
        }
        let path = note.relativePath
        guard !model.loadingWorkbench, model.notes.contains(note) else { return }
        guard syncingNotePaths.insert(path).inserted else {
            scheduleSyncIfLinked(for: note, model: model)
            return
        }
        defer { syncingNotePaths.remove(path) }

        do {
            let html = AppleNotesCodec.markdownToAppleNotesHTML(
                title: note.title,
                body: note.body,
                assetBaseDirectory: model.preferences.workspaceDirectory
            )
            let created = try await Self.createAppleNote(folderName: Self.dedicatedFolderName, htmlBody: html)
            guard !Task.isCancelled, model.notes.contains(note) else {
                model.globalError = "关联期间笔记已改变，请检查备忘录中生成的副本。"
                return
            }
            guard let newId = created.id, !newId.isEmpty else {
                throw CoreError("Apple 备忘录未返回新笔记 ID。")
            }
            let syncedDate = created.modifiedMs.map { Date(timeIntervalSince1970: $0 / 1000.0) } ?? Date()

            var linked = model.notes.first(where: { $0.relativePath == path }) ?? note
            linked.appleNoteId = newId
            linked.appleNoteSyncedAt = syncedDate
            linked.updatedAt = syncedDate
            model.persistSyncedNote(linked)
            lastStatus = "已关联到备忘录「\(Self.dedicatedFolderName)」"
            model.statusBanner = "已关联「\(linked.title)」到 Apple 备忘录「\(Self.dedicatedFolderName)」文件夹"
        } catch {
            model.globalError = Self.localizeError(error)
        }
    }

    /// Unlinks a note from Apple Notes locally (keeps the Apple Note intact and leaves the local Markdown note standalone).
    func unlinkNote(_ note: NoteItem, model: AppModel) {
        pendingSaveTasks[note.relativePath]?.cancel()
        pendingSaveTasks.removeValue(forKey: note.relativePath)
        var updated = model.notes.first(where: { $0.relativePath == note.relativePath }) ?? note
        updated.appleNoteId = nil
        updated.appleNoteSyncedAt = nil
        model.persistSyncedNote(updated)
        model.statusBanner = "已取消「\(updated.title)」的备忘录关联（Apple 备忘录原稿已保留）"
    }

    /// Two-way timestamp-safe sync for a single linked note (with conflict copy protection).
    func syncNote(_ note: NoteItem, model: AppModel, quietSuccess: Bool = false) async {
        guard let appleId = note.appleNoteId, !appleId.isEmpty else { return }
        let path = note.relativePath
        guard !model.loadingWorkbench, model.notes.contains(note) else { return }
        guard syncingNotePaths.insert(path).inserted else {
            scheduleSyncIfLinked(for: note, model: model)
            return
        }
        defer { syncingNotePaths.remove(path) }

        do {
            let currentLocal = model.notes.first(where: { $0.relativePath == path }) ?? note
            let remote = try await Self.fetchAppleNote(id: appleId)

            guard !Task.isCancelled, model.unsavedNotePath != path, model.recoveredNoteDrafts[path] == nil, model.notes.contains(currentLocal) else { return }
            if !remote.found {
                throw CoreError("关联的备忘录已不存在，已暂停同步。可取消关联后重新关联。")
            }

            if remote.locked == true {
                throw CoreError("备忘录「\(currentLocal.title)」已加密上锁，macOS 系统禁止外部读取或修改上锁备忘录。")
            }

            let remoteHTML = remote.body ?? ""
            let remoteName = remote.name ?? currentLocal.title
            let remoteModified = remote.modifiedMs.map { Date(timeIntervalSince1970: $0 / 1000.0) } ?? Date()
            let converted = AppleNotesCodec.appleNotesHTMLToMarkdown(
                html: remoteHTML, fallbackTitle: remoteName, localBody: currentLocal.body,
                assetBaseDirectory: model.preferences.workspaceDirectory
            )

            let decision = AppleNotesCodec.decideSync(
                localTitle: currentLocal.title,
                localBody: currentLocal.body,
                localUpdatedAt: currentLocal.updatedAt,
                remoteTitle: converted.title,
                remoteBody: converted.body,
                remoteUpdatedAt: remoteModified,
                lastSyncedAt: currentLocal.appleNoteSyncedAt
            )

            switch decision {
            case .upToDate:
                var updated = currentLocal
                updated.appleNoteSyncedAt = max(currentLocal.updatedAt, remoteModified)
                model.persistSyncedNote(updated)
                lastStatus = "已是最新"
                if !quietSuccess {
                    model.statusBanner = "「\(currentLocal.title)」与 Apple 备忘录内容一致"
                }

            case .pushToAppleNotes:
                let html = AppleNotesCodec.markdownToAppleNotesHTML(
                    title: currentLocal.title,
                    body: currentLocal.body,
                    assetBaseDirectory: model.preferences.workspaceDirectory
                )
                let res = try await Self.updateAppleNote(id: appleId, htmlBody: html)
                guard !Task.isCancelled, model.unsavedNotePath != path, model.recoveredNoteDrafts[path] == nil, model.notes.contains(currentLocal) else { return }
                let syncedDate = res.modifiedMs.map { Date(timeIntervalSince1970: $0 / 1000.0) } ?? Date()
                var updated = currentLocal
                updated.appleNoteSyncedAt = syncedDate
                updated.updatedAt = syncedDate
                model.persistSyncedNote(updated)
                lastStatus = "已推送到 Apple 备忘录"
                if !quietSuccess {
                    model.statusBanner = "已将「\(currentLocal.title)」同步到 Apple 备忘录"
                }

            case .pullFromAppleNotes:
                guard AppleNotesCodec.preservesLocalImages(from: currentLocal.body, in: converted.body) else {
                    throw CoreError("备忘录未保留本地图片引用，已暂停拉取以保护原笔记。请手动合并修改。")
                }
                var updated = currentLocal
                updated.title = converted.title
                updated.body = converted.body
                updated.updatedAt = remoteModified
                updated.appleNoteSyncedAt = remoteModified
                model.persistSyncedNote(updated)
                lastStatus = "已从 Apple 备忘录拉取更新"
                model.statusBanner = "已从 Apple 备忘录同步最新修改到「\(updated.title)」"

            case .conflictKeepLocalAndSaveRemoteCopy:
                model.createConflictBackupNote(
                    baseTitle: "\(currentLocal.title)（备忘录冲突副本）",
                    folder: currentLocal.folder,
                    body: converted.body,
                    tags: currentLocal.tags
                )
                let html = AppleNotesCodec.markdownToAppleNotesHTML(
                    title: currentLocal.title,
                    body: currentLocal.body,
                    assetBaseDirectory: model.preferences.workspaceDirectory
                )
                let res = try await Self.updateAppleNote(id: appleId, htmlBody: html)
                guard !Task.isCancelled, model.unsavedNotePath != path, model.recoveredNoteDrafts[path] == nil, model.notes.contains(currentLocal) else { return }
                let syncedDate = res.modifiedMs.map { Date(timeIntervalSince1970: $0 / 1000.0) } ?? Date()
                var updated = currentLocal
                updated.appleNoteSyncedAt = syncedDate
                updated.updatedAt = syncedDate
                model.persistSyncedNote(updated)
                lastStatus = "检测到双端修改，已保留本地较新版并生成冲突副本"
                model.statusBanner = lastStatus

            case .conflictKeepRemoteAndSaveLocalCopy:
                guard AppleNotesCodec.preservesLocalImages(from: currentLocal.body, in: converted.body) else {
                    throw CoreError("备忘录未保留本地图片引用，已暂停拉取以保护原笔记。请手动合并修改。")
                }
                model.createConflictBackupNote(
                    baseTitle: "\(currentLocal.title)（本地冲突副本）",
                    folder: currentLocal.folder,
                    body: currentLocal.body,
                    tags: currentLocal.tags
                )
                var updated = currentLocal
                updated.title = converted.title
                updated.body = converted.body
                updated.updatedAt = remoteModified
                updated.appleNoteSyncedAt = remoteModified
                model.persistSyncedNote(updated)
                lastStatus = "检测到双端修改，已采用备忘录较新版并保留本地冲突副本"
                model.statusBanner = lastStatus
            }
        } catch {
            model.globalError = Self.localizeError(error)
        }
    }

    /// Syncs every note that the user explicitly linked to Apple Notes (skips all standalone local notes).
    func syncAllLinkedNotes(model: AppModel) async {
        guard !model.loadingWorkbench else { return }
        let linked = model.notes.filter(\.isLinkedToAppleNotes)
        guard !linked.isEmpty else {
            model.statusBanner = "当前没有已关联 Apple 备忘录的笔记"
            return
        }
        operations += 1
        defer { operations -= 1 }

        var count = 0
        for note in linked {
            await syncNote(note, model: model, quietSuccess: true)
            count += 1
        }
        lastStatus = "已完成 \(count) 篇关联笔记的双向同步"
        model.statusBanner = lastStatus
    }

    func fetchImportableNotes() async throws -> [RemoteAppleNoteSummary] {
        do {
            return try await Self.listAppleNotes()
        } catch {
            throw CoreError(Self.localizeError(error))
        }
    }

    /// Imports an Apple Note into OrbitDesk either as a two-way synced note (`keepSynced: true`)
    /// or as a standalone local OrbitDesk copy (`keepSynced: false`).
    func importAppleNote(_ summary: RemoteAppleNoteSummary, keepSynced: Bool, model: AppModel) async {
        guard !model.loadingWorkbench else { return }
        operations += 1
        defer { operations -= 1 }
        do {
            // If already linked locally, jump straight to it and sync!
            if keepSynced, let existing = model.notes.first(where: { $0.appleNoteId == summary.id }) {
                model.selectedNotePath = existing.relativePath
                model.activeMode = .notes
                await syncNote(existing, model: model, quietSuccess: false)
                return
            }

            let detail = try await Self.fetchAppleNote(id: summary.id)
            guard detail.found else {
                throw CoreError("在 Apple 备忘录中找不到「\(summary.name)」。")
            }
            if detail.locked == true {
                throw CoreError("「\(summary.name)」已加密上锁，无法导入。")
            }
            let modified = detail.modifiedMs.map { Date(timeIntervalSince1970: $0 / 1000.0) } ?? summary.modifiedAt
            let converted = AppleNotesCodec.appleNotesHTMLToMarkdown(
                html: detail.body ?? "",
                fallbackTitle: detail.name ?? summary.name
            )

            guard var created = model.createNewNote(title: converted.title, folder: "") else { return }
            created.title = converted.title
            created.body = converted.body
            created.updatedAt = modified
            if keepSynced {
                created.appleNoteId = summary.id
                created.appleNoteSyncedAt = modified
            }
            model.persistSyncedNote(created)
            model.selectedNotePath = created.relativePath
            model.activeMode = .notes
            model.statusBanner = keepSynced
                ? "已导入「\(created.title)」并与 Apple 备忘录保持双向同步"
                : "已将「\(created.title)」复制为 OrbitDesk 独立本地笔记"
        } catch {
            model.globalError = Self.localizeError(error)
        }
    }

    func openInAppleNotes(noteId: String, model: AppModel) {
        Task {
            do {
                try await Self.revealAppleNote(id: noteId)
            } catch {
                model.globalError = Self.localizeError(error)
            }
        }
    }

    // MARK: - Injection-Safe JXA Runners (Runs off MainActor)

    private static func listAppleNotes() async throws -> [RemoteAppleNoteSummary] {
        let script = """
        function run() {
          const app = Application("Notes");
          const out = [];
          const accounts = app.accounts();
          for (let a = 0; a < accounts.length; a++) {
            const folders = accounts[a].folders();
            for (let f = 0; f < folders.length; f++) {
              const folder = folders[f];
              const fname = folder.name();
              if (fname === "Recently Deleted" || fname === "最近删除") continue;
              let ids = [], names = [], dates = [], locked = [];
              try {
                ids = folder.notes.id();
                names = folder.notes.name();
                dates = folder.notes.modificationDate();
                locked = folder.notes.passwordProtected();
              } catch (e) { continue; }
              for (let i = 0; i < ids.length; i++) {
                const ms = dates[i] ? dates[i].getTime() : Date.now();
                out.push({
                  id: String(ids[i] || ""),
                  name: String(names[i] || "未命名备忘录"),
                  folderName: String(fname || ""),
                  modifiedMs: ms,
                  isLocked: Boolean(locked[i])
                });
              }
            }
          }
          out.sort(function(x, y) { return y.modifiedMs - x.modifiedMs; });
          return JSON.stringify(out.slice(0, 300));
        }
        """
        let data = try await runJXA(script: script, args: [])
        let entries = try JSONDecoder().decode([RemoteAppleNoteListEntry].self, from: data)
        return entries.map {
            RemoteAppleNoteSummary(
                id: $0.id,
                name: $0.name,
                folderName: $0.folderName,
                modifiedAt: Date(timeIntervalSince1970: $0.modifiedMs / 1000.0),
                isLocked: $0.isLocked
            )
        }
    }

    private static func fetchAppleNote(id: String) async throws -> RemoteAppleNoteFetchResult {
        let script = """
        function run(argv) {
          const noteId = argv[0];
          const app = Application("Notes");
          const matches = app.notes.whose({ id: noteId })();
          if (!matches || matches.length === 0) {
            return JSON.stringify({ found: false });
          }
          const n = matches[0];
          const locked = Boolean(n.passwordProtected());
          if (locked) {
            return JSON.stringify({ found: true, locked: true, id: noteId, name: String(n.name() || "") });
          }
          const d = n.modificationDate();
          return JSON.stringify({
            found: true,
            locked: false,
            id: String(n.id()),
            name: String(n.name() || ""),
            body: String(n.body() || ""),
            modifiedMs: d ? d.getTime() : Date.now()
          });
        }
        """
        let data = try await runJXA(script: script, args: [id])
        return try JSONDecoder().decode(RemoteAppleNoteFetchResult.self, from: data)
    }

    private static func createAppleNote(folderName: String, htmlBody: String) async throws -> RemoteAppleNoteWriteResult {
        let htmlFile = try writeTempHTML(htmlBody)
        defer { try? FileManager.default.removeItem(at: htmlFile) }

        let script = """
        ObjC.import("Foundation");
        function readUTF8(path) {
          const s = $.NSString.stringWithContentsOfFileEncodingError(path, $.NSUTF8StringEncoding, null);
          if (!s || s.isNil()) throw new Error("无法读取临时 HTML");
          return ObjC.unwrap(s);
        }
        function ensureFolder(app, folderName) {
          const acc = app.defaultAccount() || app.accounts()[0];
          const existing = acc.folders.whose({ name: folderName })();
          if (existing && existing.length > 0) return existing[0];
          const f = app.Folder({ name: folderName });
          acc.folders.push(f);
          const created = acc.folders.whose({ name: folderName })();
          return (created && created.length > 0) ? created[0] : f;
        }
        function run(argv) {
          const folderName = argv[0];
          const html = readUTF8(argv[1]);
          const app = Application("Notes");
          const folder = ensureFolder(app, folderName);
          const note = app.Note({ body: html });
          folder.notes.push(note);
          const d = note.modificationDate();
          return JSON.stringify({
            found: true,
            locked: false,
            id: String(note.id()),
            name: String(note.name() || ""),
            modifiedMs: d ? d.getTime() : Date.now()
          });
        }
        """
        let data = try await runJXA(script: script, args: [folderName, htmlFile.path])
        return try JSONDecoder().decode(RemoteAppleNoteWriteResult.self, from: data)
    }

    private static func updateAppleNote(id: String, htmlBody: String) async throws -> RemoteAppleNoteWriteResult {
        let htmlFile = try writeTempHTML(htmlBody)
        defer { try? FileManager.default.removeItem(at: htmlFile) }

        let script = """
        ObjC.import("Foundation");
        function readUTF8(path) {
          const s = $.NSString.stringWithContentsOfFileEncodingError(path, $.NSUTF8StringEncoding, null);
          if (!s || s.isNil()) throw new Error("无法读取临时 HTML");
          return ObjC.unwrap(s);
        }
        function run(argv) {
          const noteId = argv[0];
          const html = readUTF8(argv[1]);
          const app = Application("Notes");
          const matches = app.notes.whose({ id: noteId })();
          if (!matches || matches.length === 0) {
            return JSON.stringify({ found: false });
          }
          const n = matches[0];
          if (Boolean(n.passwordProtected())) {
            return JSON.stringify({ found: true, locked: true, id: noteId });
          }
          n.body = html;
          const d = n.modificationDate();
          return JSON.stringify({
            found: true,
            locked: false,
            id: String(n.id()),
            name: String(n.name() || ""),
            modifiedMs: d ? d.getTime() : Date.now()
          });
        }
        """
        let data = try await runJXA(script: script, args: [id, htmlFile.path])
        let result = try JSONDecoder().decode(RemoteAppleNoteWriteResult.self, from: data)
        guard result.found == true else { throw CoreError("关联的备忘录已不存在，已暂停同步。") }
        guard result.locked == false else { throw CoreError("备忘录已上锁，无法写入更新。") }
        return result
    }

    private static func revealAppleNote(id: String) async throws {
        let script = """
        function run(argv) {
          const noteId = argv[0];
          const app = Application("Notes");
          const matches = app.notes.whose({ id: noteId })();
          if (!matches || matches.length === 0) {
            throw new Error("未找到对应的 Apple 备忘录（可能已在备忘录 App 中被删除）。");
          }
          app.show(matches[0]);
          app.activate();
          return "ok";
        }
        """
        _ = try await runJXA(script: script, args: [id])
    }

    private static func writeTempHTML(_ html: String) throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orbitdesk-note-\(UUID().uuidString).html")
        try Data(html.utf8).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }

    private static func runJXA(script: String, args: [String]) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-l", "JavaScript", "-e", script, "--"] + args

            let (outData, errData) = try BoundedProcess().run(proc, timeout: 90)

            guard proc.terminationStatus == 0 else {
                let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                throw CoreError(errStr.isEmpty ? "调用 Apple 备忘录失败（code=\(proc.terminationStatus)）" : errStr)
            }
            return outData
        }.value
    }

    private static func localizeError(_ error: Error) -> String {
        let msg = error.localizedDescription
        if msg.contains("-1743") || msg.lowercased().contains("not authorized to send apple events") {
            return "未获系统「自动化」授权：请前往「系统设置 → 隐私与安全性 → 自动化」中开启 OrbitDesk 对「备忘录」的访问权限。"
        }
        return "Apple 备忘录同步失败：\(msg)"
    }
}
