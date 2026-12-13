// swift-tools-version:5.9
//
// Tether Viewer: a native Apple silicon viewer for a Pentax tethering session.
// It watches the folder PentaxWifi saves to and shows each new photo full screen
// as soon as it has finished copying. Build the .app with scripts/build-app.sh
// and the DMG with scripts/make-dmg.sh.

import PackageDescription

let package = Package(
    name: "TetherViewer",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "TetherViewer", targets: ["TetherViewer"]),
    ],
    targets: [
        // Plain Foundation logic (session list, file-finished check, launch options).
        // No AppKit here, so it can be unit tested on its own.
        .target(name: "TetherCore"),

        // The app itself: AppKit window, folder watcher (FSEvents), image decoding (ImageIO).
        .executableTarget(
            name: "TetherViewer",
            dependencies: ["TetherCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreServices"),
                .linkedFramework("ImageIO"),
            ]
        ),

        .testTarget(name: "TetherCoreTests", dependencies: ["TetherCore"]),
    ]
)
