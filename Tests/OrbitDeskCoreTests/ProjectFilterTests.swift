import Foundation
import Testing
@testable import OrbitDeskCore

@Suite("Sidebar project filter, pinning, and hide/ignore rules")
struct ProjectFilterTests {
    @Test("Identifies OS temp, internal scratch, and dated one-off chat paths without touching real projects")
    func tempAndScratchDetection() {
        // Temp / scratch paths should be detected
        #expect(ProjectFilterEngine.isTempOrScratchPath("/tmp"))
        #expect(ProjectFilterEngine.isTempOrScratchPath("/tmp/qe-agy-review.J654ILJa"))
        #expect(ProjectFilterEngine.isTempOrScratchPath("/private/var/folders/qf/abc/T/antigravity-check-123"))
        #expect(ProjectFilterEngine.isTempOrScratchPath("/Users/dev/Library/Application Support/OrbitDesk/chat/Projects"))
        #expect(ProjectFilterEngine.isTempOrScratchPath("/Users/dev/Library/Application Support/DeskSill Agent/chat/Projects"))
        #expect(ProjectFilterEngine.isTempOrScratchPath("/Users/dev/.codex/worktrees/wt-1/app"))
        #expect(ProjectFilterEngine.isTempOrScratchPath("/Users/dev/Documents/Codex/2026-09-25/te-s-2"))
        #expect(ProjectFilterEngine.isTempOrScratchPath("/Users/dev/Documents/Codex/2026-04-20-new-chat-2"))
        #expect(ProjectFilterEngine.isTempOrScratchPath("/Users/dev/WorkBuddy AI/2026-11-20-09-30-08"))

        // Real user projects must NOT be marked temp
        #expect(!ProjectFilterEngine.isTempOrScratchPath("/Users/dev/Documents/MyWeb"))
        #expect(!ProjectFilterEngine.isTempOrScratchPath("/Users/dev/Documents/HermesPet"))
        #expect(!ProjectFilterEngine.isTempOrScratchPath("/Users/dev/Desktop/projects/QE"))
        #expect(!ProjectFilterEngine.isTempOrScratchPath("/home/dev/project/QE"))
    }

