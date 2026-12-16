import SwiftUI

@MainActor
struct ControlView: View {
    @StateObject private var vm: ProjectorViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showConsole = false
    @State private var askCustomSource = false
    @State private var customSource = ""

    init(projector: Projector) {
        _vm = StateObject(wrappedValue: ProjectorViewModel(projector: projector))
    }

    private var isOn: Bool { vm.status.power == .on }
    private var isBusy: Bool { vm.busyMessage != nil }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                statusCard
                powerButtons

                if let error = vm.lastError {
                    ErrorBanner(text: error, hint: vm.standbyHint)
                }

                Card(title: "Input", footer: isOn ? nil : "Turn the projector on to switch inputs.") {
                    sourceGrid
                }

                Card(title: "Picture") {
                    pictureToggles
                }

                if vm.features.volume {
                    Card(title: "Volume") {
                        volumeRow
                    }
                }

                if vm.features.keys {
                    Card(title: "Menu remote") {
                        RemotePad { vm.press($0) }
                    }
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle(vm.projector.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showConsole = true
                } label: {
                    Image(systemName: "terminal")
                }
                .accessibilityLabel("Command console")
            }
        }
        .sheet(isPresented: $showConsole) {
            ConsoleView(vm: vm)
        }
        .alert("Input code", isPresented: $askCustomSource) {
            TextField("e.g. 30", text: $customSource)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            Button("Switch") {
                let code = customSource.trimmingCharacters(in: .whitespaces).uppercased()
                if !code.isEmpty { vm.setSource(code) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(vm.projector.proto == .escvp
                 ? "Two-character ESC/VP21 source code from your projector's manual (30 = HDMI 1, A0 = HDMI 2, 53 = LAN)."
                 : "Two-character PJLink input code (31 = HDMI 1, 32 = HDMI 2, 11 = Computer 1).")
        }
        .overlay {
            if let busy = vm.busyMessage {
                BusyOverlay(text: busy)
            }
        }
        .refreshable { await vm.refresh() }
        .onAppear { vm.start() }
        .onDisappear { vm.stop() }
        .onChange(of: scenePhase) { phase in
            switch phase {
            case .active: vm.start()
            case .background: vm.stop()
            default: break
            }
        }
    }

    // MARK: Status

    private var powerColor: Color {
        guard vm.connected else { return .gray }
        switch vm.status.power {
        case .on: return .green
        case .warming, .cooling: return .orange
        case .abnormal: return .red
        case .standby, .unknown: return Color(.systemGray3)
        }
    }

    private var statusTitle: String {
        if !vm.hasPolledOnce { return "Connecting…" }
        if !vm.connected { return "Offline" }
        return vm.status.power.label
    }

    private var statusSubtitle: String {
        if vm.connected, let err = vm.status.errorText, !err.isEmpty {
            return err
        }
        if vm.connected, isOn {
            var parts: [String] = []
            if let src = vm.currentSourceName { parts.append(src) }
            if vm.status.muted == true { parts.append("Blanked") }
            if vm.status.frozen == true { parts.append("Frozen") }
            if !parts.isEmpty { return parts.joined(separator: " · ") }
        }
        return "\(vm.projector.host) · \(vm.projector.proto.rawValue)"
    }

    private var statusCard: some View {
        HStack(spacing: 14) {
            Circle()
                .fill(powerColor)
                .frame(width: 12, height: 12)
                .shadow(color: powerColor.opacity(0.7), radius: 5)
            VStack(alignment: .leading, spacing: 3) {
                Text(statusTitle)
                    .font(.headline)
                Text(statusSubtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if let hours = vm.status.lampHours {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(hours) h")
                        .font(.headline.monospacedDigit())
                    Text("Light source")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: Power

    private var powerButtons: some View {
        HStack(spacing: 12) {
            PowerButton(title: "On", tint: .green, highlighted: vm.status.power.isLit) {
                vm.setPower(true)
            }
            PowerButton(title: "Off", tint: .red, highlighted: vm.status.power == .standby) {
                vm.setPower(false)
            }
        }
        .disabled(isBusy)
    }

    // MARK: Inputs

    private var sourceGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10)], spacing: 10) {
            ForEach(vm.sources) { source in
                TileButton(title: source.name,
                           selected: isOn && vm.status.source?.uppercased() == source.code.uppercased()) {
                    vm.setSource(source.code)
                }
            }
            TileButton(title: "Other…", selected: false) {
                customSource = ""
                askCustomSource = true
            }
        }
        .disabled(!isOn || isBusy)
        .opacity(isOn ? 1 : 0.45)
    }

    // MARK: Picture

    private var pictureToggles: some View {
        HStack(spacing: 10) {
            ToggleTile(title: "Blank",
                       subtitle: "A/V mute",
                       systemImage: vm.status.muted == true ? "eye.slash.fill" : "eye",
                       active: vm.status.muted == true) {
                vm.toggleMute()
            }
            if vm.features.freeze {
                ToggleTile(title: "Freeze",
                           subtitle: "Hold image",
                           systemImage: "snowflake",
                           active: vm.status.frozen == true) {
                    vm.toggleFreeze()
                }
            }
        }
        .disabled(!isOn || isBusy)
        .opacity(isOn ? 1 : 0.45)
    }

    // MARK: Volume

    private var volumeRow: some View {
        HStack(spacing: 16) {
            RoundButton(systemImage: "minus") { vm.volume(up: false) }
            VStack(spacing: 2) {
                Image(systemName: "speaker.wave.2.fill")
                    .foregroundStyle(.secondary)
                Text(vm.status.volume.map { "\($0)" } ?? "–")
                    .font(.title3.monospacedDigit().weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            RoundButton(systemImage: "plus") { vm.volume(up: true) }
        }
        .disabled(!isOn || isBusy)
        .opacity(isOn ? 1 : 0.45)
    }
}

// MARK: - Building blocks

struct Card<Content: View>: View {
    let title: String
    var footer: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content
            if let footer {
                Text(footer)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct PowerButton: View {
    let title: String
    let tint: Color
    let highlighted: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "power")
                    .font(.title3.weight(.bold))
                Text(title)
                    .font(.headline)
            }
            .frame(maxWidth: .infinity, minHeight: 58)
            .foregroundStyle(highlighted ? Color.white : tint)
            .background(highlighted ? tint : tint.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressScaleStyle())
    }
}

struct TileButton: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 48)
                .padding(.horizontal, 6)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(selected ? Color.indigo : Color(.tertiarySystemFill),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PressScaleStyle())
    }
}

