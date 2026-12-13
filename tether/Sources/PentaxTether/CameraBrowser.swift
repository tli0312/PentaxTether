import Foundation
@preconcurrency import ImageCaptureCore
import PTPKit

/// Finds a Pentax camera on USB with ImageCaptureCore, opens a session and
/// reports what happens. Delegate calls arrive on the main thread and are
/// passed on to the main actor.
final class CameraBrowser: NSObject, ICDeviceBrowserDelegate, ICCameraDeviceDelegate, @unchecked Sendable {
    enum Event {
        case log(String)
        case status(String)
        case found(ICCameraDevice)
        case sessionReady(ICCameraDevice)
        case sessionFailed(String)
        case removed
        /// Files that appeared on the card after Image Capture finished reading it.
        case itemsAdded([ICCameraItem])
        /// Image Capture finished reading the card (it may come after sessionReady
        /// when the wait ran out).
        case catalogComplete
    }

    /// How long to wait for Image Capture to read the card before trying the
    /// camera anyway. While it reads, the camera doesn't answer other commands:
    /// in the 12 December test a K-3 Mark III with a full card was still being
    /// read after 75 s, and commands sent after 8 s got no answer.
    static let catalogWait: TimeInterval = 180

    private let browser = ICDeviceBrowser()
    private(set) var camera: ICCameraDevice?
    private var readyTimer: Timer?
    private var sessionReported = false
    private var sessionOpenedAt = Date()
    /// Files Image Capture has listed so far while reading the card.
    private var filesListed = 0
    private(set) var catalogComplete = false
    private let onEvent: @MainActor (Event) -> Void

    init(onEvent: @escaping @MainActor (Event) -> Void) {
        self.onEvent = onEvent
        super.init()
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue) ?? .camera
    }

    private func send(_ event: Event) {
        let handler = onEvent
        Task { @MainActor in handler(event) }
    }

    func start() {
        send(.status("Looking for a Pentax camera on USB…"))
        browser.start()
    }

    func stopBrowsing() {
        browser.stop()
    }

    /// Opens a session on the current camera again, after a disconnect.
    func reopen() {
        guard let camera else {
            send(.status("No camera connected"))
            return
        }
        open(camera)
    }

    func closeSession() {
        readyTimer?.invalidate()
        readyTimer = nil
        sessionReported = false
        catalogComplete = false
        camera?.requestCloseSession()
    }

    /// Basic mode: the standard PTP capture command, through ImageCaptureCore.
    func takePictureBasic() {
        camera?.requestTakePicture()
    }

    func downloadBasic(_ file: ICCameraFile, to folder: URL, completion: @escaping @MainActor (String?, String?) -> Void) {
        let options: [ICDownloadOption: Any] = [.downloadsDirectoryURL: folder, .overwrite: false]
        _ = file.requestDownload(options: options) { name, error in
            Task { @MainActor in completion(name, error?.localizedDescription) }
        }
    }

    private func open(_ camera: ICCameraDevice) {
        sessionReported = false
        catalogComplete = false
        filesListed = 0
        sessionOpenedAt = Date()
        send(.status("Opening \(camera.name ?? "camera")…"))
        camera.requestOpenSession()
    }

    private func reportSessionReady(_ camera: ICCameraDevice, why: String) {
        guard !sessionReported else { return }
        sessionReported = true
        readyTimer?.invalidate()
        readyTimer = nil
        send(.log("Session ready (\(why))"))
        send(.sessionReady(camera))
    }

    // MARK: ICDeviceBrowserDelegate

    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        let vid = Int(device.usbVendorID)
        let pid = Int(device.usbProductID)
        send(.log("Found device \"\(device.name ?? "?")\" USB \(hex4(vid)):\(hex4(pid))"))
        guard camera == nil, let cam = device as? ICCameraDevice else { return }
        guard vid == PentaxModel.usbVendorID else {
            send(.log("Not a Pentax/Ricoh camera; ignoring it"))
            return
        }
        camera = cam
        cam.delegate = self
        send(.found(cam))
        open(cam)
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        guard device === camera else { return }
        cameraGone()
    }

    private func cameraGone() {
        readyTimer?.invalidate()
        readyTimer = nil
        camera = nil
        sessionReported = false
        catalogComplete = false
        send(.removed)
    }

    // MARK: ICDeviceDelegate

    func didRemove(_ device: ICDevice) {
        guard device === camera else { return }
        cameraGone()
    }

    func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        if let error {
            send(.sessionFailed("Couldn't open the camera: \(error.localizedDescription). Quit Image Capture, Photos, PentaxWifi and other photo apps, then choose Camera > Reconnect."))
            return
        }
        send(.log("Session open"))
        // The catalog can be complete before this arrives (an empty card).
        guard !sessionReported else { return }
        send(.status("Reading the camera's memory card…"))
        // The camera only answers our commands once Image Capture has finished
        // reading the card. A full card can take minutes, so show progress and
        // only give up waiting after catalogWait.
        readyTimer?.invalidate()
        readyTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            guard let self, let cam = self.camera, !self.sessionReported else {
                timer.invalidate()
                return
            }
            let waited = Date().timeIntervalSince(self.sessionOpenedAt)
            if waited >= CameraBrowser.catalogWait {
                self.reportSessionReady(cam, why: "card still being read after \(Int(waited)) s, \(self.filesListed) files so far; trying anyway")
            } else {
                let files = self.filesListed > 0 ? ", \(self.filesListed) files so far" : ""
                self.send(.status("Reading the camera's memory card (\(Int(waited)) s\(files))… A card with many photos takes a while."))
            }
        }
    }

    func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {
        send(.log("Session closed" + (error.map { ": \($0.localizedDescription)" } ?? "")))
    }

    func deviceDidBecomeReady(_ device: ICDevice) {
        send(.log("Device ready"))
    }

    func device(_ device: ICDevice, didEncounterError error: Error?) {
        if let error { send(.log("Image Capture error: \(error.localizedDescription)")) }
    }

    // MARK: ICCameraDeviceDelegate

    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        guard device === camera, !catalogComplete else { return }
        catalogComplete = true
        let waited = Date().timeIntervalSince(sessionOpenedAt)
        send(.log(String(format: "Card catalog complete after %.1f s (%ld files listed while reading)", waited, filesListed)))
        reportSessionReady(device, why: "card catalog complete")
        send(.catalogComplete)
    }

    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {
        // Until the catalog is complete, added items are files already on the
        // card, not new photos. 0.1.1 passed them on and basic mode copied a
        // K-3 Mark III's old card files into the save folder.
        guard catalogComplete else {
            filesListed += items.count
            return
        }
        send(.itemsAdded(items))
    }

    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}

    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}

    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}

    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}

    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}

    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {
        let bytes = [UInt8](eventData)
        send(.log("PTP event [\(Hex.string(bytes, limit: 32))]"))
    }

    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {
        send(.log("Camera access restriction removed"))
    }

    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {
        send(.log("Camera access restriction on (the camera may be locked or busy)"))
    }
}

func hex4<T: BinaryInteger>(_ value: T) -> String {
    let s = String(Int(value), radix: 16, uppercase: true)
    return String(repeating: "0", count: max(0, 4 - s.count)) + s
}
