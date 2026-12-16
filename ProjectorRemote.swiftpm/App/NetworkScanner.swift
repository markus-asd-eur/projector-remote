import Foundation
import Network

struct IPv4Interface {
    let name: String
    /// Host byte order.
    let address: UInt32
    let netmask: UInt32

    var prefixLength: Int { netmask.nonzeroBitCount }
    var subnetDescription: String {
        "\(LocalNetwork.format(address & netmask))/\(prefixLength)"
    }
}

enum LocalNetwork {
    /// The Wi-Fi (or wired) IPv4 interface, skipping cellular and VPN tunnels.
    static func primaryIPv4() -> IPv4Interface? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var candidates: [IPv4Interface] = []
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, let mask = ifa.ifa_netmask,
                  addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let flags = ifa.ifa_flags
            guard flags & UInt32(IFF_UP) != 0, flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            let name = String(cString: ifa.ifa_name)
            let a = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            let m = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            candidates.append(IPv4Interface(name: name, address: a, netmask: m))
        }
        return candidates.first { $0.name == "en0" }
            ?? candidates.first { $0.name.hasPrefix("en") }
            ?? candidates.first { !$0.name.hasPrefix("pdp_ip") && !$0.name.hasPrefix("utun") }
    }

    /// Every host address in the subnet. Big subnets get narrowed to our /24 to keep scans quick.
    static func hosts(in iface: IPv4Interface) -> [String] {
        var mask = iface.netmask
        if mask.nonzeroBitCount < 23 { mask = 0xFFFF_FF00 }
        let network = iface.address & mask
        let broadcast = network | ~mask
        guard broadcast > network &+ 1 else { return [] }
        var result: [String] = []
        var a = network + 1
        while a < broadcast {
            if a != iface.address { result.append(format(a)) }
            a += 1
        }
        return result
    }

    static func format(_ a: UInt32) -> String {
        "\((a >> 24) & 0xFF).\((a >> 16) & 0xFF).\((a >> 8) & 0xFF).\(a & 0xFF)"
    }
}

struct FoundDevice: Identifiable, Hashable {
    let host: String
    var name: String?
    var protocols: Set<ControlProtocol>
    var id: String { host }

    var preferredProtocol: ControlProtocol {
        protocols.contains(.escvp) ? .escvp : .pjlink
    }
}

@MainActor
final class NetworkScanner: ObservableObject {
    @Published var found: [FoundDevice] = []
    @Published var progress: Double = 0
    @Published var isScanning = false
    @Published var message: String?

    private var task: Task<Void, Never>?

    private enum Probe: Sendable {
        case found(FoundDevice)
        case nothing
        case denied
    }

    func start() {
        guard !isScanning else { return }
        guard let iface = LocalNetwork.primaryIPv4() else {
            message = "Not on Wi-Fi. Join the same network as the projector."
            return
        }
        let hosts = LocalNetwork.hosts(in: iface)
        guard !hosts.isEmpty else {
            message = "This network is too small to scan."
            return
        }
        found = []
        progress = 0
        isScanning = true
        message = "Scanning \(iface.subnetDescription)…"

        task = Task {
            var denied = false
            let batchSize = 64
            let batches = stride(from: 0, to: hosts.count, by: batchSize).map {
                Array(hosts[$0..<min($0 + batchSize, hosts.count)])
            }
            for (index, batch) in batches.enumerated() {
                if Task.isCancelled { break }
                let results = await withTaskGroup(of: Probe.self, returning: [Probe].self) { group in
                    for host in batch {
                        group.addTask { await NetworkScanner.probe(host) }
                    }
                    var collected: [Probe] = []
                    for await result in group {
                        collected.append(result)
                    }
                    return collected
                }
                for result in results {
                    switch result {
                    case .found(let device):
                        self.found.append(device)
                    case .denied:
                        denied = true
                    case .nothing:
                        break
                    }
                }
                self.found.sort { $0.host.compare($1.host, options: .numeric) == .orderedAscending }
                self.progress = Double(index + 1) / Double(batches.count)
                if denied { break }
            }
            if Task.isCancelled { return }
            self.isScanning = false
            if denied {
                self.message = "Local Network access is blocked. Settings > Privacy & Security > Local Network > Projector Remote, then scan again."
            } else if self.found.isEmpty {
                self.message = "Nothing found. If iOS just asked for Local Network access, tap Allow and scan again. Otherwise check the projector is on this Wi-Fi with network control enabled."
            } else {
                self.message = nil
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        isScanning = false
    }

    private nonisolated static func probe(_ host: String) async -> Probe {
        async let esc = portState(host, 3629)
        async let pj = portState(host, 4352)
        let (e, p) = await (esc, pj)
        if e == nil || p == nil { return .denied }
        var protos = Set<ControlProtocol>()
        if e == true { protos.insert(.escvp) }
        if p == true { protos.insert(.pjlink) }
        guard !protos.isEmpty else { return .nothing }
        var name: String?
        if protos.contains(.escvp) {
            name = await EscVpHello.projectorName(host: host)
        }
        return .found(FoundDevice(host: host, name: name, protocols: protos))
    }

    /// true = open, false = closed/no host, nil = Local Network permission denied.
    private nonisolated static func portState(_ host: String, _ port: UInt16) async -> Bool? {
        let c = TCPConnection(host: host, port: port)
        defer { c.close() }
        do {
            try await c.open(timeout: 1.2)
            return true
        } catch ConnError.localNetworkDenied {
            return nil
        } catch {
            return false
        }
    }
}
