import Foundation

/// Epson ESC/VP.net (TCP 3629) carrying ESC/VP21 text commands.
enum EscVp {
    /// 16-byte ESC/VP.net header. type: 1 = HELLO, 3 = CONNECT.
    /// With a password, one 18-byte Password header (id 1, plain text, 16 bytes null padded) follows.
    static func header(type: UInt8, password: String? = nil) -> Data {
        var d = Data("ESC/VP.net".utf8)
        d.append(contentsOf: [0x10, type, 0x00, 0x00, 0x00])
        if let pw = password, !pw.isEmpty {
            d.append(0x01)
            d.append(contentsOf: [0x01, 0x01])
            var bytes = Array(pw.utf8.prefix(16))
            bytes += Array(repeating: 0, count: 16 - bytes.count)
            d.append(contentsOf: bytes)
        } else {
            d.append(0x00)
        }
        return d
    }

    /// Common Epson business/home source codes. Not every model has every one.
    static let commonSources: [SourceOption] = [
        SourceOption(code: "30", name: "HDMI 1"),
        SourceOption(code: "A0", name: "HDMI 2"),
        SourceOption(code: "1F", name: "Computer 1"),
        SourceOption(code: "2F", name: "Computer 2"),
        SourceOption(code: "41", name: "Video"),
        SourceOption(code: "53", name: "LAN"),
        SourceOption(code: "56", name: "Screen Mirroring"),
        SourceOption(code: "51", name: "USB Display"),
        SourceOption(code: "52", name: "USB")
    ]

    static func power(from value: String) -> PowerState {
        switch value {
        case "01": return .on
        case "02": return .warming
        case "03": return .cooling
        case "00", "04": return .standby
        case "05": return .abnormal
        default: return .unknown
        }
    }

    /// A reply ends with ":" (set commands) or "...\r:" (get commands / ERR).
    static func frame(_ data: Data) -> Int? {
        let b = [UInt8](data)
        guard let last = b.last, last == 0x3A else { return nil }
        if b.count == 1 || b[b.count - 2] == 0x0D { return b.count }
        return nil
    }

    /// Turns "PWR=01\r:" into "PWR=01". Throws on "ERR".
    static func clean(_ reply: Data) throws -> String {
        let text = String(decoding: reply, as: UTF8.self)
        let lines = text
            .split(whereSeparator: { $0 == "\r" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ": \t")) }
            .filter { !$0.isEmpty }
        let line = lines.last ?? ""
        if line == "ERR" { throw ConnError.rejected("ERR") }
        return line
    }

    /// "PWR=01" -> "01"
    static func value(_ line: String) -> String {
        guard let eq = line.firstIndex(of: "=") else { return line }
        return String(line[line.index(after: eq)...])
    }

    /// Parses "SOURCELIST=30 HDMI1 A0 HDMI2 53 LAN" style replies. Nil if it doesn't look right.
    static func parseSourceList(_ value: String) -> [SourceOption]? {
        let tokens = value.split(separator: " ").map(String.init)
        var result: [SourceOption] = []
        var code: String?
        var nameParts: [String] = []

        func isCode(_ t: String) -> Bool {
            t.count == 2 && t.allSatisfy { $0.isHexDigit } && t.uppercased() == t
        }
        func flush() {
            if let c = code, !nameParts.isEmpty {
                result.append(SourceOption(code: c, name: nameParts.joined(separator: " ")))
            }
        }

        for t in tokens {
            if isCode(t) {
                flush()
                code = t
                nameParts = []
            } else if code != nil {
                nameParts.append(t)
            } else {
                return nil
            }
        }
        flush()
        return result.isEmpty ? nil : result
    }
}

