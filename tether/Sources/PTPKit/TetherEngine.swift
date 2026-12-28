import Foundation

/// Something the app asks the camera to do. All camera traffic goes through
/// one loop, so commands never overlap with status polls or downloads.
public enum TetherCommand: Sendable {
    case capture(autofocus: Bool)
    /// Experimental: InitiateCapture with focus mode 1 (focus without release).
    case autofocusOnly
    /// Experimental: positive steps focus farther, negative nearer.
    case focus(steps: Int)
    case setProperty(code: UInt16, value: Int64)
    case refreshControls
    /// Experimental: PC live view through 0xD035 and 0x9006.
    case liveView(Bool)
    /// Tells the camera to drop a captured file that couldn't be downloaded.
    case discardStuckPhoto
    case diagnostics(environment: String)
}

public struct EngineConfig: Sendable {
    public var folder: URL
    /// Bytes asked for per 0x900D block.
    public var blockSize: Int
    /// Swap near and far for focus commands, in case a body's sign is the other way.
    public var reverseFocus: Bool
    public var pollInterval: TimeInterval

    public init(folder: URL, blockSize: Int = 2 * 1024 * 1024, reverseFocus: Bool = false, pollInterval: TimeInterval = 0.15) {
        self.folder = folder
        self.blockSize = blockSize
        self.reverseFocus = reverseFocus
        self.pollInterval = pollInterval
    }
}

public struct CameraSummary: Sendable, Equatable {
    public var displayName: String
    public var deviceModel: String
    public var firmware: String
    public var model: PentaxModel?
    public var vendorMode: Bool
    public var vendorFlags: UInt32?
}

public struct ExposureControl: Sendable, Identifiable, Equatable {
    public enum Kind: String, Sendable { case aperture, shutter, iso, exposureComp }
    public var id: UInt16 { code }
    public var kind: Kind
    public var code: UInt16
    public var title: String
    public var dataType: PTPDataType
    public var current: Int64
    public var allowed: [Int64]
    public var labels: [String]
    public var changeable: Bool

    public var currentLabel: String {
        if let i = allowed.firstIndex(of: current) { return labels[i] }
        return ExposureControl.label(kind, current, allowed: allowed)
    }

    public static func label(_ kind: Kind, _ v: Int64, allowed: [Int64]) -> String {
        switch kind {
        case .aperture: return PentaxFormat.aperture(Double(v) / 100)
        case .shutter: return PentaxFormat.shutter(v)
        case .iso: return PentaxFormat.iso(v)
        case .exposureComp: return PentaxFormat.evRaw(v, allowed: allowed)
        }
    }
}

/// How photos come off the camera.
public enum TransferPath: String, Sendable {
    /// Pentax "transfer candidate" commands 0x900B to 0x900E (K-1, KP, K-3 Mark III).
    case candidate = "Pentax transfer candidate (0x900B)"
    /// Standard PTP GetObjectInfo / GetPartialObject / GetObject, acknowledged
    /// with Pentax 0x9003. Used by older bodies such as the 645Z.
    case standard = "standard PTP GetObject"
}

public struct SavedPhoto: Sendable, Equatable {
    public var url: URL
    public var bytes: Int
    public var seconds: TimeInterval
    public var check: String
}

public enum CaptureState: Sendable, Equatable {
    case idle
    case waitingForCamera
    case downloading(name: String, received: Int)
}

public enum TetherEvent: Sendable {
    case status(String)
    case connected(CameraSummary)
    case conditions(PentaxConditions)
    case controls([ExposureControl])
    case capture(CaptureState)
    case photoSaved(SavedPhoto)
    case liveViewFrame(Data)
    case liveViewActive(Bool)
    case problem(String)
    case stuckPhoto(Bool)
    case diagnosticsReport(String)
    case stopped(String?)
}

/// Writes a finished file into the session folder.
public protocol PhotoWriting: Sendable {
    func write(_ data: [UInt8], folder: URL, preferredName: String) throws -> URL
}

public struct DiskPhotoWriter: PhotoWriting {
    public init() {}

    /// Atomic write: Foundation writes a hidden temporary file in the same
    /// folder and renames it, so a folder watcher never sees half a photo.
    public func write(_ data: [UInt8], folder: URL, preferredName: String) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = FileNaming.uniqueURL(in: folder, fileName: preferredName) { fm.fileExists(atPath: $0.path) }
        try Data(data).write(to: url, options: .atomic)
        return url
    }
}

