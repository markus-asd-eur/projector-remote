import Foundation
import Network

/// Lets exactly one of several racing callbacks win (continuation resume, timeout, etc.).
final class Once: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

enum ConnError: LocalizedError, Equatable {
    case timeout
    case closed
    case unreachable(String)
    case localNetworkDenied
    case badResponse(String)
    case passwordRequired
    case wrongPassword
    case busy
    case needsCompatibleMode
    case rejected(String)
    case unsupported

    var errorDescription: String? {
        switch self {
        case .timeout:
            return "No answer from the projector (timed out)."
        case .closed:
            return "The projector closed the connection."
        case .unreachable(let why):
            return "Can't reach the projector: \(why)"
        case .localNetworkDenied:
            return "Local Network access is blocked. Turn it on in Settings > Privacy & Security > Local Network."
        case .badResponse(let reply):
            return "Unexpected reply: \(reply)"
        case .passwordRequired:
            return "The projector wants a password. Edit this projector and enter it."
        case .wrongPassword:
            return "Wrong password."
        case .busy:
            return "Projector is busy with another controller. Close other control apps and retry."
        case .needsCompatibleMode:
            return "Projector only allows ESC/VP.net v2. On the projector set Network > Command Communication to 'Compatible', or switch this projector to PJLink."
        case .rejected(let why):
            return "Projector rejected the command (\(why)). It may not support it, or it's in standby."
        case .unsupported:
            return "This projector doesn't support that command."
        }
    }

    /// True for errors that mean the session is dead and should be rebuilt.
    var killsSession: Bool {
        switch self {
        case .rejected, .unsupported: return false
        default: return true
        }
    }

    static func from(_ error: NWError, path: NWPath?) -> ConnError {
        if let path, path.unsatisfiedReason == .localNetworkDenied {
            return .localNetworkDenied
        }
        switch error {
        case .posix(let code):
            switch code {
            case .ECONNREFUSED:
                return .unreachable("port closed. Is network control enabled on the projector?")
            case .ETIMEDOUT:
                return .timeout
            case .EHOSTUNREACH, .EHOSTDOWN, .ENETUNREACH, .ENETDOWN:
                return .unreachable("no route to that address. Same Wi-Fi?")
            case .ECONNRESET, .EPIPE, .ENOTCONN, .ECANCELED:
                return .closed
            default:
                return .unreachable(error.localizedDescription)
            }
        case .dns(let code):
            // kDNSServiceErr_PolicyDenied
            if code == -65570 { return .localNetworkDenied }
            return .unreachable("couldn't resolve that address.")
        default:
            return .unreachable(error.localizedDescription)
        }
    }
}

