import AppKit
import Foundation
@preconcurrency import ImageCaptureCore
import PTPKit

/// Connects the camera browser, the tethering engine and the window.
@MainActor
final class TetherController: ObservableObject {
    static let shared = TetherController()

    enum Mode: Equatable {
        case searching
        case connecting
        /// Full control through Pentax vendor commands.
        case tethered
        /// Fallback: standard PTP capture plus automatic download of new files.
        case basic
        case stopped
    }

    struct LoggedPhoto: Identifiable {
        let id = UUID()
        let name: String
        let detail: String
        let url: URL?
    }

    let settings = AppSettings()
    let log = FileLog()

    @Published private(set) var mode: Mode = .searching
    @Published private(set) var statusText = "Starting…"
    @Published private(set) var camera: CameraSummary?
    @Published private(set) var conditions: PentaxConditions?
    @Published private(set) var controls: [ExposureControl] = []
    @Published private(set) var captureState: CaptureState = .idle
    @Published private(set) var recentPhotos: [LoggedPhoto] = []
    @Published private(set) var problem: String?
    @Published private(set) var stuckPhoto = false
    @Published private(set) var liveViewActive = false
    @Published private(set) var liveViewImage: NSImage?
    @Published private(set) var logLines: [String] = []
    @Published private(set) var lastReportURL: URL?
    @Published private(set) var intervalRemaining: Int?

    private var browser: CameraBrowser?
    private var device: ICCameraDevice?
    private var engine: TetherEngine?
    private var loggingTransport: LoggingTransport?
    private var engineTask: Task<Void, Never>?
    private var intervalTask: Task<Void, Never>?
    private var started = false
    /// Events from an engine that has since been replaced are ignored.
    private var generation = 0
    /// The engine was started before Image Capture finished reading the card,
    /// so a failed vendor mode may only mean the camera was busy.
    private var engineStartedBeforeCatalog = false
    private var retriedAfterCatalog = false
    /// Basic mode downloads one file at a time.
    private var basicQueue: [ICCameraFile] = []
    private var basicDownloading = false
    /// More new files than this in one go means something other than a shot.
    private static let basicBatchLimit = 8

    private init() {}

    var hasCamera: Bool { device != nil }
    var canShoot: Bool { mode == .tethered || mode == .basic }
    var isTethered: Bool { mode == .tethered }

    // MARK: Logging

    func record(_ line: String) {
        log.write(line)
        logLines.append(line)
        if logLines.count > 400 { logLines.removeFirst(logLines.count - 400) }
    }

