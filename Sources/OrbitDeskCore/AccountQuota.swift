import Foundation

public struct QuotaGroup: Codable, Sendable {
    public struct Window: Codable, Sendable {
        public let remaining: Double
        public let reset: Date?
    }

    public let name: String
    public let fiveHours: Window?
    public let weekly: Window?

    private static func checked(_ groups: [Self]) throws -> [Self] {
        let valid = groups.filter { $0.fiveHours != nil || $0.weekly != nil }
        guard !valid.isEmpty else { throw CoreError("未返回可识别的额度。") }
        return valid
    }

    static func codex(_ data: [String: Any]) throws -> [Self] {
        let limits = data["rateLimits"] as? [String: Any] ?? [:]
        var windows: [Int: Window] = [:]
        for key in ["primary", "secondary"] {
            guard let row = limits[key] as? [String: Any],
                  let duration = row["windowDurationMins"] as? Int,
                  let used = row["usedPercent"] as? Double, (0...100).contains(used) else { continue }
            let reset = (row["resetsAt"] as? Double).map(Date.init(timeIntervalSince1970:))
            windows[duration] = Window(remaining: 100 - used, reset: reset)
        }
        return try checked([Self(name: "Codex", fiveHours: windows[300], weekly: windows[10080])])
    }

    static func agy(_ data: Data) throws -> [Self] {
        struct Response: Decodable {
            struct Command: Decodable {
                struct Payload: Decodable {
                    struct Group: Decodable {
                        struct Bucket: Decodable {
                            let window: String
                            let remaining_fraction: Double?
                            let reset_time: String?
                        }
                        let name: String
                        let buckets: [Bucket]
                    }
                    let groups: [Group]
                }
                let data: Payload
            }
            let command: Command
        }
        let response = try JSONDecoder().decode(Response.self, from: data)
        let iso = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions.insert(.withFractionalSeconds)
        return try checked(response.command.data.groups.map { group in
            func window(_ key: String) -> Window? {
                guard let bucket = group.buckets.first(where: { $0.window == key }),
                      let value = bucket.remaining_fraction, (0...1).contains(value) else { return nil }
                let reset = bucket.reset_time.flatMap { iso.date(from: $0) ?? fractional.date(from: $0) }
                return Window(remaining: value * 100, reset: reset)
            }
            let names = ["Gemini Models": "Gemini", "Claude and GPT models": "Claude/GPT"]
            return Self(name: names[group.name] ?? group.name, fiveHours: window("5h"), weekly: window("weekly"))
        })
    }

    /// Dedicated queries never occupy a conversation or model-list connection.
    public static func loadLocal(_ agent: AgentKind) async throws -> [Self] {
        try Task.checkCancellation()
        let home = FileManager.default.homeDirectoryForCurrentUser
        if agent == .codex {
            let request = AgentRequest(target: AgentTarget(agent: .codex, host: ""), action: .readQuota)
            let session = try AgentSession(request: request, workingDirectory: home.path,
                knownHosts: [], socket: nil, emit: { _ in }, confirm: { _ in false })
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await session.run().quota
            } onCancel: { session.close() }
        }
        guard let binary = SSHConfig.resolveLocalCLI(.agy) else { throw CoreError("未找到 agy。") }
        let runner = BoundedProcess()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    do {
                        let proc = Process()
                        proc.executableURL = URL(fileURLWithPath: binary)
                        proc.currentDirectoryURL = home
                        proc.arguments = ["usage", "--json"]
                        var env = ProcessInfo.processInfo.environment
                        env["PATH"] = SSHConfig.searchDirectories.joined(separator: ":")
                        proc.environment = env
                        let output = try runner.run(proc, timeout: 25)
                        guard proc.terminationStatus == 0 else { throw CoreError("额度查询失败。") }
                        continuation.resume(returning: try agy(output.out))
                    } catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { runner.cancel() }
    }
}
