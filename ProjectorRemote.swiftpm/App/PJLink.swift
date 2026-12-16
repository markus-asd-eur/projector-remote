import Foundation
import CryptoKit

/// PJLink (TCP 4352). Class 1 for power/input/mute, class 2 extras (freeze, volume, input names) when the projector has them.
actor PJLinkDriver: ProjectorDriver {
    private let host: String
    private let port: UInt16
    private let password: String
    private var conn: TCPConnection?
    private var runner = SerialRunner()
    private var shutDown = false
    /// MD5 digest that must prefix the first command on an authenticated connection.
    private var pendingAuth: String?
    private var cachedSources: [SourceOption]?

    init(host: String, port: UInt16, password: String) {
        self.host = host
        self.port = port
        self.password = password
    }

    nonisolated var features: DriverFeatures {
        DriverFeatures(keys: false, freeze: true, volume: true)
    }

    private func serial<T: Sendable>(_ op: @escaping @Sendable () async throws -> T) async throws -> T {
        try await runner.enqueue(op).value
    }

    // MARK: Session

    private func session() async throws -> TCPConnection {
        if shutDown { throw ConnError.closed }
        if let conn, !conn.isClosed { return conn }
        conn = nil
        pendingAuth = nil

        let c = TCPConnection(host: host, port: port)
        try await c.open(timeout: 5)
        do {
            // "PJLINK 0" (no auth) | "PJLINK 1 <random>" (auth) | "PJLINK ERRA"
            let greeting = try await c.readLine(timeout: 5)
            let parts = greeting.split(separator: " ").map(String.init)
            guard parts.first == "PJLINK", parts.count >= 2 else {
                throw ConnError.badResponse(greeting)
            }
            switch parts[1] {
            case "0":
                pendingAuth = nil
            case "1":
                guard parts.count >= 3 else { throw ConnError.badResponse(greeting) }
                guard !password.isEmpty else { throw ConnError.passwordRequired }
                pendingAuth = Self.md5Hex(parts[2] + password)
            case "ERRA":
                throw ConnError.wrongPassword
            default:
                throw ConnError.badResponse(greeting)
            }
        } catch {
            c.close()
            throw error
        }
        if shutDown {
            c.close()
            throw ConnError.closed
        }
        conn = c
        return c
    }

    /// Sends e.g. "%1POWR ?" and returns the value after "=".
    private func exchange(_ command: String, timeout: TimeInterval = 8) async throws -> String {
        var retried = false
        while true {
            let c = try await session()
            do {
                let auth = pendingAuth ?? ""
                pendingAuth = nil
                try await c.send(Data((auth + command + "\r").utf8))
                let line = try await c.readLine(timeout: timeout)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if line == "PJLINK ERRA" {
                    throw ConnError.wrongPassword
                }
                guard let eq = line.firstIndex(of: "=") else {
                    throw ConnError.badResponse(line)
                }
                let value = String(line[line.index(after: eq)...])
                switch value {
                case "ERR1": throw ConnError.unsupported
                case "ERR2": throw ConnError.rejected("bad parameter")
                case "ERR3": throw ConnError.rejected("not available right now")
                case "ERR4": throw ConnError.rejected("projector failure")
                default: return value
                }
            } catch ConnError.closed where !retried && !shutDown {
                // PJLink projectors drop idle sockets after ~30 s. Reconnect once.
                conn = nil
                retried = true
                continue
            } catch {
                if (error as? ConnError)?.killsSession ?? true {
                    c.close()
                    conn = nil
                }
                throw error
            }
        }
    }

    // MARK: ProjectorDriver

    func status() async throws -> ProjectorStatus {
        try await serial { try await self.fetchStatus() }
    }

    private func fetchStatus() async throws -> ProjectorStatus {
        var s = ProjectorStatus()
        let pwr = try await exchange("%1POWR ?")
        switch pwr {
        case "1": s.power = .on
        case "0": s.power = .standby
        case "2": s.power = .cooling
        case "3": s.power = .warming
        default: s.power = .unknown
        }
        if s.power == .on {
            s.source = try? await exchange("%1INPT ?")
            // AVMT: 11 video mute, 21 audio mute, 31 both, x0 off
            s.muted = (try? await exchange("%1AVMT ?")).map { $0.hasSuffix("1") }
            s.frozen = (try? await exchange("%2FREZ ?")).map { $0 == "1" }
        }
        if let lamp = try? await exchange("%1LAMP ?") {
            s.lampHours = Int(lamp.split(separator: " ").first ?? "")
        }
        if let erst = try? await exchange("%1ERST ?"), erst.count == 6, erst != "000000" {
            s.errorText = Self.describeErst(erst)
        }
        return s
    }

    func power(_ on: Bool, wait: Bool) async throws {
        // PJLink answers OK right away; warm-up shows up in status polling.
        _ = try await serial { try await self.exchange(on ? "%1POWR 1" : "%1POWR 0") }
    }

    func setSource(_ code: String) async throws {
        _ = try await serial { try await self.exchange("%1INPT \(code)", timeout: 15) }
    }

    func setMute(_ on: Bool) async throws {
        _ = try await serial { try await self.exchange(on ? "%1AVMT 31" : "%1AVMT 30") }
    }

    func setFreeze(_ on: Bool) async throws {
        _ = try await serial { try await self.exchange(on ? "%2FREZ 1" : "%2FREZ 0") }
    }

    func volume(up: Bool) async throws {
        _ = try await serial { try await self.exchange(up ? "%2SVOL 1" : "%2SVOL 0") }
    }

    func press(_ key: RemoteKey) async throws {
        throw ConnError.unsupported
    }

    func sources() async -> [SourceOption] {
        if let cachedSources { return cachedSources }
        let list = try? await serial { () async throws -> [SourceOption] in
            let inst = try await self.exchange("%1INST ?")
            var result: [SourceOption] = []
            for code in inst.split(separator: " ").map(String.init) where code.count == 2 {
                // Class 2 projectors can name their inputs.
                let name = (try? await self.exchange("%2INNM ?\(code)")) ?? Self.genericName(code)
                result.append(SourceOption(code: code, name: name.isEmpty ? Self.genericName(code) : name))
            }
            return result
        }
        if let list, !list.isEmpty {
            cachedSources = list
            return list
        }
        return [
            SourceOption(code: "31", name: "HDMI 1"),
            SourceOption(code: "32", name: "HDMI 2"),
            SourceOption(code: "11", name: "Computer 1"),
            SourceOption(code: "21", name: "Video 1"),
            SourceOption(code: "51", name: "Network 1")
        ]
    }

    func raw(_ command: String) async throws -> String {
        var cmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cmd.hasPrefix("%") { cmd = "%1" + cmd }
        let toSend = cmd
        return try await serial { try await self.exchange(toSend, timeout: 15) }
    }

    func close() async {
        shutDown = true
        conn?.close()
        conn = nil
    }

    // MARK: Helpers

    static func md5Hex(_ s: String) -> String {
        Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func genericName(_ code: String) -> String {
        guard code.count == 2, let type = code.first, let n = code.last else { return code }
        let kind: String
        switch type {
        case "1": kind = "Computer"
        case "2": kind = "Video"
        case "3": kind = "HDMI"
        case "4": kind = "USB"
        case "5": kind = "Network"
        case "6": kind = "Internal"
        default: kind = "Input"
        }
        return "\(kind) \(n)"
    }

    /// ERST: fan, lamp, temperature, cover, filter, other. 0 ok, 1 warning, 2 error.
    static func describeErst(_ e: String) -> String {
        let names = ["Fan", "Lamp", "Temperature", "Cover open", "Filter", "Other"]
        var issues: [String] = []
        for (name, ch) in zip(names, e) where ch != "0" {
            issues.append("\(name) \(ch == "2" ? "error" : "warning")")
        }
        return issues.joined(separator: ", ")
    }
}
