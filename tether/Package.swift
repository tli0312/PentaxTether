// swift-tools-version:5.9
//
// PentaxTether: native Apple silicon USB tethering for Pentax K-1 and KP class
// cameras. It talks to the camera through ImageCaptureCore's PTP pass-through
// (no driver, no Java, no Rosetta) and saves each photo into the folder that
// Tether Viewer watches. Build the .app with scripts/build-app.sh and the DMG
// with scripts/make-dmg.sh.

import PackageDescription

let package = Package(
    name: "PentaxTether",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "PentaxTether", targets: ["PentaxTether"]),
    ],
    targets: [
        // The camera protocol and tethering loop. Foundation only, so it can be
        // tested with a simulated camera and no hardware.
        .target(name: "PTPKit"),

        // The app: SwiftUI window, ImageCaptureCore transport, logging.
        .executableTarget(
            name: "PentaxTether",
            dependencies: ["PTPKit"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ImageCaptureCore"),
                .linkedFramework("SwiftUI"),
            ]
        ),

        .testTarget(name: "PTPKitTests", dependencies: ["PTPKit"]),
    ]
)
