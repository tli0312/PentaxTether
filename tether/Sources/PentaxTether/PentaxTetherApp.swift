import AppKit
import SwiftUI

@main
struct PentaxTetherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var controller = TetherController.shared

    var body: some Scene {
        Window("PentaxTether", id: "main") {
            ContentView(controller: controller, settings: controller.settings)
        }
        .defaultSize(width: 600, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Choose Save Folder…") { controller.chooseFolder() }
                    .keyboardShortcut("o")
                Button("Use Tether Viewer's Folder") { controller.useTetherViewerFolder() }
            }
            CommandMenu("Camera") {
                Button("Take Photo") { controller.takePhoto() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!controller.canShoot)
                Divider()
                Button("Reconnect") { controller.reconnect() }
                    .keyboardShortcut("r")
                    .disabled(!controller.hasCamera)
                Button("Disconnect") { controller.disconnect() }
                    .disabled(!controller.hasCamera)
                Divider()
                Button("Run Camera Check") { controller.runCameraCheck() }
                Button("Discard Stuck Photo") { controller.discardStuckPhoto() }
                    .disabled(!controller.stuckPhoto)
                Divider()
                Button("Show Log Files") { controller.revealLogs() }
                Button("Open Tether Viewer") { controller.openTetherViewer() }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            TetherController.shared.shutdown {
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }
}
