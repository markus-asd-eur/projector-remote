import Foundation

enum PowerState: Equatable {
    case on, standby, warming, cooling, abnormal, unknown

    var label: String {
        switch self {
        case .on: return "On"
        case .standby: return "Standby"
        case .warming: return "Warming up"
        case .cooling: return "Cooling down"
        case .abnormal: return "Error standby"
        case .unknown: return "Unknown"
        }
    }

    /// Lit means the lamp/laser is on or about to be.
    var isLit: Bool { self == .on || self == .warming }
}

struct SourceOption: Identifiable, Hashable {
    let code: String
    let name: String
    var id: String { code }
}

/// ESC/VP21 KEY codes for the on-screen menu.
enum RemoteKey: String, CaseIterable {
    case menu = "03"
    case esc = "05"
    case enter = "16"
    case up = "35"
    case down = "36"
    case left = "37"
    case right = "38"
}

struct ProjectorStatus: Equatable {
    var power: PowerState = .unknown
    var source: String?
    var muted: Bool?
    var frozen: Bool?
    var volume: Int?
    var lampHours: Int?
    var errorText: String?
}

struct DriverFeatures {
    var keys: Bool
    var freeze: Bool
    var volume: Bool
}

protocol ProjectorDriver: Sendable {
    var features: DriverFeatures { get }

    func status() async throws -> ProjectorStatus
    /// `wait`: hold until the projector confirms (ESC/VP21 answers only after warm-up/cool-down).
    func power(_ on: Bool, wait: Bool) async throws
    func setSource(_ code: String) async throws
    func setMute(_ on: Bool) async throws
    func setFreeze(_ on: Bool) async throws
    func volume(up: Bool) async throws
    func press(_ key: RemoteKey) async throws
    func sources() async -> [SourceOption]
    func raw(_ command: String) async throws -> String
    /// Closes the session for good. Make a new driver to talk again.
    func close() async
}

func makeDriver(for projector: Projector) -> any ProjectorDriver {
    switch projector.proto {
    case .escvp:
        return EscVpDriver(host: projector.host, port: projector.effectivePort, password: projector.password)
    case .pjlink:
        return PJLinkDriver(host: projector.host, port: projector.effectivePort, password: projector.password)
    }
}

/// Runs async jobs strictly one after another. Both protocols are
/// request/response over one socket, so overlapping commands would corrupt it.
/// Must only be used from inside the owning actor.
struct SerialRunner {
    private var tail: Task<Void, Never>?

    mutating func enqueue<T: Sendable>(_ op: @escaping @Sendable () async throws -> T) -> Task<T, Error> {
        let previous = tail
        let task = Task<T, Error> {
            _ = await previous?.value
            return try await op()
        }
        tail = Task { _ = try? await task.value }
        return task
    }
}
