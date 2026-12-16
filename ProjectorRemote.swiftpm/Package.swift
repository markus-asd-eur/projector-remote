// swift-tools-version: 5.8

// App Playground package. Opens in Xcode (Mac) or Swift Playgrounds (iPad / Mac).

import PackageDescription
import AppleProductTypes

let package = Package(
    name: "Projector Remote",
    platforms: [
        .iOS("16.0")
    ],
    products: [
        .iOSApplication(
            name: "Projector Remote",
            targets: ["AppModule"],
            bundleIdentifier: "com.example.projectorremote",
            teamIdentifier: "",
            displayVersion: "1.0",
            bundleVersion: "1",
            appIcon: .asset("AppIcon"),
            supportedDeviceFamilies: [
                .pad,
                .phone
            ],
            supportedInterfaceOrientations: [
                .portrait,
                .landscapeRight,
                .landscapeLeft,
                .portraitUpsideDown(.when(deviceFamilies: [.pad]))
            ]
        )
    ],
    targets: [
        .executableTarget(
            name: "AppModule",
            path: "App"
        )
    ]
)