/// Minimal async wrapper around a TCP NWConnection with a read buffer.
/// Callers must not run two reads at once (the drivers serialize everything).
final class TCPConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private var buffer = Data()
    private let stateLock = NSLock()
    private var closedFlag = false

    var isClosed: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return closedFlag
    }

    private func markClosed() {
        stateLock.lock()
        closedFlag = true
        stateLock.unlock()
    }

    init(host: String, port: UInt16) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        let params = NWParameters(tls: nil, tcp: tcp)
        let nwPort = NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port(integerLiteral: 3629)
        connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        queue = DispatchQueue(label: "tcp.\(host).\(port)")
    }

    deinit {
        // Breaks the NWConnection <-> handler retain cycle if nobody called close().
        connection.cancel()
    }

    func open(timeout: TimeInterval) async throws {
        let once = Once()
        let conn = connection
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if once.claim() { cont.resume() }
                case .waiting(let err), .failed(let err):
                    self?.markClosed()
                    if once.claim() {
                        cont.resume(throwing: ConnError.from(err, path: conn.currentPath))
                    }
                    conn.cancel()
                case .cancelled:
                    self?.markClosed()
                    if once.claim() { cont.resume(throwing: ConnError.closed) }
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                if once.claim() {
                    self?.markClosed()
                    cont.resume(throwing: ConnError.timeout)
                    conn.cancel()
                }
            }
        }
    }

    func send(_ data: Data) async throws {
        let conn = connection
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.send(content: data, completion: .contentProcessed { error in
                if let error {
                    cont.resume(throwing: ConnError.from(error, path: conn.currentPath))
                } else {
                    cont.resume()
                }
            })
        }
    }

    /// Reads until `frame` returns the length of one complete message.
    /// Returns that message and keeps any extra bytes for the next read.
    func read(timeout: TimeInterval, frame: (Data) -> Int?) async throws -> Data {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let n = frame(buffer), n <= buffer.count {
                let message = Data(buffer.prefix(n))
                buffer = Data(buffer.dropFirst(n))
                return message
            }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                close()
                throw ConnError.timeout
            }
            let chunk = try await receiveChunk(timeout: remaining)
            buffer.append(chunk)
        }
    }

    /// Reads one CR-terminated line (CR stripped).
    func readLine(timeout: TimeInterval) async throws -> String {
        let data = try await read(timeout: timeout) { data in
            guard let i = [UInt8](data).firstIndex(of: 0x0D) else { return nil }
            return i + 1
        }
        return String(decoding: data.dropLast(), as: UTF8.self)
    }

    private func receiveChunk(timeout: TimeInterval) async throws -> Data {
        let once = Once()
        let conn = connection
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
                if let error {
                    self?.markClosed()
                    if once.claim() { cont.resume(throwing: ConnError.from(error, path: conn.currentPath)) }
                    return
                }
                if let data, !data.isEmpty {
                    if once.claim() { cont.resume(returning: data) }
                    return
                }
                if isComplete {
                    self?.markClosed()
                    if once.claim() { cont.resume(throwing: ConnError.closed) }
                    return
                }
                if once.claim() { cont.resume(returning: Data()) }
            }
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                if once.claim() {
                    self?.markClosed()
                    cont.resume(throwing: ConnError.timeout)
                    conn.cancel()
                }
            }
        }
    }

    func close() {
        markClosed()
        connection.cancel()
    }
}

/// ESC/VP.net UDP HELLO, sent straight to one address (no broadcast, so no
/// multicast entitlement needed). Returns the projector's name if it answers.
enum EscVpHello {
    static func projectorName(host: String, timeout: TimeInterval = 1.2) async -> String? {
        let conn = NWConnection(host: NWEndpoint.Host(host), port: 3629, using: .udp)
        let queue = DispatchQueue(label: "hello.\(host)")
        let once = Once()
        return await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    conn.send(content: EscVp.header(type: 1), completion: .contentProcessed { _ in })
                    conn.receiveMessage { data, _, _, _ in
                        if once.claim() {
                            cont.resume(returning: data.flatMap { EscVpHello.parseName($0) })
                            conn.cancel()
                        }
                    }
                case .failed:
                    if once.claim() { cont.resume(returning: nil) }
                    conn.cancel()
                case .cancelled:
                    if once.claim() { cont.resume(returning: nil) }
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                if once.claim() {
                    cont.resume(returning: nil)
                    conn.cancel()
                }
            }
        }
    }

    static func parseName(_ data: Data) -> String? {
        let b = [UInt8](data)
        guard b.count >= 16,
              String(bytes: b[0..<10], encoding: .ascii) == "ESC/VP.net",
              b[14] == 0x20 else { return nil }
        var offset = 16
        for _ in 0..<Int(b[15]) {
            guard offset + 18 <= b.count else { break }
            if b[offset] == 0x03 { // Projector-Name header
                let raw = b[(offset + 2)..<(offset + 18)].prefix(while: { $0 != 0 })
                let name = String(bytes: raw, encoding: .ascii)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return (name?.isEmpty == false) ? name : nil
            }
            offset += 18
        }
        return nil
    }
}
