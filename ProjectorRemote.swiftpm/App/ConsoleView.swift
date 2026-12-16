import SwiftUI

/// Raw command console for anything the buttons don't cover
/// (keystone, color mode, aspect... see Epson's ESC/VP21 command list for your model).
@MainActor
struct ConsoleView: View {
    @ObservedObject var vm: ProjectorViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var command = ""

    private var isEsc: Bool { vm.projector.proto == .escvp }

    private var presets: [String] {
        isEsc
            ? ["PWR?", "SOURCE?", "LAMP?", "ERR?", "SNO?", "VOL?", "SOURCELIST?"]
            : ["%1POWR ?", "%1INPT ?", "%1INST ?", "%1LAMP ?", "%1ERST ?", "%1INF1 ?", "%1INF2 ?"]
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    List(vm.log) { line in
                        Text(prefix(line) + line.text)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(color(line))
                            .textSelection(.enabled)
                            .id(line.id)
                    }
                    .listStyle(.plain)
                    .overlay {
                        if vm.log.isEmpty {
                            Text(isEsc
                                 ? "Send raw ESC/VP21 commands.\nThe carriage return is added for you."
                                 : "Send raw PJLink commands.\n%1 is added if you leave it out.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding()
                        }
                    }
                    .onChange(of: vm.log.count) { _ in
                        if let last = vm.log.last {
                            withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(presets, id: \.self) { preset in
                            Button(preset) { vm.sendRaw(preset) }
                                .font(.caption.monospaced())
                                .buttonStyle(.bordered)
                        }
                    }
                    .padding(.horizontal)
                }
                .padding(.vertical, 8)

                HStack(spacing: 10) {
                    TextField(isEsc ? "e.g. VKEYSTONE INC" : "e.g. %1POWR ?", text: $command)
                        .font(.system(.body, design: .monospaced))
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .submitLabel(.send)
                        .onSubmit(send)
                        .padding(10)
                        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                    Button(action: send) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title)
                    }
                    .disabled(command.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding()
                .background(.bar)
            }
            .navigationTitle("Command console")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear") { vm.log.removeAll() }
                        .disabled(vm.log.isEmpty)
                }
            }
        }
    }

    private func send() {
        vm.sendRaw(command)
        command = ""
    }

    private func prefix(_ line: LogLine) -> String {
        switch line.kind {
        case .sent: return "› "
        case .reply: return "‹ "
        case .error: return "! "
        }
    }

    private func color(_ line: LogLine) -> Color {
        switch line.kind {
        case .sent: return .primary
        case .reply: return .green
        case .error: return .orange
        }
    }
}