    @Test("Guards against one-click hiding of root or top-level home subfolders")
    func hideableParentGuardrails() {
        #expect(ProjectFilterEngine.hideableParentDirectory(for: "/") == nil)
        #expect(ProjectFilterEngine.hideableParentDirectory(for: "/Users/dev") == nil)
        #expect(ProjectFilterEngine.hideableParentDirectory(for: "/Users/dev/Documents") == nil)
        #expect(ProjectFilterEngine.hideableParentDirectory(for: "/Users/dev/Documents/MyWeb") == nil)
        #expect(ProjectFilterEngine.hideableParentDirectory(for: "/Users/dev/Desktop/MyApp") == nil)
        #expect(ProjectFilterEngine.hideableParentDirectory(for: "/tmp/foo") == nil)

        #expect(
            ProjectFilterEngine.hideableParentDirectory(for: "/Users/dev/Documents/Codex/2026-09-25/te")
                == "/Users/dev/Documents/Codex/2026-09-25"
        )
        #expect(
            ProjectFilterEngine.hideableParentDirectory(for: "/Users/dev/Documents/ChatGPT/zaxiang")
                == "/Users/dev/Documents/ChatGPT"
        )
        #expect(
            ProjectFilterEngine.hideableParentDirectory(for: "/home/dev/project/QE")
                == "/home/dev/project"
        )
    }

    @Test("Filters temp, missing, single-thread, stale, hidden, and parent-ignored projects while prioritizing pins")
    func filterAndGroupingBehavior() {
        let nowMs: Double = 1_800_000_000_000 // fixed reference timestamp
        let dayMs: Double = 86_400_000

        let threads: [ThreadSummary] = [
            ThreadSummary(id: "t1", title: "Temp chat", cwd: "/Users/dev/Documents/Codex/2026-09-25/te", updatedMs: nowMs - dayMs),
            ThreadSummary(id: "t2", title: "Deleted dir", cwd: "/Users/dev/Documents/Gone", updatedMs: nowMs - dayMs),
            ThreadSummary(id: "t3", title: "Main A1", cwd: "/Users/dev/Documents/MyWeb", updatedMs: nowMs - 2 * dayMs),
            ThreadSummary(id: "t4", title: "Main A2", cwd: "/Users/dev/Documents/MyWeb", updatedMs: nowMs - 3 * dayMs),
            ThreadSummary(id: "t5", title: "Old Single", cwd: "/Users/dev/Documents/OldApp", updatedMs: nowMs - 45 * dayMs),
            ThreadSummary(id: "t6", title: "Pinned Temp", cwd: "/Users/dev/Documents/Codex/2026-12-01/figma", updatedMs: nowMs - 20 * dayMs),
            ThreadSummary(id: "t7", title: "Sub Hidden", cwd: "/Users/dev/Documents/ScratchGroup/sub1", updatedMs: nowMs - dayMs)
        ]

        let existsCache: [String: Bool] = [
            "/Users/dev/Documents/Codex/2026-09-25/te": true,
            "/Users/dev/Documents/Gone": false,
            "/Users/dev/Documents/MyWeb": true,
            "/Users/dev/Documents/OldApp": true,
            "/Users/dev/Documents/Codex/2026-12-01/figma": true,
            "/Users/dev/Documents/ScratchGroup/sub1": true
        ]

        let localTarget = AgentTarget(agent: .codex, host: "")
        var prefs = ProjectFilterPreferences()
        prefs.pinnedProjects = [ProjectFilterEngine.projectKey(host: "", cwd: "/Users/dev/Documents/Codex/2026-12-01/figma")]
        prefs.ignoredPrefixes = [ProjectFilterEngine.projectKey(host: "", cwd: "/Users/dev/Documents/ScratchGroup")]

        // Default filters: hides temp `te`, missing `Gone`, and prefix-ignored `sub1`; keeps pinned `figma` at top!
        let r1 = ProjectFilterEngine.filterAndGroup(
            threads: threads,
            target: localTarget,
            filterText: "",
            preferences: prefs,
            directoryExistsCache: existsCache,
            nowMs: nowMs
        )
        #expect(r1.groups.map(\.folderName) == ["figma", "MyWeb", "OldApp"])
        #expect(r1.groups.first?.isPinned == true)
        #expect(r1.visibleThreadCount == 4)
        #expect(r1.filteredOutProjectCount == 3)

        // Recent 7 days + multi-thread only: hides OldApp (45d old & 1 thread), keeps pinned figma & MyWeb
        prefs.recentDaysLimit = 7
        prefs.hideSingleThreadProjects = true
        let r2 = ProjectFilterEngine.filterAndGroup(
            threads: threads,
            target: localTarget,
            filterText: "",
            preferences: prefs,
            directoryExistsCache: existsCache,
            nowMs: nowMs
        )
        #expect(r2.groups.map(\.folderName) == ["figma", "MyWeb"])

        // Only pinned mode
        prefs.onlyPinned = true
        let r3 = ProjectFilterEngine.filterAndGroup(
            threads: threads,
            target: localTarget,
            filterText: "",
            preferences: prefs,
            directoryExistsCache: existsCache,
            nowMs: nowMs
        )
        #expect(r3.groups.map(\.folderName) == ["figma"])

        // Preview all override reveals all 6 projects and tags hidden/temp items
        let r4 = ProjectFilterEngine.filterAndGroup(
            threads: threads,
            target: localTarget,
            filterText: "",
            preferences: prefs,
            directoryExistsCache: existsCache,
            showAllOverride: true,
            nowMs: nowMs
        )
        #expect(r4.groups.count == 6)
        #expect(r4.filteredOutProjectCount == 0)
        #expect(r4.groups.first(where: { $0.folderName == "sub1" })?.isExplicitlyHidden == true)
        #expect(r4.groups.first(where: { $0.folderName == "te" })?.isTempOrScratch == true)

        // Ignored prefix on local host must NOT affect an SSH host with the same path
        let remoteTarget = AgentTarget(agent: .codex, host: "10.0.0.5")
        let remoteMatch = ProjectFilterEngine.matchesIgnoredPrefix(
            host: remoteTarget.host,
            cwd: "/Users/dev/Documents/ScratchGroup/sub1",
            ignoredPrefixes: prefs.ignoredPrefixes
        )
        #expect(remoteMatch == false)
    }

    @Test("AppPreferences decodes legacy JSON without projectFilter cleanly")
    func legacyAppPreferencesDecode() throws {
        let legacyJSON = """
        {
          "workspaceDirectory": "/tmp/ws",
          "appearance": "system",
          "keepRunningInBackground": true,
          "inspectorWidth": 520,
          "agyDataSource": "all"
        }
        """
        let decoded = try JSONDecoder().decode(AppPreferences.self, from: Data(legacyJSON.utf8))
        #expect(decoded.projectFilter.hideTempAndScratch == true)
        #expect(decoded.projectFilter.hideMissingDirectories == true)
        #expect(decoded.projectFilter.pinnedProjects.isEmpty)
        #expect(decoded.projectFilter.hiddenProjects.isEmpty)
        #expect(decoded.autoConnectSSHOnLaunch == false)
        #expect(decoded.savedSSHHosts.isEmpty)
        #expect(decoded.hasMigratedSSHAutoConnect == false)

        var updated = decoded
        updated.savedSSHHosts = ["dev-server", "10.0.0.2"]
        updated.autoConnectSSHOnLaunch = false
        updated.hasMigratedSSHAutoConnect = true
        let encoded = try JSONEncoder().encode(updated)
        let roundTripped = try JSONDecoder().decode(AppPreferences.self, from: encoded)
        #expect(roundTripped.savedSSHHosts == ["dev-server", "10.0.0.2"])
        #expect(roundTripped.autoConnectSSHOnLaunch == false)
        #expect(roundTripped.hasMigratedSSHAutoConnect == true)
    }
}
