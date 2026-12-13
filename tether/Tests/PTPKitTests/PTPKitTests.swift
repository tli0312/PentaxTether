import XCTest
@testable import PTPKit

final class ContainerTests: XCTestCase {
    func testCommandContainer() {
        let bytes = PTPOperation(0x9011, [0, 3, 0, 0, 0]).commandContainer(transactionID: 7)
        XCTAssertEqual(bytes.count, 32)
        XCTAssertEqual(Array(bytes[0..<4]), [32, 0, 0, 0])
        XCTAssertEqual(Array(bytes[4..<6]), [1, 0])          // command block
        XCTAssertEqual(Array(bytes[6..<8]), [0x11, 0x90])
        XCTAssertEqual(Array(bytes[8..<12]), [7, 0, 0, 0])
        XCTAssertEqual(Array(bytes[16..<20]), [3, 0, 0, 0])
    }

    func testResponseContainer() {
        var w = ByteWriter()
        w.u32(20); w.u16(3); w.u16(0x2001); w.u32(5); w.u32(0x10); w.u32(0x1234)
        let parsed = PTPResult.parseResponseContainer(w.bytes)
        XCTAssertEqual(parsed?.code, 0x2001)
        XCTAssertEqual(parsed?.params, [0x10, 0x1234])
        XCTAssertNil(PTPResult.parseResponseContainer([1, 2, 3]))
    }

    func testStripDataHeaderOnlyWhenItIsOne() {
        var w = ByteWriter()
        w.u32(16); w.u16(2); w.u16(0x900F); w.u32(1); w.u32(0xAABBCCDD)
        let stripped = PTPResult.stripDataContainerHeader(w.bytes, opcode: 0x900F)
        XCTAssertTrue(stripped.stripped)
        XCTAssertEqual(stripped.data, [0xDD, 0xCC, 0xBB, 0xAA])
        let plain: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4, 5, 6, 7, 8, 9]
        XCTAssertEqual(PTPResult.stripDataContainerHeader(plain, opcode: 0x900D).data, plain)
    }
}

final class DatasetTests: XCTestCase {
    func testDeviceInfo() throws {
        let info = try DeviceInfo(FakePentaxCamera.deviceInfo(model: "PENTAX K-1"))
        XCTAssertEqual(info.model, "PENTAX K-1")
        XCTAssertEqual(info.manufacturer, "RICOH IMAGING COMPANY, LTD.")
        XCTAssertEqual(info.deviceVersion, "1.50")
        XCTAssertTrue(info.operations.contains(0x9001))
        XCTAssertFalse(info.report.contains("1234567"), "serial number stays out of reports")
    }

    func testBigEndianStringFromK1() throws {
        // Bytes the K-1 sent in vendor mode: count 17, then "pentax.jp: 1.0; " big-endian.
        var bytes: [UInt8] = [17]
        for ch in "pentax.jp: 1.0; ".utf16 { bytes += [UInt8(ch >> 8), UInt8(ch & 0xff)] }
        bytes += [0, 0]
        var r = ByteReader(bytes)
        XCTAssertEqual(try r.ptpString(), "pentax.jp: 1.0; ")
        XCTAssertEqual(r.remaining, 0)
    }

    func testEnumerationDescriptor() throws {
        let cam = FakePentaxCamera()
        let desc = try DevicePropDesc(cam.propDesc(0xD00F).data)
        XCTAssertEqual(desc.dataType, .uint64)
        XCTAssertEqual(desc.allowedValues.count, 4)
        XCTAssertEqual(PentaxFormat.shutter(desc.current), "1/125")
        XCTAssertEqual(PentaxFormat.shutter(desc.allowedValues[3]), "2\"")
        XCTAssertEqual(PentaxFormat.aperture(5.6), "f/5.6")
        XCTAssertEqual(PentaxFormat.evRaw(-700, allowed: [-3000, 3000]), "-0.7")
    }