    private nonisolated func makeLogClosure() -> @Sendable (String) -> Void {
        { line in
            Task { @MainActor in TetherController.shared.record(line) }
        }
    }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        record(SystemInfo.summary)
        record("Save folder: \(settings.folderURL.path)")
        record("Log file: \(log.url.path)")
        let browser = CameraBrowser { [weak self] event in self?.handle(event) }
        self.browser = browser
        browser.start()
    }

    private func handle(_ event: CameraBrowser.Event) {
        switch event {
        case .log(let line):
            record(line)
        case .status(let text):
            statusText = text
        case .found(let cam):
            device = cam
            retriedAfterCatalog = false
            basicQueue = []
            basicDownloading = false
            mode = .connecting
            record("Using \(cam.name ?? "camera"), USB product ID \(hex4(cam.usbProductID))")
        case .sessionReady(let cam):
            startEngine(on: cam)
        case .catalogComplete:
            retryVendorModeIfCameraWasBusy()
        case .sessionFailed(let message):
            mode = .stopped
            statusText = "Couldn't open the camera"
            showProblem(message)
        case .removed:
            record("Camera disconnected")
            if !basicQueue.isEmpty {
                record("Dropped \(basicQueue.count) basic mode downloads that hadn't started")
            }
            basicQueue = []
            basicDownloading = false
            stopInterval()
            engineTask?.cancel()
            let oldEngine = engine
            Task { await oldEngine?.stop() }
            engine = nil
            generation += 1
            device = nil
            camera = nil
            conditions = nil
            controls = []
            captureState = .idle
            liveViewActive = false
            liveViewImage = nil
            mode = .searching
            statusText = "Looking for a Pentax camera on USB…"
        case .itemsAdded(let items):
            guard mode == .basic else { return }
            let files = items.compactMap { $0 as? ICCameraFile }
            guard !files.isEmpty else { return }
            if files.count > Self.basicBatchLimit {
                record("Basic mode: \(files.count) files appeared at once (a card change, not a shot); not downloading them")
                return
            }
            for file in files {
                record("Basic mode: new file on camera \(file.name ?? "?")")
                basicQueue.append(file)
            }
            downloadNextBasic()
        }
    }

    private func downloadNextBasic() {
        guard !basicDownloading, mode == .basic, device != nil, !basicQueue.isEmpty else { return }
        let file = basicQueue.removeFirst()
        basicDownloading = true
        captureState = .downloading(name: file.name ?? "photo", received: 0)
        let folder = settings.folderURL
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        browser?.downloadBasic(file, to: folder) { [weak self] name, error in
            guard let self else { return }
            self.basicDownloading = false
            self.captureState = .idle
            if let error {
                self.record("Basic mode download failed: \(error)")
                if self.device != nil { self.showProblem("Download failed: \(error)") }
            } else {
                let saved = name ?? file.name ?? "photo"
                self.record("Basic mode saved \(saved)")
                self.addPhoto(name: saved, detail: "saved by basic mode", url: folder.appendingPathComponent(saved))
            }
            self.downloadNextBasic()
        }
    }

    /// If vendor mode failed only because Image Capture was still reading the
    /// card, try once more now that it has finished.
    private func retryVendorModeIfCameraWasBusy() {
        guard mode == .basic, engineStartedBeforeCatalog, !retriedAfterCatalog,
              browser?.catalogComplete == true, camera?.model != nil else { return }
        retriedAfterCatalog = true
        record("The camera finished reading its card; trying Pentax control mode again")
        reconnect()
    }

    private func startEngine(on cam: ICCameraDevice) {
        engineTask?.cancel()
        engineStartedBeforeCatalog = browser?.catalogComplete != true
        let logLine = makeLogClosure()
        let transport = LoggingTransport(ICCTransport(camera: cam), log: logLine)
        transport.verbose = settings.verboseLogging
        loggingTransport = transport
        let config = engineConfig()
        generation += 1
        let myGeneration = generation
        let engine = TetherEngine(transport: transport, usbProductID: Int(cam.usbProductID), config: config,
                                  log: logLine,
                                  emit: { event in
                                      Task { @MainActor in TetherController.shared.handle(event, generation: myGeneration) }
                                  })
        self.engine = engine
        mode = .connecting
        engineTask = Task.detached { await engine.run() }
    }

    private func engineConfig() -> EngineConfig {
        EngineConfig(folder: settings.folderURL, blockSize: max(64, settings.blockSizeKB) * 1024, reverseFocus: settings.reverseFocus)
    }

    /// Call after a setting changes.
    func settingsChanged() {
        loggingTransport?.verbose = settings.verboseLogging
        let config = engineConfig()
        Task { await engine?.update(config) }
    }

    private func handle(_ event: TetherEvent, generation eventGeneration: Int) {
        guard eventGeneration == generation else { return }
        switch event {
        case .status(let text):
            statusText = text
        case .connected(let summary):
            camera = summary
            mode = summary.vendorMode ? .tethered : .basic
            statusText = summary.vendorMode ? "Ready" : "Basic mode"
            if !summary.vendorMode {
                record("Basic mode: the camera's own capture command and automatic download of new files")
                retryVendorModeIfCameraWasBusy()
            }
        case .conditions(let c):
            conditions = c
        case .controls(let list):
            controls = list
        case .capture(let state):
            captureState = state
        case .photoSaved(let photo):
            let mb = Double(photo.bytes) / 1_048_576
            addPhoto(name: photo.url.lastPathComponent,
                     detail: String(format: "%.1f MB in %.1f s", mb, photo.seconds),
                     url: photo.url)
            problem = nil
        case .liveViewFrame(let data):
            liveViewImage = NSImage(data: data)
        case .liveViewActive(let on):
            liveViewActive = on
            if !on { liveViewImage = nil }
        case .problem(let message):
            showProblem(message)
        case .stuckPhoto(let stuck):
            stuckPhoto = stuck
        case .diagnosticsReport(let text):
            lastReportURL = log.writeReport(text, prefix: "CameraCheck")
            record("Camera check saved to \(lastReportURL?.path ?? "(not saved)")")
            log.write("\n" + text)
            statusText = "Camera check saved"
        case .stopped(let reason):
            stopInterval()
            liveViewActive = false
            liveViewImage = nil
            captureState = .idle
            if let reason {
                showProblem(reason + " Choose Camera > Reconnect to try again.")
            }
            mode = .stopped
            statusText = "Not connected"
            engine = nil
        }
    }

    private func addPhoto(name: String, detail: String, url: URL?) {
        recentPhotos.insert(LoggedPhoto(name: name, detail: detail, url: url), at: 0)
        if recentPhotos.count > 30 { recentPhotos.removeLast(recentPhotos.count - 30) }
    }

    func showProblem(_ message: String) {
        problem = message
        record("PROBLEM: \(message)")
    }

    func dismissProblem() { problem = nil }

    // MARK: Commands

    func takePhoto() {
        switch mode {
        case .tethered:
            let af = settings.autofocusOnCapture
            Task { await engine?.enqueue(.capture(autofocus: af)) }
        case .basic:
            record("Basic mode: asking the camera to take a picture")
            browser?.takePictureBasic()
        default:
            break
        }
    }

    func autofocus() {
        Task { await engine?.enqueue(.autofocusOnly) }
    }

    func focus(steps: Int) {
        Task { await engine?.enqueue(.focus(steps: steps)) }
    }

    func set(_ control: ExposureControl, to value: Int64) {
        record("Setting \(control.title) to \(ExposureControl.label(control.kind, value, allowed: control.allowed))")
        Task { await engine?.enqueue(.setProperty(code: control.code, value: value)) }
    }

    func refreshControls() {
        Task { await engine?.enqueue(.refreshControls) }
    }

    func setLiveView(_ on: Bool) {
        Task { await engine?.enqueue(.liveView(on)) }
    }

    func discardStuckPhoto() {
        Task { await engine?.enqueue(.discardStuckPhoto) }
    }

    func runCameraCheck() {
        guard let engine else {
            showProblem("Connect the camera first.")
            return
        }
        var environment = SystemInfo.summary
        if let device {
            environment += "\nImage Capture device: \(device.name ?? "?") USB \(hex4(device.usbVendorID)):\(hex4(device.usbProductID))"
        }
        statusText = "Running camera check…"
        Task { await engine.enqueue(.diagnostics(environment: environment)) }
    }

    func reconnect() {
        record("Reconnecting")
        problem = nil
        stopInterval()
        let oldTask = engineTask
        let oldEngine = engine
        engine = nil
        generation += 1
        Task { @MainActor in
            await oldEngine?.stop()
            _ = await oldTask?.value
            if let device = self.device {
                self.mode = .connecting
                if device.hasOpenSession {
                    self.startEngine(on: device)
                } else {
                    self.browser?.reopen()
                }
            } else {
                self.mode = .searching
                self.statusText = "Looking for a Pentax camera on USB…"
            }
        }
    }

    func disconnect() {
        record("Disconnecting")
        stopInterval()
        let oldTask = engineTask
        let oldEngine = engine
        engine = nil
        generation += 1
        Task { @MainActor in
            await oldEngine?.stop()
            _ = await oldTask?.value
            self.browser?.closeSession()
            self.mode = .stopped
            self.statusText = "Disconnected. Choose Camera > Reconnect to connect again."
        }
    }

    /// Leaves live view and vendor mode before the app quits, so the camera
    /// goes back to normal. Gives up after 4 seconds.
    func shutdown(then done: @escaping @MainActor () -> Void) {
        stopInterval()
        guard let engine, let task = engineTask else {
            browser?.closeSession()
            log.flush()
            // Answer after the app has been told to wait, not before.
            Task { @MainActor in done() }
            return
        }
        record("Quitting: returning the camera to normal")
        Task { @MainActor in
            await engine.stop()
            let finished = await withTaskGroup(of: Bool.self, returning: Bool.self) { group in
                group.addTask { _ = await task.value; return true }
                group.addTask { try? await Task.sleep(nanoseconds: 4_000_000_000); return false }
                let first = await group.next() ?? false
                group.cancelAll()
                return first
            }
            if !finished { self.record("Camera didn't answer in time; quitting anyway") }
            self.browser?.closeSession()
            self.log.flush()
            done()
        }
    }

    // MARK: Interval shooting

    func startInterval() {
        guard canShoot else { return }
        stopInterval()
        let seconds = max(2, settings.intervalSeconds)
        let count = max(1, settings.intervalCount)
        record("Interval shooting: \(count) photos, every \(seconds) s")
        intervalRemaining = count
        intervalTask = Task { @MainActor in
            for shot in 1...count {
                if Task.isCancelled { break }
                self.intervalRemaining = count - shot + 1
                self.takePhoto()
                if shot == count { break }
                try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
            }
            self.intervalRemaining = nil
        }
    }

    func stopInterval() {
        intervalTask?.cancel()
        intervalTask = nil
        intervalRemaining = nil
    }

    // MARK: Folder and other apps

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = settings.folderURL
        panel.prompt = "Use Folder"
        panel.message = "Photos from the camera are saved here. Pick the folder Tether Viewer watches."
        if panel.runModal() == .OK, let url = panel.url {
            settings.folderPath = url.path
            record("Save folder: \(url.path)")
            settingsChanged()
        }
    }

    func useTetherViewerFolder() {
        settings.folderPath = AppSettings.tetherViewerFolder()
        record("Save folder: \(settings.folderPath)")
        settingsChanged()
    }

    func revealFolder() {
        let url = settings.folderURL
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func revealLogs() {
        log.flush()
        NSWorkspace.shared.activateFileViewerSelecting([lastReportURL ?? log.url])
    }

    func openTetherViewer() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: AppSettings.tetherViewerBundleID) else {
            showProblem("Tether Viewer isn't installed. Drag it from its DMG into Applications.")
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}