actor EscVpDriver: ProjectorDriver {
    private let host: String
    private let port: UInt16
    private let password: String
    private var conn: TCPConnection?
    private var runner = SerialRunner()
    private var shutDown = false
    private var projectorSources: [SourceOption]?

    init(host: String, port: UInt16, password: String) {
        self.host = host
        self.port = port
        self.password = password
    }

    nonisolated var features: DriverFeatures {
        DriverFeatures(keys: true, freeze: true, volume: true)
    }

    private func serial<T: Sendable>(_ op: @escaping @Sendable () async throws -> T) async throws -> T {
        try await runner.enqueue(op).value
    }

    // MARK: Session

    private func session() async throws -> TCPConnection {
        if shutDown { throw ConnError.closed }
        if let conn, !conn.isClosed { return conn }
        conn = nil

        let c = TCPConnection(host: host, port: port)
        try await c.open(timeout: 5)
        do {
            try await c.send(EscVp.header(type: 3, password: password))
            let reply = try await c.read(timeout: 5) { data in
                let b = [UInt8](data)
                guard b.count >= 16 else { return nil }
                let total = 16 + Int(b[15]) * 18
                return b.count >= total ? total : nil
            }
            let b = [UInt8](reply)
            guard String(bytes: b[0..<10], encoding: .ascii) == "ESC/VP.net" else {
                throw ConnError.badResponse("not an Epson ESC/VP.net device")
            }
            switch b[14] {
            case 0x20: break
            case 0x41: throw ConnError.passwordRequired
            case 0x43: throw ConnError.wrongPassword
            case 0x53: throw ConnError.busy
            case 0x55: throw ConnError.needsCompatibleMode
            default: throw ConnError.badResponse(String(format: "status 0x%02X", b[14]))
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

    /// Sends one ESC/VP21 command and returns the cleaned reply line ("" for plain ":").
    /// `acceptTimeout`: once the command is sent, a missing ":" counts as success
    /// (used for power, where the ":" only arrives after warm-up).
    private func exchange(_ command: String, timeout: TimeInterval = 8, acceptTimeout: Bool = false) async throws -> String {
        var retried = false
        while true {
            let c = try await session()
            do {
                try await c.send(Data((command + "\r").utf8))
                let reply: Data
                do {
                    reply = try await c.read(timeout: timeout, frame: EscVp.frame)
                } catch ConnError.timeout where acceptTimeout {
                    conn = nil
                    return ""
                }
                return try EscVp.clean(reply)
            } catch ConnError.closed where !retried && !shutDown {
                // Stale session (projector drops idle ones). Reconnect once.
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

    private func query(_ command: String) async throws -> String {
        let line = try await exchange(command)
        return EscVp.value(line)
    }

    // MARK: ProjectorDriver

    func status() async throws -> ProjectorStatus {
        try await serial { try await self.fetchStatus() }
    }

    private func fetchStatus() async throws -> ProjectorStatus {
        var s = ProjectorStatus()
        let pwr = try await query("PWR?")
        s.power = EscVp.power(from: pwr)
        if s.power == .on {
            s.source = try? await query("SOURCE?")
            s.muted = (try? await query("MUTE?")).map { $0 == "ON" }
            s.frozen = (try? await query("FREEZE?")).map { $0 == "ON" }
            s.volume = (try? await query("VOL?")).flatMap { Int($0) }
        }
        if let lamp = try? await query("LAMP?") {
            s.lampHours = Int(lamp.prefix(while: { $0.isNumber }))
        }
        if s.power == .abnormal, let err = try? await query("ERR?") {
            s.errorText = Self.errorText(err)
        }
        return s
    }

    func power(_ on: Bool, wait: Bool) async throws {
        _ = try await serial {
            try await self.exchange(on ? "PWR ON" : "PWR OFF",
                                    timeout: wait ? 100 : 4,
                                    acceptTimeout: true)
        }
    }

    func setSource(_ code: String) async throws {
        _ = try await serial { try await self.exchange("SOURCE \(code)", timeout: 15) }
    }

    func setMute(_ on: Bool) async throws {
        _ = try await serial { try await self.exchange(on ? "MUTE ON" : "MUTE OFF", timeout: 10) }
    }

    func setFreeze(_ on: Bool) async throws {
        _ = try await serial { try await self.exchange(on ? "FREEZE ON" : "FREEZE OFF") }
    }

    func volume(up: Bool) async throws {
        _ = try await serial { try await self.exchange(up ? "VOL INC" : "VOL DEC") }
    }

    func press(_ key: RemoteKey) async throws {
        _ = try await serial { try await self.exchange("KEY \(key.rawValue)") }
    }

    func sources() async -> [SourceOption] {
        if let projectorSources { return projectorSources }
        let reply = try? await serial { try await self.query("SOURCELIST?") }
        if let reply, let list = EscVp.parseSourceList(reply) {
            projectorSources = list
            return list
        }
        return EscVp.commonSources
    }

    func raw(_ command: String) async throws -> String {
        let cmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await serial { try await self.exchange(cmd, timeout: 15) }
    }

    func close() async {
        shutDown = true
        conn?.close()
        conn = nil
    }

    private static func errorText(_ code: String) -> String {
        switch code {
        case "00": return "No error"
        case "01": return "Fan error"
        case "03": return "Lamp failed to light"
        case "04": return "Internal temperature too high"
        case "06": return "Lamp error"
        case "07": return "Lamp cover open"
        case "08": return "Cinema filter error"
        case "0C": return "Low airflow"
        case "0D": return "Air filter error"
        case "0E": return "Power supply error"
        default: return "Error code \(code)"
        }
    }
}
