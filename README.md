# Projector Remote

iPhone/iPad remote for Epson projectors (ESC/VP.net, port 3629) with PJLink (port 4352) as a fallback.

- `ProjectorRemote.swiftpm/` – the app. Opens directly in Xcode or Swift Playgrounds.
- `project.yml` + `.github/workflows/build.yml` – cloud build on GitHub's Macs. Every push to `main` builds an unsigned `ProjectorRemote.ipa`, published on the `build-output` branch and as a workflow artifact.

Install from Windows: download `ProjectorRemote.ipa` from the `build-output` branch, then use Sideloadly with your Apple ID. With a free Apple ID re-sign every 7 days. On iOS 16+ turn on Settings > Privacy & Security > Developer Mode.

Projector settings, protocol notes and troubleshooting: see `ProjectorRemote.swiftpm/README.md`.
