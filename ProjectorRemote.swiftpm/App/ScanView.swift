import SwiftUI

@MainActor
struct ScanView: View {
    @EnvironmentObject private var store: ProjectorStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var scanner = NetworkScanner()
    let onPick: (FoundDevice) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if scanner.isScanning {
                        ProgressView(value: scanner.progress) {
                            Text(scanner.message ?? "Scanning…")
                                .font(.callout)
                        }
                        .padding(.vertical, 4)
                    } else if let message = scanner.message {
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Tap a projector to add it.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

                if !scanner.found.isEmpty {
                    Section("Found") {
                        ForEach(scanner.found) { device in
                            let added = store.contains(host: device.host)
                            Button {
                                onPick(device)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "videoprojector")
                                        .foregroundStyle(.tint)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(device.name ?? "Projector")
                                            .foregroundStyle(.primary)
                                        Text(device.host)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if added {
                                        Text("Added")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text(device.protocols.map(\.rawValue).sorted().joined(separator: " + "))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .disabled(added)
                        }
                    }
                }
            }
            .navigationTitle("Scan network")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Rescan") { scanner.start() }
                        .disabled(scanner.isScanning)
                }
            }
            .onAppear { scanner.start() }
            .onDisappear { scanner.cancel() }
        }
    }
}