/// Runs a tethering session over any PTP transport: vendor-mode handshake,
/// status polling, capture, download, settings, focus and live view.
public actor TetherEngine {
    private let camera: PentaxCamera
    private let usbProductID: Int?
    private let log: @Sendable (String) -> Void
    private let emit: @Sendable (TetherEvent) -> Void
    private let writer: PhotoWriting
    private var config: EngineConfig

    private var queue: [TetherCommand] = []
    private var stopping = false
    private var model: PentaxModel?
    private var deviceInfo: DeviceInfo?
    private var deviceInfoRaw: [UInt8] = []
    private var vendorMode = false
    private var vendorFlags: UInt32?
    private var lastConditions: PentaxConditions?
    private var controls: [ExposureControl] = []
    private var unsupportedProps: Set<UInt16> = []
    private var lastControlsRefresh = Date.distantPast
    private var exposureChangedSinceRefresh = false
    private var pendingCaptureDeadline: Date?
    private var failedHandles: [UInt32: Int] = [:]
    private var ignoredHandles: Set<UInt32> = []
    private var liveView = false
    private var liveViewErrors = 0
    private var consecutiveFailures = 0
    private var photosThisSession = 0

    // Standard GetObject download (645Z and other bodies without 0x900B).
    private var transferPath: TransferPath = .candidate
    /// Files on the card that aren't new photos: those there at connect, and
    /// those already downloaded. Nil until the first list is read.
    private var knownHandles: Set<UInt32>?
    private var skippedObjects: Set<UInt32> = []
    private var objectFailures: [UInt32: Int] = [:]
    private var lastHandleCheck = Date.distantPast
    private var partialObjectWorks = true
    private var flagSince: Date?
    private var flagHandle: UInt32 = 0
    private var flagHandled = false
    private var warnedNoNewFile = false

    public init(transport: PTPTransport,
                usbProductID: Int?,
                config: EngineConfig,
                writer: PhotoWriting = DiskPhotoWriter(),
                log: @escaping @Sendable (String) -> Void,
                emit: @escaping @Sendable (TetherEvent) -> Void) {
        self.camera = PentaxCamera(transport: transport)
        self.usbProductID = usbProductID
        self.config = config
        self.writer = writer
        self.log = log
        self.emit = emit
    }

    public func update(_ config: EngineConfig) { self.config = config }

    public func enqueue(_ command: TetherCommand) { queue.append(command) }

    public func stop() { stopping = true }

    // MARK: Session

    /// Connects, then polls and serves commands until stopped or cancelled.
    /// Always tries to leave vendor mode on the way out.
    public func run() async {
        await connect()
        var reason: String?
        while !stopping && !Task.isCancelled {
            do {
                try await step()
                consecutiveFailures = 0
            } catch PTPError.cancelled {
                break
            } catch {
                consecutiveFailures += 1
                log("loop error \(consecutiveFailures): \(error)")
                if consecutiveFailures >= 5 {
                    reason = "Lost contact with the camera: \(error)"
                    break
                }
                await sleep(0.5)
            }
        }
        await disconnect()
        emit(.stopped(reason))
    }

    private func connect() async {
        emit(.status("Reading camera information…"))
        do {
            deviceInfoRaw = try await camera.deviceInfoBytes()
            deviceInfo = try DeviceInfo(deviceInfoRaw)
            log("DeviceInfo: model=\"\(deviceInfo?.model ?? "")\" firmware=\"\(deviceInfo?.deviceVersion ?? "")\" vendorExt=0x\(String(deviceInfo?.vendorExtensionID ?? 0, radix: 16)) ops=\(deviceInfo?.operations.count ?? 0)")
        } catch {
            log("GetDeviceInfo failed: \(error)")
        }
        model = PentaxModel.identify(deviceModel: deviceInfo?.model, usbProductID: usbProductID)
        let name = model.map { "PENTAX \($0.name)" } ?? deviceInfo?.model ?? "Camera"
        guard let model else {
            log("No vendor-mode entry for model \"\(deviceInfo?.model ?? "?")\" pid=\(usbProductID.map { String(format: "0x%04X", $0) } ?? "?")")
            emit(.connected(summary(name: name)))
            emit(.problem("PentaxTether doesn't know this camera model, so only basic mode is available."))
            return
        }
        log("Identified \(model.name): model number \(model.modelNumber), extension \(model.extensionVersion), focus \(model.focusFamily.rawValue)")
        if let pid = usbProductID, pid != model.usbProductID {
            log(String(format: "note: USB product ID 0x%04X differs from the expected 0x%04X", pid, model.usbProductID))
        }
        emit(.status("Starting Pentax vendor mode…"))
        do {
            let result = try await camera.setVendorMode(model, enabled: true)
            if result.isOK {
                vendorMode = true
                vendorFlags = result.params.count >= 2 ? result.params[1] : nil
                log("Vendor mode on, response params \(result.params)")
            } else {
                log("SetVendorMode refused: \(PTPCode.responseName(result.code))")
                emit(.problem("The camera refused Pentax control mode (\(PTPCode.responseName(result.code))). Make sure it shows the normal shooting screen, then choose Camera > Reconnect."))
            }
        } catch {
            log("SetVendorMode failed: \(error)")
            emit(.problem("Couldn't start Pentax control mode: \(error)"))
        }
        emit(.connected(summary(name: name)))
        guard vendorMode else { return }
        transferPath = model.newTransfer ? .candidate : .standard
        log("Download path: \(transferPath.rawValue)")
        if transferPath == .standard { await readKnownHandles() }
        if let c = try? await camera.conditions() {
            lastConditions = c
            emit(.conditions(c))
            log("Initial conditions (\(c.raw.count) bytes): \(c.summary)")
        }
        await refreshControls()
        emit(.status("Ready"))
    }

    private func summary(name: String) -> CameraSummary {
        CameraSummary(displayName: name, deviceModel: deviceInfo?.model ?? "", firmware: deviceInfo?.deviceVersion ?? "",
                      model: model, vendorMode: vendorMode, vendorFlags: vendorFlags)
    }

    private func disconnect() async {
        if liveView {
            _ = try? await camera.setProp(PentaxProp.usbLiveViewMode, bytes: [0])
            liveView = false
            emit(.liveViewActive(false))
        }
        if vendorMode, let model {
            do {
                let r = try await camera.setVendorMode(model, enabled: false)
                log("Vendor mode off: \(PTPCode.responseName(r.code))")
            } catch {
                log("Leaving vendor mode failed: \(error)")
            }
            vendorMode = false
        }
    }

    // MARK: Loop

    private func step() async throws {
        if !queue.isEmpty {
            let command = queue.removeFirst()
            await handle(command)
            return
        }
        guard vendorMode else {
            await sleep(0.3)
            return
        }
        if liveView {
            try await liveViewStep()
            return
        }
        let c = try await camera.conditions()
        if c != lastConditions { emit(.conditions(c)) }
        if let old = lastConditions, TetherEngine.exposureChanged(old, c) { exposureChangedSinceRefresh = true }
        lastConditions = c
        if transferPath == .standard {
            if await standardStep(c) { return }
        } else if c.hasCandidate && !ignoredHandles.contains(c.candidateHandle) {
            await download(handle: c.candidateHandle)
            return
        }
        if let deadline = pendingCaptureDeadline, Date() > deadline {
            pendingCaptureDeadline = nil
            emit(.capture(.idle))
            emit(.problem("The camera didn't report a new photo. Check that a shot was taken (memory card, focus, flash ready)."))
        }
        // Re-read the setting lists when the camera's dials changed something,
        // at most every 3 s, and otherwise every 10 s (shutter speed isn't in the
        // status block, so a dial change there shows up within 10 s). 0.1.1 read them every
        // 4 s, which was most of the log and up to 0.6 s of every 4 on the KP.
        let sinceRefresh = Date().timeIntervalSince(lastControlsRefresh)
        if !c.isBusy && pendingCaptureDeadline == nil
            && ((exposureChangedSinceRefresh && sinceRefresh > 3) || sinceRefresh > 10) {
            await refreshControls()
        }
        await sleep(config.pollInterval)
    }

    private func handle(_ command: TetherCommand) async {
        switch command {
        case .capture(let autofocus): await capture(focusMode: autofocus ? 3 : 2)
        case .autofocusOnly: await capture(focusMode: 1)
        case .focus(let steps): await focus(steps: steps)
        case .setProperty(let code, let value): await setProperty(code: code, value: value)
        case .refreshControls: await refreshControls()
        case .liveView(let on): await setLiveView(on)
        case .discardStuckPhoto: await discardStuckPhoto()
        case .diagnostics(let environment): await runDiagnostics(environment: environment)
        }
    }

    private func requireVendorMode(_ what: String) -> Bool {
        if !vendorMode { emit(.problem("\(what) needs Pentax control mode, which isn't active.")) }
        return vendorMode
    }

    // MARK: Capture and download

    private func capture(focusMode: UInt32) async {
        guard requireVendorMode(focusMode == 1 ? "Autofocus" : "Taking a photo") else { return }
        do {
            var c = try await camera.conditions()
            var waited = 0.0
            while c.isBusy && waited < 5 {
                await sleep(0.25); waited += 0.25
                c = try await camera.conditions()
            }
            lastConditions = c
            if c.isMovieMode {
                emit(.problem("The camera is in movie mode. Switch it to still photos."))
                return
            }
            if c.needsHeldBulb {
                emit(.problem("Bulb needs the camera's Bulb timer in this version. Turn the timer on in the camera, or use a timed shutter speed."))
                return
            }
            if c.isContinuousDrive {
                emit(.problem("The camera is set to continuous shooting. Set the drive mode to single frame for tethered shots."))
                return
            }
            if c.isBusy { log("camera still busy after 5 s; trying anyway") }
            var result = try await camera.initiateCapture(releaseMode: 0, focusMode: focusMode)
            var tries = 1
            while result.code == PTPCode.deviceBusy && tries < 4 {
                await sleep(0.4)
                result = try await camera.initiateCapture(releaseMode: 0, focusMode: focusMode)
                tries += 1
            }
            guard result.isOK else {
                emit(.problem("The camera refused the shot (\(PTPCode.responseName(result.code)))."))
                return
            }
            guard focusMode != 1 else { return }
            let shutter = controls.first { $0.kind == .shutter }.flatMap { PentaxFormat.shutterSeconds($0.current) } ?? 0
            pendingCaptureDeadline = Date().addingTimeInterval(20 + max(0, shutter) * 1.5)
            emit(.capture(.waitingForCamera))
        } catch {
            emit(.problem("Taking the photo failed: \(error)"))
        }
    }

    private func download(handle: UInt32) async {
        let started = Date()
        do {
            let info: PentaxCandidateInfo
            do {
                info = try await camera.candidateInfo()
            } catch PTPError.response(let code, _) where code == PTPCode.operationNotSupported {
                // The 645Z answers this way (December 2026 report): it has no
                // transfer-candidate commands and hands photos over with
                // standard GetObject instead. Switch for the rest of the session.
                log("Pentax.GetTransferCandidateFileInfo isn't supported by this camera; switching to standard PTP download (GetObject) for this session")
                transferPath = .standard
                lastHandleCheck = .distantPast
                _ = await downloadNewObjects(statusHandle: handle)
                return
            }
            let name = info.fileName ?? FileNaming.generatedName(extension: info.formatExtension)
            log("Candidate 0x\(String(handle, radix: 16)): \(name) format=\(info.format) quality=\(info.quality) size=\(info.sizeCode)")
            emit(.capture(.downloading(name: name, received: 0)))

            var assembler = TransferAssembler()
            var commands = 0
            var lastProgress = Date()
            transfer: while true {
                commands += 1
                guard commands < 100_000 else { throw PTPError.malformed("too many file commands") }
                let op = try await camera.fileOperation()
                if commands == 1 && op.kind != .begin { throw PTPError.malformed("first file command was \(op)") }
                if commands <= 3 || op.kind != .read { log("file command \(op)") }
                switch op.kind {
                case .end?:
                    try assembler.apply(op)
                    break transfer
                case .read?:
                    try assembler.apply(op)
                    guard op.value > 0 else { throw PTPError.malformed("read of \(op.value) bytes") }
                    var remaining = Int(op.value)
                    while remaining > 0 {
                        if stopping || Task.isCancelled { throw PTPError.cancelled }
                        let request = min(remaining, max(64 * 1024, config.blockSize))
                        let block = try await camera.dataBlock(requested: request, timeout: 60)
                        guard !block.isEmpty else { throw PTPError.malformed("empty data block") }
                        try assembler.write(block)
                        remaining -= block.count
                        if block.count < request {
                            log("short block: \(block.count) of \(request) bytes, \(remaining) left in this read; asking for the next command")
                            break
                        }
                        if Date().timeIntervalSince(lastProgress) > 0.25 {
                            lastProgress = Date()
                            emit(.capture(.downloading(name: name, received: assembler.data.count)))
                        }
                    }
                case .begin?, .seekFromStart?, .seekFromCurrent?, .seekFromEnd?:
                    try assembler.apply(op)
                case nil:
                    throw PTPError.malformed("unknown file command \(op)")
                }
            }
            guard !assembler.data.isEmpty else { throw PTPError.malformed("the camera sent an empty file") }
            let check = FileCheck.describe(assembler.data)
            let url = try writer.write(assembler.data, folder: config.folder, preferredName: name)
            let seconds = Date().timeIntervalSince(started)
            log("Saved \(url.lastPathComponent): \(assembler.data.count) bytes in \(String(format: "%.2f", seconds)) s, \(commands) file commands, \(check)")
            try await camera.finalizeCandidate()
            failedHandles[handle] = nil
            pendingCaptureDeadline = nil
            photosThisSession += 1
            emit(.photoSaved(SavedPhoto(url: url, bytes: assembler.data.count, seconds: seconds, check: check)))
            emit(.capture(.idle))
        } catch {
            let count = (failedHandles[handle] ?? 0) + 1
            failedHandles[handle] = count
            log("Download of candidate 0x\(String(handle, radix: 16)) failed (attempt \(count)): \(error)")
            emit(.capture(.idle))
            if count >= 3 {
                ignoredHandles.insert(handle)
                emit(.stuckPhoto(true))
                emit(.problem("A photo couldn't be downloaded after 3 tries: \(error). It is still on the memory card. Choose Camera > Discard Stuck Photo to let the camera carry on."))
            } else {
                await sleep(0.5)
            }
        }
    }

    // MARK: Standard GetObject download (645Z)

    private func readKnownHandles() async {
        do {
            let handles = try await camera.objectHandles()
            knownHandles = Set(handles)
            log("Standard download: \(handles.count) files already on the card will be left alone")
        } catch {
            log("GetObjectHandles failed at connect: \(error). New photos will be found from the handle the camera reports")
        }
    }

    /// One poll on the standard path. Looks for new files every 0.5 s while
    /// the camera reports a waiting photo or a shot from the app is on its
    /// way, and every 2 s otherwise (in case a body never sets the flag).
    /// Returns true when a photo was saved.
    private func standardStep(_ c: PentaxConditions) async -> Bool {
        if c.hasCandidate {
            if flagSince == nil || flagHandle != c.candidateHandle {
                flagSince = Date()
                flagHandle = c.candidateHandle
                flagHandled = false
                warnedNoNewFile = false
            }
        } else {
            flagSince = nil
            flagHandled = false
            warnedNoNewFile = false
        }
        let busy = (c.hasCandidate && !flagHandled) || pendingCaptureDeadline != nil
        guard Date().timeIntervalSince(lastHandleCheck) >= (busy ? 0.5 : 2) else { return false }
        lastHandleCheck = Date()
        let saved = await downloadNewObjects(statusHandle: c.hasCandidate ? c.candidateHandle : nil)
        if saved > 0 {
            if c.hasCandidate { flagHandled = true }
            return true
        }
        if let since = flagSince, !flagHandled, !warnedNoNewFile, Date().timeIntervalSince(since) > 20 {
            warnedNoNewFile = true
            log("The camera has reported a waiting photo (handle 0x\(String(c.candidateHandle, radix: 16))) for 20 s, but no new file has appeared in GetObjectHandles")
            emit(.problem("The camera says a photo is waiting, but no new file appeared on its memory card. Check that the camera is saving to a card, then choose Camera > Reconnect."))
        }
        return false
    }

    /// Finds the files that are new since the last look and downloads them in
    /// handle order (with RAW+JPEG both arrive). Returns how many were saved.
    private func downloadNewObjects(statusHandle: UInt32?) async -> Int {
        var targets: [UInt32] = []
        do {
            let all = try await camera.objectHandles()
            if let known = knownHandles {
                targets = all.filter { !known.contains($0) && !skippedObjects.contains($0) }.sorted()
            } else {
                // No list from before the shot (the switch happened mid-session,
                // or the first list failed): take the handle the camera reports,
                // else the newest file, and treat everything else as old.
                if let h = statusHandle, all.contains(h) {
                    targets = [h]
                } else if statusHandle != nil, let newest = all.max() {
                    targets = [newest]
                }
                knownHandles = Set(all).subtracting(targets)
                log("Standard download: no earlier file list, so \(all.count - targets.count) files on the card are treated as old" + (targets.isEmpty ? "" : "; downloading 0x\(String(targets[0], radix: 16))"))
            }
        } catch {
            log("GetObjectHandles failed: \(error)")
            if let h = statusHandle, knownHandles?.contains(h) != true, !skippedObjects.contains(h) { targets = [h] }
        }
        var saved = 0
        for handle in targets {
            if stopping || Task.isCancelled { break }
            if await downloadObject(handle) { saved += 1 }
        }
        return saved
    }

    private func markKnown(_ handle: UInt32) {
        if knownHandles == nil { knownHandles = [] }
        knownHandles?.insert(handle)
    }

    /// GetObjectInfo, then the file, then 0x9003 to tell the camera it arrived.
    private func downloadObject(_ handle: UInt32) async -> Bool {
        let started = Date()
        let hex = "0x" + String(handle, radix: 16)
        do {
            let info = try await camera.objectInfo(handle)
            if info.isAssociation {
                markKnown(handle)
                return false
            }
            let name = FileNaming.safeCameraName(info.fileName) ?? FileNaming.generatedName(extension: info.formatExtension)
            log("New file \(hex): \(name) format=0x\(String(info.format, radix: 16)) size=\(info.compressedSize) storage=0x\(String(info.storageID, radix: 16))")
            emit(.capture(.downloading(name: name, received: 0)))
            let data = try await fetchObject(handle, info: info, name: name)
            guard !data.isEmpty else { throw PTPError.malformed("the camera sent an empty file") }
            if let size = info.knownSize, data.count != size {
                throw PTPError.malformed("got \(data.count) of \(size) bytes")
            }
            let check = FileCheck.describe(data)
            let url = try writer.write(data, folder: config.folder, preferredName: name)
            let seconds = Date().timeIntervalSince(started)
            log("Saved \(url.lastPathComponent): \(data.count) bytes in \(String(format: "%.2f", seconds)) s by GetObject, \(check)")
            markKnown(handle)
            objectFailures[handle] = nil
            do {
                let ack = try await camera.receivedCreatedObject(handle)
                log("ReceivedCreatedObject \(hex): \(PTPCode.responseName(ack.code))")
            } catch {
                log("ReceivedCreatedObject \(hex) failed: \(error)")
            }
            pendingCaptureDeadline = nil
            photosThisSession += 1
            emit(.photoSaved(SavedPhoto(url: url, bytes: data.count, seconds: seconds, check: check)))
            emit(.capture(.idle))
            return true
        } catch {
            emit(.capture(.idle))
            if let e = error as? PTPError, case .cancelled = e { return false }
            let count = (objectFailures[handle] ?? 0) + 1
            objectFailures[handle] = count
            log("Download of file \(hex) failed (attempt \(count)): \(error)")
            if count >= 3 {
                skippedObjects.insert(handle)
                emit(.problem("A photo couldn't be downloaded after 3 tries: \(error). It is still on the memory card."))
            } else {
                await sleep(0.5)
            }
            return false
        }
    }

    /// Reads the file in blocks with GetPartialObject, so progress shows and no
    /// single transfer is huge; falls back to one GetObject if the camera
    /// doesn't have GetPartialObject or doesn't report the size.
    private func fetchObject(_ handle: UInt32, info: ObjectInfo, name: String) async throws -> [UInt8] {
        if partialObjectWorks, let size = info.knownSize {
            var data: [UInt8] = []
            data.reserveCapacity(size)
            var lastProgress = Date()
            var supported = true
            while data.count < size {
                if stopping || Task.isCancelled { throw PTPError.cancelled }
                let request = min(size - data.count, max(64 * 1024, config.blockSize))
                let r = try await camera.partialObject(handle, offset: data.count, count: request, timeout: 60)
                if r.code == PTPCode.operationNotSupported && data.isEmpty {
                    log("GetPartialObject isn't supported; using GetObject for whole files from now on")
                    partialObjectWorks = false
                    supported = false
                    break
                }
                guard r.isOK else { throw PTPError.response(r.code, PTPCode.operationName(PTPCode.getPartialObject)) }
                // Response parameter 1 is the number of bytes sent.
                let valid = min(r.data.count, request, r.params.first.map(Int.init) ?? r.data.count)
                guard valid > 0 else { throw PTPError.malformed("empty data block") }
                data.append(contentsOf: r.data.prefix(valid))
                if Date().timeIntervalSince(lastProgress) > 0.25 {
                    lastProgress = Date()
                    emit(.capture(.downloading(name: name, received: data.count)))
                }
            }
            if supported { return data }
        }
        // About a second per megabyte on top of a minute, so a large file
        // isn't cut off.
        let timeout = 60 + Double(info.knownSize ?? 200_000_000) / 1_000_000
        return try await camera.object(handle, timeout: timeout)
    }

    private func discardStuckPhoto() async {
        guard requireVendorMode("Discarding a photo") else { return }
        do {
            try await camera.finalizeCandidate()
            log("Stuck candidate released")
        } catch {
            emit(.problem("The camera didn't accept the discard: \(error)"))
        }
        ignoredHandles.removeAll()
        failedHandles.removeAll()
        emit(.stuckPhoto(false))
    }

    // MARK: Exposure controls

    /// Whether something shown in the setting lists changed on the camera.
    static func exposureChanged(_ a: PentaxConditions, _ b: PentaxConditions) -> Bool {
        a.exposureMode != b.exposureMode || a.changeable != b.changeable || a.iso != b.iso
            || a.apertureNumerator != b.apertureNumerator || a.apertureDenominator != b.apertureDenominator
            || a.exposureCompNumerator != b.exposureCompNumerator || a.exposureCompDenominator != b.exposureCompDenominator
    }

    private func refreshControls() async {
        guard vendorMode else { return }
        lastControlsRefresh = Date()
        exposureChangedSinceRefresh = false
        let changeable = lastConditions?.changeable ?? 0
        var result: [ExposureControl] = []
        let wanted: [(ExposureControl.Kind, [UInt16], String)] = [
            (.aperture, [PentaxProp.fNumber], "Aperture"),
            (.shutter, [PentaxProp.shutterSpeed], "Shutter"),
            (.iso, [PentaxProp.extendedISO, PentaxProp.standardISO], "ISO"),
            (.exposureComp, [PentaxProp.exposureBias], "Exposure comp."),
        ]
        for (kind, codes, title) in wanted {
            let bit = TetherEngine.changeBit(kind)
            for code in codes where !unsupportedProps.contains(code) {
                do {
                    let desc = try await camera.propDesc(code)
                    let allowed = desc.allowedValues
                    let labels = allowed.map { ExposureControl.label(kind, $0, allowed: allowed) }
                    result.append(ExposureControl(kind: kind, code: code, title: title, dataType: desc.dataType,
                                                  current: desc.current, allowed: allowed, labels: labels,
                                                  changeable: changeable & bit != 0))
                    break
                } catch PTPError.response(let code2, _) {
                    log(String(format: "property 0x%04X not available (", code) + PTPCode.responseName(code2) + "); won't ask again this session")
                    unsupportedProps.insert(code)
                } catch {
                    log(String(format: "reading property 0x%04X failed: ", code) + "\(error)")
                    break
                }
            }
        }
        if result != controls {
            controls = result
            emit(.controls(result))
        }
    }

    private func setProperty(code: UInt16, value: Int64) async {
        guard requireVendorMode("Changing settings") else { return }
        guard let control = controls.first(where: { $0.code == code }) else {
            emit(.problem("That setting isn't available."))
            return
        }
        do {
            let c = try await camera.conditions()
            lastConditions = c
            let bit = TetherEngine.changeBit(control.kind)
            if c.changeable & bit == 0 {
                emit(.problem("The camera doesn't allow changing \(control.title.lowercased()) in its current mode."))
                await refreshControls()
                return
            }
            let bytes = control.dataType.encode(value)
            let result = try await camera.setProp(code, bytes: bytes)
            if !result.isOK {
                emit(.problem("The camera refused the \(control.title.lowercased()) change (\(PTPCode.responseName(result.code)))."))
            }
            // The camera applies changes a moment later; the status block shows
            // it first, so wait briefly before reading back.
            await sleep(0.35)
            if let c2 = try? await camera.conditions() { lastConditions = c2; emit(.conditions(c2)) }
            controls.removeAll { $0.code == code } // force a fresh emit
            await refreshControls()
            if let now = controls.first(where: { $0.code == code }), now.current != value {
                log("after setting \(control.title) to \(value), the camera reports \(now.current)")
            }
        } catch {
            emit(.problem("Changing \(control.title.lowercased()) failed: \(error)"))
        }
    }

    // MARK: Focus (experimental)

    private func focus(steps: Int) async {
        guard requireVendorMode("Focus control"), let model, steps != 0 else { return }
        do {
            let c = try await camera.conditions()
            lastConditions = c
            if c.afMode == 0 {
                emit(.problem("Focus control needs the camera and lens set to AF."))
                return
            }
            var far = steps > 0
            if config.reverseFocus { far.toggle() }
            let magnitude = min(abs(steps), 7)
            let result: PTPResult
            switch model.focusFamily {
            case .old:
                // 0x9016: amount 5 per step; direction 0 = near, 1 = far.
                result = try await camera.focusOld(amount: UInt32(5 * magnitude), direction: far ? 1 : 0)
            case .new:
                // 0x9017: displacement openAvNum × 5/6 per step; positive = far.
                guard c.openAvNum > 0 else {
                    emit(.problem("The camera didn't report the lens aperture needed for a focus step."))
                    return
                }
                let unit = Int(c.openAvNum) * 5 / 6
                let displacement = Int32(clamping: unit * magnitude * (far ? 1 : -1))
                result = try await camera.focusNew(displacement: displacement)
            }
            if !result.isOK {
                emit(.problem("The camera answered the focus step with \(PTPCode.responseName(result.code))."))
            }
        } catch {
            emit(.problem("Focus step failed: \(error)"))
        }
    }

    // MARK: Live view (experimental)

    private func setLiveView(_ on: Bool) async {
        guard requireVendorMode("Live view") else { return }
        guard on != liveView else { return }
        do {
            let result = try await camera.setProp(PentaxProp.usbLiveViewMode, bytes: [on ? 1 : 0])
            if !result.isOK && on {
                emit(.problem("The camera refused live view (\(PTPCode.responseName(result.code)))."))
                return
            }
            liveView = on
            liveViewErrors = 0
            emit(.liveViewActive(on))
        } catch {
            emit(.problem("Live view failed: \(error)"))
        }
    }

    private var liveViewCounter = 0

    private func liveViewStep() async throws {
        liveViewCounter += 1
        let result = try await camera.liveViewFrame()
        if result.isOK, let start = FileCheck.jpegStart(result.data) {
            liveViewErrors = 0
            emit(.liveViewFrame(Data(result.data[start...])))
        } else {
            liveViewErrors += 1
            // The K-1 answers 0xA008 for about 0.5 s after live view starts and
            // for up to 1.5 s after each shot (24 in a row in the 12 December
            // test), so don't count misses while a shot is still on its way.
            if pendingCaptureDeadline != nil { liveViewErrors = min(liveViewErrors, 10) }
            if liveViewErrors == 100 {
                emit(.problem("The camera isn't sending live view frames (last answer \(PTPCode.responseName(result.code)))."))
                await setLiveView(false)
                return
            }
        }
        // Keep picking up photos while live view runs.
        if liveViewCounter % 5 == 0 {
            let c = try await camera.conditions()
            if c != lastConditions { emit(.conditions(c)) }
            lastConditions = c
            if transferPath == .standard {
                _ = await standardStep(c)
            } else if c.hasCandidate && !ignoredHandles.contains(c.candidateHandle) {
                await download(handle: c.candidateHandle)
            }
        }
        await sleep(0.06)
    }

    // MARK: Diagnostics

    /// Read-only camera check. Changes nothing on the camera.
    private func runDiagnostics(environment: String) async {
        var lines: [String] = ["PentaxTether camera check", environment, ""]
        func add(_ s: String) { lines.append(s) }
        add("USB product ID: " + (usbProductID.map { String(format: "0x%04X", $0) } ?? "unknown"))
        do {
            let raw = try await camera.deviceInfoBytes()
            let info = try DeviceInfo(raw)
            add("\n== DeviceInfo ==\n" + info.report)
            add("Has standard InitiateCapture (0x100E): \(info.operations.contains(PTPCode.initiateCapture) ? "yes" : "no")")
            add("Has Pentax InitiateCapture (0x9011): \(info.operations.contains(PentaxOp.initiateCapture) ? "yes" : "no (may still work in vendor mode)")")
        } catch {
            add("GetDeviceInfo failed: \(error)")
        }
        add("\n== Model ==")
        if let model {
            add("Matched \(model.name): model number \(model.modelNumber), extension \(model.extensionVersion), focus command \(model.focusFamily == .old ? "0x9016" : "0x9017")")
        } else {
            add("No match in PentaxTether's model table")
        }
        add("Vendor mode active: \(vendorMode ? "yes" : "no")" + (vendorFlags.map { String(format: ", flags 0x%08X", $0) } ?? ""))
        add("Photos downloaded this session: \(photosThisSession)")
        add("Download path: \(vendorMode ? transferPath.rawValue : "none (control mode off)")")
        if let info = deviceInfo {
            let ops = [PTPCode.getObjectHandles, PTPCode.getObjectInfo, PTPCode.getObject, PTPCode.getPartialObject,
                       PentaxOp.getTransferCandidateFileInfo, PentaxOp.receivedCreatedObject]
            add("Download commands listed in DeviceInfo: " + ops.map { String(format: "0x%04X ", $0) + (info.operations.contains($0) ? "yes" : "no") }.joined(separator: ", "))
        }
        if let ids = try? await camera.storageIDsBytes() {
            add("\n== Storage IDs ==\n" + Hex.string(ids, limit: 64))
        }
        if vendorMode {
            do {
                let raw = try await camera.ok(PTPOperation(PentaxOp.getAllConditions)).data
                add("\n== GetAllConditions (\(raw.count) bytes) ==")
                if let c = try? PentaxConditions(raw) { add(c.summary) }
                add(Hex.dump(raw))
            } catch {
                add("GetAllConditions failed: \(error)")
            }
        }
        add("\n== Device properties ==")
        let props: [UInt16] = [0x5001, 0x5005, 0x5007, 0x500A, 0x500F, 0x5010, 0xD00F, 0xD013, 0xD01B, 0xD01E, 0xD035]
        for code in props {
            let name = String(format: "0x%04X ", code) + PTPCode.propertyName(code)
            do {
                let raw = try await camera.propDescBytes(code)
                if let d = try? DevicePropDesc(raw) {
                    let values = d.allowedValues
                    add("\(name): type=0x\(String(d.dataType.rawValue, radix: 16)) writable=\(d.writable) current=\(d.current) values(\(values.count))=\(values.prefix(80).map(String.init).joined(separator: ","))")
                } else {
                    add("\(name): unparsed")
                }
                add("    raw: " + Hex.string(raw, limit: 512))
            } catch {
                add("\(name): \(error)")
            }
        }
        add("\nEnd of camera check.")
        emit(.diagnosticsReport(lines.joined(separator: "\n")))
    }

    static func changeBit(_ kind: ExposureControl.Kind) -> UInt32 {
        switch kind {
        case .aperture: return PentaxConditions.canChangeAperture
        case .shutter: return PentaxConditions.canChangeShutter
        case .iso: return PentaxConditions.canChangeISO
        case .exposureComp: return PentaxConditions.canChangeEV
        }
    }

    private func sleep(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }
}
