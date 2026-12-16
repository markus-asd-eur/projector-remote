import SwiftUI

@MainActor
struct ProjectorEditView: View {
    @EnvironmentObject private var store: ProjectorStore
    @Environment(\.dismiss) private var dismiss

    let isNew: Bool
    @State private var projector: Projector
    @State private var password: String
    @State private var portText: String
    @State private var testing = false
    @State private var testResult: (ok: Bool, text: String)?

    init(projector: Projector, isNew: Bool) {
        self.isNew = isNew
        _projector = State(initialValue: projector)
        _password = State(initialValue: isNew ? "" : projector.password)
        _portText = State(initialValue: projector.port.map { String($0) } ?? "")
    }

    private var trimmedHost: String {
        projector.host.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The projector as it would be saved right now.
    private var draft: Projector {
        var p = projector
        p.host = trimmedHost
        p.name = projector.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.name.isEmpty { p.name = trimmedHost }
        p.port = UInt16(portText.trimmingCharacters(in: .whitespaces))
        return p
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name (e.g. Room 204)", text: $projector.name)
                    TextField("IP address or hostname", text: $projector.host)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section {
                    Picker("Protocol", selection: $projector.proto) {
                        ForEach(ControlProtocol.allCases) { proto in
                            Text(proto.rawValue).tag(proto)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Control protocol")
                } footer: {
                    Text(projector.proto.blurb)
                }

                Section {
                    SecureField("Password (optional)", text: $password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Port (default \(projector.proto.defaultPort))", text: $portText)
                        .keyboardType(.numberPad)
                } footer: {
                    Text(projector.proto.passwordHint)
                }

                Section {
                    Button {
                        Task { await test() }
                    } label: {
                        HStack {
                            Text("Test connection")
                            Spacer()
                            if testing { ProgressView() }
                        }
                    }
                    .disabled(trimmedHost.isEmpty || testing)

                    if let testResult {
                        Label(testResult.text,
                              systemImage: testResult.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(testResult.ok ? Color.green : Color.orange)
                            .font(.callout)
                    }
                }

                if !isNew {
                    Section {
                        Button("Delete projector", role: .destructive) {
                            store.delete(projector)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(isNew ? "Add projector" : "Edit projector")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        store.upsert(draft, password: password)
                        dismiss()
                    }
                    .disabled(trimmedHost.isEmpty)
                }
            }
        }
    }

    @MainActor
    private func test() async {
        testing = true
        testResult = nil
        let candidate = draft
        let driver: any ProjectorDriver
        switch candidate.proto {
        case .escvp:
            driver = EscVpDriver(host: candidate.host, port: candidate.effectivePort, password: password)
        case .pjlink:
            driver = PJLinkDriver(host: candidate.host, port: candidate.effectivePort, password: password)
        }
        do {
            let status = try await driver.status()
            var text = "Connected. Power: \(status.power.label)"
            if let hours = status.lampHours { text += ", lamp \(hours) h" }
            testResult = (true, text + ".")
        } catch {
            testResult = (false, error.localizedDescription)
        }
        await driver.close()
        testing = false
    }
}
