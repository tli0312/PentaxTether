import AppKit
import TetherCore

@main
enum TetherViewerApp {
    @MainActor private static var controller: AppController?

    @MainActor
    static func main() {
        let app = NSApplication.shared
        let controller = AppController(options: LaunchOptions.parse(Array(CommandLine.arguments.dropFirst())))
        Self.controller = controller // NSApplication holds its delegate weakly
        app.delegate = controller
        app.setActivationPolicy(.regular)
        app.run()
    }
}
