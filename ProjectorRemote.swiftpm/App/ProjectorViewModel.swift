import Foundation
import SwiftUI
import UIKit

struct LogLine: Identifiable {
    let id = UUID()
    let text: String
    let kind: Kind
    enum Kind { case sent, reply, error }
}

@MainActor
final class ProjectorViewModel: ObservableObject {
    let projector: Projector

    @Published var status = ProjectorStatus()
    @Published var sources: [SourceOption] = []
    @Published var lastError: String?
    @Published var busyMessage: String?
    @Published var connected = false
    @Published var hasPolledOnce = false
    @Published var log: [LogLine] = []

    private var driver: any ProjectorDriver
    private var pollTask: Task<Void, Never>?
    private var sourcesFromLitProjector = false

    init(projector: Projector) {
        self.projector = projector
        self.driver = makeDriver(for: projector)
    }

    var features: DriverFeatures { driver.features }

    var currentSourceName: String? {
        guard let code = status.source else { return nil }
        return sources.first { $0.code.caseInsensitiveCompare(code) == .orderedSame }?.name ?? "Input \(code)"
    }

    /// Hint shown under connection errors.
    var standbyHint: String? {
        guard !connected, lastError != nil else { return nil }
        return "If the projector is in standby, set Standby Mode to 'Communication On' (or 'Network On') in its menu, otherwise it drops off the network."
    }

    // MARK: Lifecycle

    func start() {
        guard pollTask == nil else { return }
        driver = makeDriver(for: projector)
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                try? await Task.sleep(nanoseconds: 4_000_000_000)
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        let old = driver
        Task { await old.close() }
    }

    func refresh() async {
        if busyMessage != nil { return }
        do {
            let s = try await driver.status()
            status = s
            connected = true
            lastError = nil
            if sources.isEmpty || (s.power == .on && !sourcesFromLitProjector) {
                sources = await driver.sources()
                if s.power == .on { sourcesFromLitProjector = true }
            }
        } catch {
            connected = false
            if !(error is CancellationError) {
                lastError = error.localizedDescription
            }
        }
        hasPolledOnce = true
    }

    // MARK: Commands

    func setPower(_ on: Bool) {
        haptic(.medium)
        busyMessage = on ? "Turning on…\nWarm-up takes about 30 s." : "Turning off…\nCooling down."
        status.power = on ? .warming : .cooling
        let d = driver
        Task {
            do {
                try await d.power(on, wait: true)
                lastError = nil
            } catch {
                lastError = error.localizedDescription
            }
            busyMessage = nil
            await refresh()
        }
    }

    func setSource(_ code: String) {
        let previous = status.source
        status.source = code
        perform(revert: { $0.status.source = previous }) { try await $0.setSource(code) }
    }

    func toggleMute() {
        let newValue = !(status.muted ?? false)
        let previous = status.muted
        status.muted = newValue
        perform(revert: { $0.status.muted = previous }) { try await $0.setMute(newValue) }
    }

    func toggleFreeze() {
        let newValue = !(status.frozen ?? false)
        let previous = status.frozen
        status.frozen = newValue
        perform(revert: { $0.status.frozen = previous }) { try await $0.setFreeze(newValue) }
    }

    func volume(up: Bool) {
        perform { try await $0.volume(up: up) }
    }

    func press(_ key: RemoteKey) {
        perform(refreshAfter: false) { try await $0.press(key) }
    }

    func sendRaw(_ command: String) {
        let cmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty else { return }
        log.append(LogLine(text: cmd, kind: .sent))
        let d = driver
        Task {
            do {
                let reply = try await d.raw(cmd)
                log.append(LogLine(text: reply.isEmpty ? "OK" : reply, kind: .reply))
            } catch {
                log.append(LogLine(text: error.localizedDescription, kind: .error))
            }
        }
    }

    private func perform(refreshAfter: Bool = true,
                         revert: ((ProjectorViewModel) -> Void)? = nil,
                         _ op: @escaping @Sendable (any ProjectorDriver) async throws -> Void) {
        haptic(.light)
        let d = driver
        Task {
            do {
                try await op(d)
                lastError = nil
                if refreshAfter { await refresh() }
            } catch {
                revert?(self)
                lastError = error.localizedDescription
            }
        }
    }

    private func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }
}

/// Fire-and-forget power for every saved projector at once.
enum BulkPower {
    /// Returns one line per projector that failed.
    static func run(_ projectors: [Projector], on: Bool) async -> [String] {
        let drivers = projectors.map { ($0.name, makeDriver(for: $0)) }
        return await withTaskGroup(of: String?.self) { group in
            for (name, driver) in drivers {
                group.addTask {
                    defer { Task { await driver.close() } }
                    do {
                        try await driver.power(on, wait: false)
                        return nil
                    } catch {
                        return "\(name): \(error.localizedDescription)"
                    }
                }
            }
            var failures: [String] = []
            for await failure in group {
                if let failure { failures.append(failure) }
            }
            return failures
        }
    }
}
