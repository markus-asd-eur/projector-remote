# Projector Remote (iOS)

Network remote for Epson projectors. Works over Epson's ESC/VP.net protocol (TCP 3629) or PJLink (TCP 4352), so PJLink also covers most other brands.

## Features

- Several projectors, saved on the device (passwords go in the Keychain)
- Network scan of your Wi-Fi subnet, reads the projector name over ESC/VP.net
- Live status every 4 s: power, input, blank, freeze, volume, lamp/laser hours, error state
- Power on/off, "Turn all on / all off" for every saved projector
- Input switching (asks the projector for its input list, falls back to the common Epson codes, plus "Other..." for any code)
- Blank (A/V mute), Freeze, Volume
- D-pad remote with Menu / Back / OK for the projector's on-screen menu (ESC/VP.net only)
- Command console for anything else (keystone, color mode, aspect, etc.)

## Build it

You need **a Mac with Xcode 15 or newer**, or **an iPad with Swift Playgrounds 4.4 or newer**. An iPhone alone can't build apps.

### Mac + Xcode (puts it on your iPhone)

1. Unzip. Double-click `ProjectorRemote.swiftpm`; it opens in Xcode.
2. Click the project at the top of the sidebar > Signing & Capabilities. Pick your Team (sign in with your Apple ID if asked).
3. Change the Bundle Identifier to something unique, e.g. `com.yourname.projectorremote`.
4. Plug in the iPhone, pick it as the run destination, press Run (Cmd+R).
5. First time only, on the iPhone: Settings > Privacy & Security > Developer Mode > On (restarts), then Settings > General > VPN & Device Management > trust your developer certificate.

With a free Apple ID the app stops launching after 7 days; just hit Run again. A paid Apple Developer account ($99/yr) makes it last a year and allows TestFlight.

### iPad + Swift Playgrounds

Unzip in the Files app, tap `ProjectorRemote.swiftpm`, it opens in Swift Playgrounds. Press Run. To get it onto an iPhone from there you need a paid developer account (App Settings > Upload to App Store Connect > TestFlight).

## Projector setup

Phone and projector must be on the same network.

- Network: wired or wireless LAN configured, and the projector's network control turned on.
- Standby: set **Standby Mode** to **Communication On** (or **Network On**). Otherwise the projector drops off the network in standby and can't be turned on remotely.
- ESC/VP.net on newer models: if the app says the projector "only allows ESC/VP.net v2", set **Network > Command Communication** to **Compatible**, or use PJLink.
- Password: only if the projector asks. Older models use the Monitor password, newer ones the Web Control password. For PJLink, the PJLink password.
- PJLink: make sure PJLink is enabled in the network menu if you use it.

The first time you scan or connect, iOS asks for Local Network access. Allow it. If you denied it: Settings > Privacy & Security > Local Network > Projector Remote.

## Notes

- One controller at a time: many Epson projectors accept a single ESC/VP.net session. Close Epson's own apps if you get "busy".
- Power on over ESC/VP.net waits for warm-up to finish (about 30 s), that's how the protocol works.
- Input codes for your exact model are in Epson's "ESC/VP21 Command List" in the user's guide. Common ones: 30 HDMI1, A0 HDMI2, 1F Computer1, 41 Video, 53 LAN, 56 Screen Mirroring.

## Code map

| File | What |
|---|---|
| `TCPConnection.swift` | async TCP over Network.framework, errors, UDP name lookup |
| `EscVpNet.swift` | ESC/VP.net handshake + ESC/VP21 commands |
| `PJLink.swift` | PJLink class 1/2 with MD5 auth |
| `Driver.swift` | shared protocol, status types, serial command queue |
| `NetworkScanner.swift` | subnet scan |
| `ProjectorViewModel.swift` | polling, commands, all on/off |
| `*View.swift` | SwiftUI screens |
