// SPDX-FileCopyrightText: 2026 hechaofeng-cell
// SPDX-License-Identifier: Zlib

import Foundation

public struct AppPreferences: Codable, Equatable, Sendable {
    public enum AppearanceMode: String, CaseIterable, Codable, Sendable, Identifiable {
        case system
        case light
        case dark

        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .system: "跟随系统"
            case .light: "浅色"
            case .dark: "深色"
            }
        }
    }

    public var workspaceDirectory: String
    public var appearance: AppearanceMode
    public var keepRunningInBackground: Bool
    public var inspectorWidth: Double
    public var agyDataSource: AgyDataSource
    public var projectFilter: ProjectFilterPreferences
    public var autoConnectSSHOnLaunch: Bool
    public var savedSSHHosts: [String]
    public var hasMigratedSSHAutoConnect: Bool

    public init(
        workspaceDirectory: String = AppPreferences.defaultWorkspaceDirectory(),
        appearance: AppearanceMode = .system,
        keepRunningInBackground: Bool = true,
        inspectorWidth: Double = 520,
        agyDataSource: AgyDataSource = .all,
        projectFilter: ProjectFilterPreferences = ProjectFilterPreferences(),
        autoConnectSSHOnLaunch: Bool = true,
        savedSSHHosts: [String] = [],
        hasMigratedSSHAutoConnect: Bool = false
    ) {
        self.workspaceDirectory = workspaceDirectory
        self.appearance = appearance
        self.keepRunningInBackground = keepRunningInBackground
        self.inspectorWidth = inspectorWidth
        self.agyDataSource = agyDataSource
        self.projectFilter = projectFilter
        self.autoConnectSSHOnLaunch = autoConnectSSHOnLaunch
        self.savedSSHHosts = savedSSHHosts
        self.hasMigratedSSHAutoConnect = hasMigratedSSHAutoConnect
    }

    private enum CodingKeys: String, CodingKey {
        case workspaceDirectory
        case appearance
        case keepRunningInBackground
        case inspectorWidth
        case agyDataSource
        case projectFilter
        case autoConnectSSHOnLaunch
        case savedSSHHosts
        case hasMigratedSSHAutoConnect
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.workspaceDirectory = try c.decodeIfPresent(String.self, forKey: .workspaceDirectory) ?? Self.defaultWorkspaceDirectory()
        self.appearance = try c.decodeIfPresent(AppearanceMode.self, forKey: .appearance) ?? .system
        self.keepRunningInBackground = try c.decodeIfPresent(Bool.self, forKey: .keepRunningInBackground) ?? true
        self.inspectorWidth = try c.decodeIfPresent(Double.self, forKey: .inspectorWidth) ?? 520
        self.agyDataSource = try c.decodeIfPresent(AgyDataSource.self, forKey: .agyDataSource) ?? .all
        self.projectFilter = try c.decodeIfPresent(ProjectFilterPreferences.self, forKey: .projectFilter) ?? ProjectFilterPreferences()
        self.autoConnectSSHOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .autoConnectSSHOnLaunch) ?? true
        self.savedSSHHosts = try c.decodeIfPresent([String].self, forKey: .savedSSHHosts) ?? []
        self.hasMigratedSSHAutoConnect = try c.decodeIfPresent(Bool.self, forKey: .hasMigratedSSHAutoConnect) ?? false
    }

    public static func defaultWorkspaceDirectory() -> String {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents")
        return docs.appendingPathComponent("OrbitDesk").path
    }

    public static func defaultProjectsDirectory() -> String {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("OrbitDesk/chat/Projects")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir.path
    }

    public static func agentWorkingDirectory(for agent: AgentKind) -> String {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("OrbitDesk/chat/\(agent.rawValue)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir.path
    }

    private static let defaultsKey = "com.orbitdesk.macagent.preferences.v1"

    public static func load() -> AppPreferences {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(AppPreferences.self, from: data) else {
            return AppPreferences()
        }
        return decoded
    }

    public func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}