struct ToggleTile: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.title3)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text(active ? "On" : subtitle)
                        .font(.caption)
                        .opacity(0.75)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 56)
            .foregroundStyle(active ? Color.white : Color.primary)
            .background(active ? Color.indigo : Color(.tertiarySystemFill),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PressScaleStyle())
    }
}

struct RoundButton: View {
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title2.weight(.semibold))
                .frame(width: 60, height: 60)
                .background(Color(.tertiarySystemFill), in: Circle())
        }
        .buttonStyle(PressScaleStyle())
    }
}

struct RemotePad: View {
    let press: (RemoteKey) -> Void

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(Color(.tertiarySystemFill))
                    .frame(width: 228, height: 228)
                VStack(spacing: 0) {
                    arrow(.up, "chevron.up")
                    HStack(spacing: 0) {
                        arrow(.left, "chevron.left")
                        Button {
                            press(.enter)
                        } label: {
                            Text("OK")
                                .font(.headline)
                                .foregroundStyle(.white)
                                .frame(width: 80, height: 80)
                                .background(Color.indigo, in: Circle())
                        }
                        .buttonStyle(PressScaleStyle())
                        arrow(.right, "chevron.right")
                    }
                    arrow(.down, "chevron.down")
                }
            }
            HStack(spacing: 12) {
                pill("Menu", "line.3.horizontal", .menu)
                pill("Back", "arrow.uturn.backward", .esc)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func arrow(_ key: RemoteKey, _ symbol: String) -> some View {
        Button {
            press(key)
        } label: {
            Image(systemName: symbol)
                .font(.title2.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 74, height: 74)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
    }

    private func pill(_ title: String, _ symbol: String, _ key: RemoteKey) -> some View {
        Button {
            press(key)
        } label: {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 46)
                .foregroundStyle(.primary)
                .background(Color(.tertiarySystemFill), in: Capsule())
        }
        .buttonStyle(PressScaleStyle())
    }
}

struct ErrorBanner: View {
    let text: String
    let hint: String?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(text).font(.callout)
                if let hint {
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding()
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct BusyOverlay: View {
    let text: String

    var body: some View {
        ZStack {
            Color.black.opacity(0.2)
            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.large)
                Text(text)
                    .font(.callout)
                    .multilineTextAlignment(.center)
            }
            .padding(28)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }
}