    func testSignedRangeDescriptor() throws {
        let cam = FakePentaxCamera()
        let desc = try DevicePropDesc(cam.propDesc(0x5010).data)
        XCTAssertEqual(desc.dataType, .int16)
        let values = desc.allowedValues
        XCTAssertEqual(values.first, -3000)
        XCTAssertEqual(values.last, 3000)
        XCTAssertEqual(values.count, 13)
        XCTAssertEqual(PTPDataType.int16.encode(-333), [0xB3, 0xFE])
    }

    func testConditions() throws {
        let cam = FakePentaxCamera()
        cam.vendorMode = true
        let c = try PentaxConditions(cam.conditionsBlock())
        XCTAssertFalse(c.hasCandidate)
        XCTAssertEqual(c.exposureMode, 8)
        XCTAssertEqual(c.iso, 200)
        XCTAssertEqual(c.writingFormat, 1)
        XCTAssertEqual(c.apertureText, "f/8")
        XCTAssertThrowsError(try PentaxConditions([UInt8](repeating: 0, count: 100)))
    }
}

final class ModelTests: XCTestCase {
    func testIdentify() {
        XCTAssertEqual(PentaxModel.identify(deviceModel: "PENTAX K-1", usbProductID: nil)?.modelNumber, 77970)
        XCTAssertEqual(PentaxModel.identify(deviceModel: "PENTAX K-1 Mark II", usbProductID: nil)?.modelNumber, 78400)
        XCTAssertEqual(PentaxModel.identify(deviceModel: "PENTAX KP", usbProductID: nil)?.focusFamily, .new)
        XCTAssertNil(PentaxModel.identify(deviceModel: "PENTAX K-3 II", usbProductID: nil))
        XCTAssertEqual(PentaxModel.identify(deviceModel: "", usbProductID: 0x017F)?.name, "KP")
        XCTAssertEqual(PentaxModel.identify(deviceModel: "K-1", usbProductID: 0x0179)?.name, "K-1")
    }
}

final class TransferTests: XCTestCase {
    func testCandidateInfo() throws {
        var w = ByteWriter()
        w.u8(2); w.u8(0); w.u8(0); w.u8(12)
        for u in "IMGP0042.PEF".utf16 { w.u16(u) }
        let info = try PentaxCandidateInfo(w.bytes)
        XCTAssertEqual(info.fileName, "IMGP0042.PEF")
        XCTAssertEqual(info.formatExtension, "PEF")
    }

    func testUnsafeNamesAreRejected() {
        XCTAssertNil(FileNaming.safeCameraName("../evil.JPG"))
        XCTAssertNil(FileNaming.safeCameraName(".hidden.JPG"))
        XCTAssertEqual(FileNaming.safeCameraName("IMGP0001.JPG"), "IMGP0001.JPG")
    }

    func testUniqueURL() {
        let folder = URL(fileURLWithPath: "/tmp/x")
        let taken: Set<String> = ["IMGP0001.JPG", "IMGP0001-1.JPG"]
        let url = FileNaming.uniqueURL(in: folder, fileName: "IMGP0001.JPG") { taken.contains($0.lastPathComponent) }
        XCTAssertEqual(url.lastPathComponent, "IMGP0001-2.JPG")
    }

    func testAssemblerWithSeek() throws {
        var a = TransferAssembler()
        try a.apply(PentaxFileOperation(.begin))
        try a.write([1, 2, 3, 4][...])
        try a.apply(PentaxFileOperation(.seekFromStart, 1))
        try a.write([9, 9][...])
        try a.apply(PentaxFileOperation(.seekFromEnd, 0))
        try a.write([5][...])
        try a.apply(PentaxFileOperation(.end))
        XCTAssertEqual(a.data, [1, 9, 9, 4, 5])
        XCTAssertThrowsError(try a.write([0][...]))
    }
}

