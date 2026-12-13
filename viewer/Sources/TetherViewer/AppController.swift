import AppKit
import TetherCore

/// Owns the window, the folder monitor and the menus, and decides which photo is on screen.
@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation, CanvasKeyHandler {
    private enum ShowReason { case initial, newShot, navigate, refresh }

    private let settings = Settings()
    private let options: LaunchOptions
    private var folderURL: URL
    private var window: NSWindow!
    private var canvas: ImageCanvasView!
    private let loader = ImageLoader()

    private var monitor: FolderMonitor?
    private var monitorToken = UUID()
    private var activity: NSObjectProtocol?

    private var session = Session()
    private var folderStatus: FolderStatus = .scanning
    private var currentKey: String?
    private var currentURL: URL?
    private var lastIndex = 0
    private var displayed: LoadedImage?
    private var loadError: String?
    private var loadToken = UUID()
    private var waitingForNext: Bool
    private var pendingScreenMove: (screen: NSScreen, fullScreen: Bool)?
    private var infoGeneration = 0
    private var lastMaxPixel = 0

    private let displayMenu = NSMenu(title: "Show on Display")
    private let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .medium
        return formatter
    }()

    init(options: LaunchOptions) {
        let saved = Settings()
        self.options = options
        self.folderURL = URL(fileURLWithPath: options.folder ?? saved.folderPath, isDirectory: true)
        self.waitingForNext = options.waitForNext ?? (saved.startMode == .waitForNext)
        super.init()
    }

    // MARK: - App lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.set(false, forKey: "NSFullScreenMenuItemEverywhere")
        buildMenus()
        createWindow()
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        updateActivity()
        startMonitoring()

        let screen = initialScreen()
        moveWindow(to: screen)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        if options.fullScreen ?? settings.startInFullScreen {
            DispatchQueue.main.async { self.window.toggleFullScreen(nil) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        monitor?.stop()
    }

    /// Keeps macOS from pausing the app (App Nap) while its window is hidden behind
    /// PentaxWifi, so a new photo is ready the moment you look; optionally keeps the display on.
    private func updateActivity() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        var activityOptions: ProcessInfo.ActivityOptions = [.userInitiatedAllowingIdleSystemSleep]
        if settings.keepDisplayAwake { activityOptions.insert(.idleDisplaySleepDisabled) }
        activity = ProcessInfo.processInfo.beginActivity(options: activityOptions, reason: "Watching for new photos")
    }

    // MARK: - Window

    private func createWindow() {
        let rect = NSRect(x: 0, y: 0, width: 1200, height: 800)
        window = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Tether Viewer"
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        window.backgroundColor = .black
        window.minSize = NSSize(width: 480, height: 320)
        window.delegate = self

        canvas = ImageCanvasView(frame: rect)
        canvas.keyHandler = self
        canvas.onZoomChange = { [weak self] mode in self?.zoomChanged(to: mode) }
        window.contentView = canvas
        window.makeFirstResponder(canvas)
    }

    private var isFullScreen: Bool { window.styleMask.contains(.fullScreen) }

    private func initialScreen() -> NSScreen {
        let screens = NSScreen.screens
        if let n = options.displayIndex, n <= screens.count { return screens[n - 1] }
        if let id = settings.displayID, let match = screens.first(where: { $0.displayID == id }) { return match }
        if let name = settings.displayName, let match = screens.first(where: { $0.localizedName == name }) { return match }
        return NSScreen.main ?? screens.first!
    }

    private func moveWindow(to screen: NSScreen) {
        let visible = screen.visibleFrame
        let size = NSSize(width: (visible.width * 0.75).rounded(), height: (visible.height * 0.75).rounded())
        let origin = NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
        window.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    /// Puts the viewer on `screen`, full screen or not. A full-screen window has to
    /// leave full screen before it can move, so that case finishes in windowDidExitFullScreen.
    private func show(on screen: NSScreen, fullScreen: Bool) {
        let sameScreen = window.screen?.displayID == screen.displayID
        if isFullScreen {
            if sameScreen {
                if !fullScreen { window.toggleFullScreen(nil) }
            } else {
                pendingScreenMove = (screen, fullScreen)
                window.toggleFullScreen(nil)
            }
            return
        }
        if !sameScreen { moveWindow(to: screen) }
        if fullScreen { window.toggleFullScreen(nil) }
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        NSCursor.setHiddenUntilMouseMoves(true)
        reloadIfScreenSizeChanged()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        if let move = pendingScreenMove {
            pendingScreenMove = nil
            DispatchQueue.main.async { self.show(on: move.screen, fullScreen: move.fullScreen) }
        }
    }

    func windowDidChangeScreen(_ notification: Notification) {
        if let screen = window.screen {
            settings.displayID = screen.displayID
            settings.displayName = screen.localizedName
        }
        reloadIfScreenSizeChanged()
    }

    @objc private func screensChanged() {
        rebuildDisplayMenu()
        reloadIfScreenSizeChanged()
    }

    // MARK: - Folder

    private func startMonitoring() {
        monitor?.stop()
        session = Session()
        currentKey = nil
        currentURL = nil
        displayed = nil
        loadError = nil
        folderStatus = .scanning
        canvas.setImage(nil, fullPixelSize: .zero)

        if folderURL.standardizedFileURL.path == (Settings.defaultFolder as NSString).standardizingPath {
            // The usual PentaxWifi folder: create it if this Mac doesn't have it yet.
            try? FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        }

        let token = UUID()
        monitorToken = token
        let monitor = FolderMonitor(folder: folderURL)
        monitor.onUpdate = { [weak self] update in
            guard let self, self.monitorToken == token else { return }
            self.apply(update)
        }
        self.monitor = monitor
        refreshChrome()
        monitor.start()
    }

    private func apply(_ update: FolderUpdate) {
        session = update.session
        folderStatus = update.status

        if update.isInitialScan {
            if !waitingForNext, !session.isEmpty {
                show(shotAt: session.count - 1, reason: .initial)
            } else {
                refreshChrome()
            }
            return
        }

        // A new photo: jump to it (fullscreen.sh -l), or end the wait (-w).
        let newIndexes = update.newShotKeys.compactMap { session.index(ofKey: $0) }
        if let newest = newIndexes.max(), settings.followNewShots || currentKey == nil {
            waitingForNext = false
            show(shotAt: newest, reason: .newShot)
            return
        }

        if let key = currentKey {
            if let index = session.index(ofKey: key) {
                let file = session.shots[index].displayFile(preferring: settings.pairPreference)
                let rewritten = file.map { update.finishedPaths.contains($0.standardizedFileURL.path) } ?? false
                if file?.path != currentURL?.path || rewritten {
                    // The other half of a RAW+JPEG pair arrived, or the file was rewritten.
                    show(shotAt: index, reason: .refresh)
                } else {
                    lastIndex = index
                    refreshChrome()
                }
            } else if !session.isEmpty {
                // The photo on screen was deleted or moved away: show its neighbour.
                show(shotAt: min(lastIndex, session.count - 1), reason: .navigate)
            } else {
                clearPhoto()
            }
        } else {
            refreshChrome()
        }
    }

    private func clearPhoto() {
        currentKey = nil
        currentURL = nil
        displayed = nil
        loadError = nil
        loadToken = UUID()
        canvas.setImage(nil, fullPixelSize: .zero)
        refreshChrome()
    }

    // MARK: - Showing a photo

    private var currentIndex: Int? { currentKey.flatMap { session.index(ofKey: $0) } }

    private func show(shotAt index: Int, reason: ShowReason) {
        guard session.shots.indices.contains(index) else { return }
        let shot = session.shots[index]
        guard let url = shot.displayFile(preferring: settings.pairPreference) else { return }
        currentKey = shot.key
        currentURL = url
        lastIndex = index
        loadError = nil
        loadCurrent()
        refreshChrome(flashInfo: reason != .refresh)
        prefetchNeighbours(of: index)
        if isFullScreen, reason != .refresh { NSCursor.setHiddenUntilMouseMoves(true) }
    }

    /// Loads the photo on screen. The previous photo stays visible until the new one
    /// is decoded, so there is no flash of black between shots.
    private func loadCurrent(attempt: Int = 0) {
        guard let url = currentURL else { return }
        let token = UUID()
        loadToken = token
        let wantsFull = canvas.zoom == .actual
        loader.load(url, maxPixelSize: displayMaxPixel()) { [weak self] result in
            guard let self, self.loadToken == token else { return }
            guard let result else {
                self.handleLoadFailure(url: url, attempt: attempt)
                return
            }
            self.display(result)
            if wantsFull, !result.isFullResolution { self.loadFullResolution() }
        }
    }

    private func loadFullResolution() {
        guard let url = currentURL else { return }
        let token = loadToken
        loader.load(url, maxPixelSize: nil) { [weak self] result in
            guard let self, self.loadToken == token, let result, self.currentURL?.path == url.path else { return }
            self.display(result)
        }
    }

    private func display(_ result: LoadedImage) {
        displayed = result
        loadError = nil
        canvas.setImage(result.image, fullPixelSize: result.fullPixelSize)
        refreshChrome()
    }

    private func handleLoadFailure(url: URL, attempt: Int) {
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        let isRecent = modified.map { Date().timeIntervalSince($0) < 10 } ?? false
        if isRecent, attempt < 3 {
            // A file that has only just settled can still be finishing; try again shortly.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                guard let self, self.currentURL?.path == url.path else { return }
                self.loadCurrent(attempt: attempt + 1)
            }
            return
        }
        displayed = nil
        canvas.setImage(nil, fullPixelSize: .zero)
        loadError = "Can't open \(url.lastPathComponent).\nmacOS couldn't decode this file."
        refreshChrome()
    }

    private func prefetchNeighbours(of index: Int) {
        let maxPixel = displayMaxPixel()
        for neighbour in [index - 1, index + 1] where session.shots.indices.contains(neighbour) {
            if let url = session.shots[neighbour].displayFile(preferring: settings.pairPreference) {
                loader.prefetch(url, maxPixelSize: maxPixel)
            }
        }
    }

    private func zoomChanged(to mode: ZoomMode) {
        if mode == .actual, let displayed, !displayed.isFullResolution {
            loadFullResolution()
        }
        refreshChrome()
    }

    /// Photos are decoded at the screen's pixel size; 100% zoom loads the full image.
    private func displayMaxPixel() -> Int {
        let screen = window.screen ?? NSScreen.main
        let scale = screen?.backingScaleFactor ?? 2
        let size = screen?.frame.size ?? NSSize(width: 1920, height: 1080)
        return min(8192, Int(max(size.width, size.height) * scale))
    }

    private func reloadIfScreenSizeChanged() {
        let maxPixel = displayMaxPixel()
        guard maxPixel != lastMaxPixel else { return }
        lastMaxPixel = maxPixel
        if currentURL != nil { loadCurrent() }
    }

    // MARK: - Info bar, title and messages

    private func refreshChrome(flashInfo: Bool = false) {
        let folderText = (folderURL.path as NSString).abbreviatingWithTildeInPath
        if let index = currentIndex {
            let shot = session.shots[index]
            let name = shot.displayName(preferring: settings.pairPreference)
            window.title = "\(name) — \(index + 1) of \(session.count)"
            var info = "\(name)     \(index + 1) of \(session.count)     \(timeFormatter.string(from: shot.arrival))"
            if canvas.zoom == .actual { info += "     100%" }
            if index < session.count - 1 { info += "     Older photo · End shows the newest" }
            canvas.setInfo(info)
            canvas.setMessage(loadError)
        } else {
            window.title = "Tether Viewer — \(folderText)"
            canvas.setInfo(nil)
            canvas.setMessage(placeholder(folderText))
        }
        updateInfoVisibility(flash: flashInfo)
    }

    private func placeholder(_ folder: String) -> String {
        switch folderStatus {
        case .scanning:
            return "Looking for photos in\n\(folder)"
        case .missing:
            return "Folder not found:\n\(folder)\n\nChoose the folder PentaxWifi saves to with File > Choose Folder (⌘O)."
        case .unreadable:
            return "Can't read the folder\n\(folder)\n\nChoose another folder with File > Choose Folder (⌘O)."
        case .ok:
            if session.isEmpty {
                return "No photos in \(folder) yet.\n\nEach new photo appears here as soon as it has finished copying."
            }
            let earlier = session.count == 1 ? "1 earlier photo is" : "\(session.count) earlier photos are"
            return "Waiting for the next photo in\n\(folder)\n\n\(earlier) in this folder. Press ← to look back."
        }
    }

    private func updateInfoVisibility(flash: Bool) {
        if settings.pinInfo {
            canvas.setInfoVisible(true, animated: false)
            return
        }
        guard flash else { return }
        infoGeneration += 1
        let generation = infoGeneration
        canvas.setInfoVisible(true, animated: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, self.infoGeneration == generation, !self.settings.pinInfo else { return }
            self.canvas.setInfoVisible(false, animated: true)
        }
    }

    // MARK: - Keyboard

    func canvas(_ canvas: ImageCanvasView, handleKey event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch event.keyCode {
        case 123: goPrevious(nil)            // ←
        case 124: goNext(nil)                // →
        case 115: goFirst(nil)               // Home
        case 119: goNewest(nil)              // End
        case 53: escapePressed()             // Esc
        case 49: canvas.toggleZoom(at: nil)  // Space
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "z": canvas.toggleZoom(at: nil)
            case "f": window.toggleFullScreen(nil)
            case "i": toggleInfo(nil)
            case "l": goNewest(nil)
            default: return false
            }
        }
        return true
    }

    private func escapePressed() {
        if isFullScreen {
            window.toggleFullScreen(nil)
        } else if canvas.zoom == .actual {
            canvas.setZoom(.fit)
        }
    }

    // MARK: - Menu actions

    @objc func goPrevious(_ sender: Any?) {
        guard !session.isEmpty else { return }
        let index = currentIndex ?? session.count // while waiting, ← shows the newest existing photo
        if index > 0 { waitingForNext = false; show(shotAt: index - 1, reason: .navigate) }
    }

    @objc func goNext(_ sender: Any?) {
        guard let index = currentIndex, index + 1 < session.count else { return }
        show(shotAt: index + 1, reason: .navigate)
    }

    @objc func goFirst(_ sender: Any?) {
        guard !session.isEmpty else { return }
        waitingForNext = false
        show(shotAt: 0, reason: .navigate)
    }

    @objc func goNewest(_ sender: Any?) {
        guard !session.isEmpty else { return }
        waitingForNext = false
        show(shotAt: session.count - 1, reason: .navigate)
    }

    @objc func zoomActual(_ sender: Any?) { canvas.setZoom(.actual) }
    @objc func zoomFit(_ sender: Any?) { canvas.setZoom(.fit) }

    @objc func toggleInfo(_ sender: Any?) {
        settings.pinInfo.toggle()
        canvas.setInfoVisible(settings.pinInfo, animated: !settings.pinInfo)
    }

    @objc func toggleFollow(_ sender: Any?) { settings.followNewShots.toggle() }
    @objc func toggleStartFullScreen(_ sender: Any?) { settings.startInFullScreen.toggle() }

    @objc func toggleKeepAwake(_ sender: Any?) {
        settings.keepDisplayAwake.toggle()
        updateActivity()
    }

    @objc func setStartNewest(_ sender: Any?) { settings.startMode = .newest }
    @objc func setStartWait(_ sender: Any?) { settings.startMode = .waitForNext }

    @objc func preferJPEG(_ sender: Any?) { setPairPreference(.jpeg) }
    @objc func preferRAW(_ sender: Any?) { setPairPreference(.raw) }

    private func setPairPreference(_ preference: PairPreference) {
        settings.pairPreference = preference
        if let index = currentIndex { show(shotAt: index, reason: .refresh) }
    }

    @objc func chooseFolder(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = folderURL
        panel.prompt = "Watch This Folder"
        panel.message = "Choose the folder PentaxWifi saves your photos to."
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.folderURL = url
            self.settings.folderPath = url.path
            self.waitingForNext = false
            self.startMonitoring()
        }
    }

    @objc func showFolderInFinder(_ sender: Any?) {
        NSWorkspace.shared.open(folderURL)
    }

    @objc func showPhotoInFinder(_ sender: Any?) {
        guard let url = currentURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc func chooseDisplay(_ sender: NSMenuItem) {
        let screens = NSScreen.screens
        guard screens.indices.contains(sender.tag) else { return }
        let screen = screens[sender.tag]
        settings.displayID = screen.displayID
        settings.displayName = screen.localizedName
        show(on: screen, fullScreen: isFullScreen)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(toggleFollow(_:)): menuItem.state = settings.followNewShots ? .on : .off
        case #selector(toggleStartFullScreen(_:)): menuItem.state = settings.startInFullScreen ? .on : .off
        case #selector(toggleKeepAwake(_:)): menuItem.state = settings.keepDisplayAwake ? .on : .off
        case #selector(toggleInfo(_:)): menuItem.state = settings.pinInfo ? .on : .off
        case #selector(setStartNewest(_:)): menuItem.state = settings.startMode == .newest ? .on : .off
        case #selector(setStartWait(_:)): menuItem.state = settings.startMode == .waitForNext ? .on : .off
        case #selector(preferJPEG(_:)): menuItem.state = settings.pairPreference == .jpeg ? .on : .off
        case #selector(preferRAW(_:)): menuItem.state = settings.pairPreference == .raw ? .on : .off
        case #selector(zoomActual(_:)): menuItem.state = canvas.zoom == .actual ? .on : .off; return currentURL != nil
        case #selector(zoomFit(_:)): menuItem.state = canvas.zoom == .fit ? .on : .off; return currentURL != nil
        case #selector(showPhotoInFinder(_:)): return currentURL != nil
        case #selector(goPrevious(_:)): return !session.isEmpty && (currentIndex ?? session.count) > 0
        case #selector(goNext(_:)): return (currentIndex.map { $0 + 1 < session.count }) ?? false
        case #selector(goFirst(_:)), #selector(goNewest(_:)): return !session.isEmpty
        case #selector(chooseDisplay(_:)):
            let screens = NSScreen.screens
            let isCurrent = screens.indices.contains(menuItem.tag) && screens[menuItem.tag].displayID == window.screen?.displayID
            menuItem.state = isCurrent ? .on : .off
        default: break
        }
        return true
    }

    // MARK: - Menus

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === displayMenu { rebuildDisplayMenu() }
    }

    private func rebuildDisplayMenu() {
        displayMenu.removeAllItems()
        for (i, screen) in NSScreen.screens.enumerated() {
            let item = NSMenuItem(
                title: "\(i + 1). \(screen.localizedName)",
                action: #selector(chooseDisplay(_:)),
                keyEquivalent: i < 9 ? "\(i + 1)" : ""
            )
            item.keyEquivalentModifierMask = [.command, .option]
            item.tag = i
            item.target = self
            displayMenu.addItem(item)
        }
    }

    private func buildMenus() {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Tether Viewer", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Tether Viewer", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Tether Viewer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        addSubmenu(appMenu, titled: "Tether Viewer", to: main)

        let file = NSMenu(title: "File")
        file.addItem(item("Choose Folder…", #selector(chooseFolder(_:)), "o"))
        file.addItem(item("Show Folder in Finder", #selector(showFolderInFinder(_:)), "r", [.command, .shift]))
        file.addItem(item("Show Photo in Finder", #selector(showPhotoInFinder(_:)), "r"))
        file.addItem(.separator())
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        addSubmenu(file, titled: "File", to: main)

        let view = NSMenu(title: "View")
        view.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
            .keyEquivalentModifierMask = [.command, .control]
        view.addItem(item("Actual Size (100%)", #selector(zoomActual(_:)), "0"))
        view.addItem(item("Fit to Screen", #selector(zoomFit(_:)), "9"))
        view.addItem(item("Always Show Info Bar", #selector(toggleInfo(_:)), "i"))
        view.addItem(.separator())
        let displayItem = NSMenuItem(title: "Show on Display", action: nil, keyEquivalent: "")
        displayMenu.delegate = self
        displayItem.submenu = displayMenu
        view.addItem(displayItem)
        rebuildDisplayMenu()
        addSubmenu(view, titled: "View", to: main)

        let go = NSMenu(title: "Go")
        go.addItem(item("Previous Photo", #selector(goPrevious(_:)), Self.key(NSLeftArrowFunctionKey), []))
        go.addItem(item("Next Photo", #selector(goNext(_:)), Self.key(NSRightArrowFunctionKey), []))
        go.addItem(item("First Photo", #selector(goFirst(_:)), Self.key(NSUpArrowFunctionKey)))
        go.addItem(item("Newest Photo", #selector(goNewest(_:)), Self.key(NSDownArrowFunctionKey)))
        go.addItem(.separator())
        go.addItem(item("Jump to Each New Photo", #selector(toggleFollow(_:)), "j"))
        addSubmenu(go, titled: "Go", to: main)

        let opts = NSMenu(title: "Options")
        opts.addItem(item("Start in Full Screen", #selector(toggleStartFullScreen(_:))))
        opts.addItem(item("Keep Display Awake", #selector(toggleKeepAwake(_:))))
        opts.addItem(.separator())
        opts.addItem(NSMenuItem.sectionHeader(title: "At Launch"))
        opts.addItem(item("Show the Newest Photo", #selector(setStartNewest(_:))))
        opts.addItem(item("Wait for the Next Photo", #selector(setStartWait(_:))))
        opts.addItem(.separator())
        opts.addItem(NSMenuItem.sectionHeader(title: "RAW+JPEG Pairs"))
        opts.addItem(item("Show the JPEG (faster)", #selector(preferJPEG(_:))))
        opts.addItem(item("Show the RAW", #selector(preferRAW(_:))))
        addSubmenu(opts, titled: "Options", to: main)

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        addSubmenu(windowMenu, titled: "Window", to: main)
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = main
    }

    private func item(_ title: String, _ action: Selector, _ key: String = "",
                      _ modifiers: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        return item
    }

    private func addSubmenu(_ submenu: NSMenu, titled title: String, to main: NSMenu) {
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        holder.submenu = submenu
        main.addItem(holder)
    }

    private static func key(_ functionKey: Int) -> String {
        UnicodeScalar(UInt32(functionKey)).map { String(Character($0)) } ?? ""
    }
}
