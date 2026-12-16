import SwiftUI

struct EditTarget: Identifiable {
    var projector: Projector
    var isNew: Bool
    var id: UUID { projector.id }
}

@MainActor
struct ProjectorListView: View {
    @EnvironmentObject private var store: ProjectorStore
    @State private var editing: EditTarget?
    @State private var showScan = false
    @State private var confirmAllOff = false
    @State private var bulkRunning = false
    @State private var bulkResult: String?

    var body: some View {
        NavigationStack {
            Group {
                if store.projectors.isEmpty {
                    emptyState
                } else {
                    list
                }
            }
            .navigationTitle("Projectors")
            .navigationDestination(for: Projector.self) { projector in
                ControlView(projector: projector)
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if store.projectors.count > 1 {
                        Menu {
                            Button {
                                runBulk(on: true)
                            } label: {
                                Label("Turn all on", systemImage: "power")
                            }
                            Button(role: .destructive) {
                                confirmAllOff = true
                            } label: {
                                Label("Turn all off", systemImage: "moon.zzz")
                            }
                        } label: {
                            if bulkRunning {
                                ProgressView()
                            } else {
                                Label("All", systemImage: "power.circle")
                            }
                        }
                        .disabled(bulkRunning)
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button {
                            showScan = true
                        } label: {
                            Label("Scan network", systemImage: "wifi")
                        }
                        Button {
                            editing = EditTarget(projector: Projector(name: "", host: ""), isNew: true)
                        } label: {
                            Label("Add by IP address", systemImage: "keyboard")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(item: $editing) { target in
                ProjectorEditView(projector: target.projector, isNew: target.isNew)
                    .environmentObject(store)
            }
            .sheet(isPresented: $showScan) {
                ScanView { device in
                    showScan = false
                    let name = device.name ?? "Projector \(device.host.split(separator: ".").last ?? "")"
                    let draft = Projector(name: name, host: device.host, proto: device.preferredProtocol)
                    // Let the sheet dismiss before presenting the next one.
                    Task {
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        editing = EditTarget(projector: draft, isNew: true)
                    }
                }
                .environmentObject(store)
            }
            .confirmationDialog("Turn off all \(store.projectors.count) projectors?",
                                isPresented: $confirmAllOff, titleVisibility: .visible) {
                Button("Turn all off", role: .destructive) { runBulk(on: false) }
            }
            .alert("Done", isPresented: Binding(
                get: { bulkResult != nil },
                set: { if !$0 { bulkResult = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(bulkResult ?? "")
            }
        }
    }

    private var list: some View {
        List {
            ForEach(store.projectors) { projector in
                NavigationLink(value: projector) {
                    ProjectorRow(projector: projector)
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        store.delete(projector)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    Button {
                        editing = EditTarget(projector: projector, isNew: false)
                    } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                    .tint(.gray)
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 18) {
            Image(systemName: "videoprojector")
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(.secondary)
            Text("No projectors yet")
                .font(.title2.weight(.semibold))
            Text("Your iPhone and the projector need to be on the same Wi-Fi, with network control turned on in the projector's menu.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            VStack(spacing: 10) {
                Button {
                    showScan = true
                } label: {
                    Label("Scan network", systemImage: "wifi")
                        .frame(maxWidth: 240)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                Button("Add by IP address") {
                    editing = EditTarget(projector: Projector(name: "", host: ""), isNew: true)
                }
            }
            .padding(.top, 6)
        }
        .padding()
    }

    private func runBulk(on: Bool) {
        bulkRunning = true
        let all = store.projectors
        Task {
            let failures = await BulkPower.run(all, on: on)
            bulkRunning = false
            if failures.isEmpty {
                bulkResult = "Sent power \(on ? "on" : "off") to \(all.count) projectors."
            } else {
                bulkResult = "Failed:\n" + failures.joined(separator: "\n")
            }
        }
    }
}

struct ProjectorRow: View {
    let projector: Projector

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "videoprojector.fill")
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 36, height: 36)
                .background(Color.indigo.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 2) {
                Text(projector.name.isEmpty ? projector.host : projector.name)
                    .font(.body.weight(.medium))
                Text("\(projector.host) · \(projector.proto.rawValue)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}