final class EngineTests: XCTestCase {
    private func makeEngine(_ cam: FakePentaxCamera, writer: MemoryWriter, events: EventBox) -> TetherEngine {
        TetherEngine(transport: cam, usbProductID: 0x0179,
                     config: EngineConfig(folder: URL(fileURLWithPath: "/tmp/pentaxtether-test"), blockSize: 256 * 1024, pollInterval: 0.01),
                     writer: writer, log: { _ in }, emit: { events.add($0) })
    }

    private func waitFor(_ timeout: TimeInterval = 5, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !condition() && Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    func testConnectCaptureDownloadAndQuit() async throws {
        let cam = FakePentaxCamera(fileSize: 1_234_567)
        let writer = MemoryWriter()
        let events = EventBox()
        let engine = makeEngine(cam, writer: writer, events: events)
        let task = Task { await engine.run() }

        await waitFor { events.first { if case .connected(let s) = $0 { return s } else { return nil } } != nil }
        let summary = events.first { if case .connected(let s) = $0 { return s } else { return nil } }
        XCTAssertEqual(summary?.model?.name, "K-1")
        XCTAssertEqual(summary?.vendorMode, true)

        await engine.enqueue(.capture(autofocus: true))
        await waitFor { events.first { if case .photoSaved(let p) = $0 { return p } else { return nil } } != nil }
        let saved = events.first { if case .photoSaved(let p) = $0 { return p } else { return nil } }
        XCTAssertEqual(saved?.url.lastPathComponent, "IMGP0001.JPG")
        XCTAssertEqual(writer.lock.sync { writer.files["IMGP0001.JPG"] }, cam.file)
        XCTAssertEqual(saved?.check, "JPEG, end marker present")

        await engine.stop()
        await task.value
        let ops = cam.operations
        XCTAssertTrue(ops.contains(PentaxOp.deleteTransferCandidate), "file is finalized after saving")
        let capture = cam.lock.sync { cam.log.first { $0.code == PentaxOp.initiateCapture } }
        XCTAssertEqual(capture?.params, [0, 3, 0, 0, 0])
        let last = cam.lock.sync { cam.log.last { $0.code == PentaxOp.setVendorMode } }
        XCTAssertEqual(last?.params[2], 0, "vendor mode is switched off on the way out")
    }

    func testControlsAndSetting() async throws {
        let cam = FakePentaxCamera()
        let events = EventBox()
        let engine = makeEngine(cam, writer: MemoryWriter(), events: events)
        let task = Task { await engine.run() }
        await waitFor { events.first { if case .controls(let c) = $0, c.count == 4 { return c } else { return nil } } != nil }
        let controls = events.first { if case .controls(let c) = $0, c.count == 4 { return c } else { return nil } } ?? []
        XCTAssertEqual(controls.map(\.kind), [.aperture, .shutter, .iso, .exposureComp])
        XCTAssertEqual(controls.first?.currentLabel, "f/8")

        await engine.enqueue(.setProperty(code: 0x5007, value: 560))
        await waitFor { cam.lock.sync { cam.aperture } == 560 }
        XCTAssertEqual(cam.lock.sync { cam.dataOutLog.last?.1 }, [0x30, 0x02])
        await engine.stop()
        await task.value
    }

    func testUnknownModelFallsBackToBasicMode() async throws {
        let cam = FakePentaxCamera()
        cam.model = "PENTAX K-5"
        let events = EventBox()
        let engine = TetherEngine(transport: cam, usbProductID: 0x0164,
                                  config: EngineConfig(folder: URL(fileURLWithPath: "/tmp/x"), pollInterval: 0.01),
                                  writer: MemoryWriter(), log: { _ in }, emit: { events.add($0) })
        let task = Task { await engine.run() }
        await waitFor { events.first { if case .connected(let s) = $0 { return s } else { return nil } } != nil }
        XCTAssertEqual(events.first { if case .connected(let s) = $0 { return s.vendorMode } else { return nil } }, false)
        XCTAssertFalse(cam.operations.contains(PentaxOp.setVendorMode))
        await engine.stop()
        await task.value
    }
}
