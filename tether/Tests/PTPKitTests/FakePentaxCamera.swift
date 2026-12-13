import Foundation
@testable import PTPKit

/// A simulated Pentax body that answers the vendor commands the way the
/// published protocol notes describe. It lets the whole tethering loop run in
/// tests without hardware.
final class FakePentaxCamera: PTPTransport, @unchecked Sendable {
    let lock = NSLock()
    var model = "PENTAX K-1"
    var file: [UInt8]
    var fileName = "IMGP0001.JPG"
    var readChunk = 300_000
    var hasCandidate = false
    var handle: UInt32 = 0x1001
    var vendorMode = false
    var log: [PTPOperation] = []
    var dataOutLog: [(UInt16, [UInt8])] = []
    var fileCommands: [PentaxFileOperation] = []
    var offset = 0
    var aperture: Int64 = 800
    var changeable: UInt32 = 0x0F

    init(fileSize: Int = 1_000_000) {
        var bytes = [UInt8](repeating: 0, count: fileSize)
        for i in 0..<fileSize { bytes[i] = UInt8(truncatingIfNeeded: i &* 31 &+ 7) }
        bytes[0] = 0xFF; bytes[1] = 0xD8; bytes[2] = 0xFF
        bytes[fileSize - 2] = 0xFF; bytes[fileSize - 1] = 0xD9
        file = bytes
    }

    var operations: [UInt16] { lock.sync { log.map(\.code) } }

    func transact(_ op: PTPOperation, dataOut: [UInt8]?, timeout: TimeInterval) async throws -> PTPResult {
        lock.sync { () -> PTPResult in
            log.append(op)
            if let dataOut { dataOutLog.append((op.code, dataOut)) }
            return answer(op, dataOut: dataOut)
        }
    }

    private func ok(_ data: [UInt8] = [], params: [UInt32] = []) -> PTPResult {
        PTPResult(code: PTPCode.ok, params: params, data: data)
    }

    private func answer(_ op: PTPOperation, dataOut: [UInt8]?) -> PTPResult {
        switch op.code {
        case PTPCode.getDeviceInfo:
            return ok(FakePentaxCamera.deviceInfo(model: model))
        case PentaxOp.setVendorMode:
            guard op.params.count == 5, op.params[0] == 13, op.params[1] == 77970 else {
                return PTPResult(code: PTPCode.generalError)
            }
            vendorMode = op.params[2] == 1
            return ok(params: [0, 0x1234])
        case PentaxOp.getAllConditions:
            guard vendorMode else { return PTPResult(code: PTPCode.generalError) }
            return ok(conditionsBlock())
        case PentaxOp.initiateCapture:
            hasCandidate = true
            fileCommands = [PentaxFileOperation(.begin)]
            var left = file.count
            while left > 0 {
                let n = min(readChunk, left)
                fileCommands.append(PentaxFileOperation(.read, Int32(n)))
                left -= n
            }
            fileCommands.append(PentaxFileOperation(.end))
            offset = 0
            return ok()
        case PentaxOp.getTransferCandidateFileInfo:
            var w = ByteWriter()
            w.u8(1); w.u8(3); w.u8(1); w.u8(UInt8(fileName.utf16.count))
            for u in fileName.utf16 { w.u16(u) }
            return ok(w.bytes)
        case PentaxOp.getCamFileOperationCommand:
            guard !fileCommands.isEmpty else { return PTPResult(code: PTPCode.generalError) }
            let c = fileCommands.removeFirst()
            var w = ByteWriter()
            w.u8(c.rawOperation); w.u32(UInt32(bitPattern: c.value))
            return ok(w.bytes)
        case PentaxOp.getTransferFileDataBlock:
            let n = min(Int(op.params[0]), file.count - offset)
            let block = Array(file[offset..<(offset + n)])
            offset += n
            // Real cameras may pad the data phase; Param1 is the valid count.
            return ok(block + [0xEE, 0xEE], params: [UInt32(n)])
        case PentaxOp.deleteTransferCandidate:
            hasCandidate = false
            return ok([0, 0, 0, 0])
        case PTPCode.getDevicePropDesc:
            return propDesc(UInt16(op.params[0]))
        case PTPCode.setDevicePropValue:
            if op.params[0] == 0x5007, let d = dataOut, d.count == 2 {
                aperture = Int64(UInt16(d[0]) | UInt16(d[1]) << 8)
            }
            return ok()
        default:
            return PTPResult(code: 0x2005) // OperationNotSupported
        }
    }

    func conditionsBlock() -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 528)
        func put(_ v: UInt32, _ o: Int) { for i in 0..<4 { b[o + i] = UInt8((v >> (8 * UInt32(i))) & 0xff) } }
        put(hasCandidate ? 1 : 0, 32)
        put(hasCandidate ? handle : 0, 36)
        put(8, 184)          // M
        put(1, 196)          // AF
        put(UInt32(aperture), 280); put(100, 284)
        put(0, 288); put(10, 292)
        put(200, 312)
        put(140, 328)
        put(changeable, 504)
        put(1, 524)          // RAW
        return b
    }

    func propDesc(_ code: UInt16) -> PTPResult {
        var w = ByteWriter()
        switch code {
        case 0x5007:
            w.u16(0x5007); w.u16(0x0004); w.u8(1); w.u16(800); w.u16(UInt16(aperture)); w.u8(2)
            let values: [UInt16] = [280, 400, 560, 800, 1100, 1600]
            w.u16(UInt16(values.count)); values.forEach { w.u16($0) }
        case 0xD00F:
            w.u16(0xD00F); w.u16(0x0008); w.u8(1)
            let v: UInt64 = 1 | (125 << 32)
            w.u64(v); w.u64(v); w.u8(2)
            let values: [UInt64] = [1 | (60 << 32), 1 | (125 << 32), 1 | (250 << 32), 2 | (1 << 32)]
            w.u16(UInt16(values.count)); values.forEach { w.u64($0) }
        case 0xD01E:
            w.u16(0xD01E); w.u16(0x0006); w.u8(1); w.u32(100); w.u32(200); w.u8(2)
            let values: [UInt32] = [100, 200, 400, 800]
            w.u16(UInt16(values.count)); values.forEach { w.u32($0) }
        case 0x5010:
            w.u16(0x5010); w.u16(0x0003); w.u8(1); w.u16(0); w.u16(0); w.u8(1)
            w.u16(UInt16(bitPattern: -3000)); w.u16(3000); w.u16(500)
        default:
            return PTPResult(code: 0x200A) // DevicePropNotSupported
        }
        return ok(w.bytes)
    }

    static func ptpString(_ s: String, into w: inout ByteWriter) {
        if s.isEmpty { w.u8(0); return }
        let units = Array(s.utf16) + [0]
        w.u8(UInt8(units.count))
        units.forEach { w.u16($0) }
    }

    static func deviceInfo(model: String) -> [UInt8] {
        var w = ByteWriter()
        w.u16(100); w.u32(6); w.u16(100)
        ptpString("microsoft.com: 1.0", into: &w)
        w.u16(0)
        let ops: [UInt16] = [0x1001, 0x1002, 0x1003, 0x1004, 0x1014, 0x1015, 0x1016, 0x9001, 0x900F]
        w.u32(UInt32(ops.count)); ops.forEach { w.u16($0) }
        w.u32(1); w.u16(0x4002)
        let props: [UInt16] = [0x5007, 0x500F, 0xD00F]
        w.u32(UInt32(props.count)); props.forEach { w.u16($0) }
        w.u32(1); w.u16(0x3801)
        w.u32(2); w.u16(0x3801); w.u16(0xB103)
        ptpString("RICOH IMAGING COMPANY, LTD.", into: &w)
        ptpString(model, into: &w)
        ptpString("1.50", into: &w)
        ptpString("1234567", into: &w)
        return w.bytes
    }
}

/// Keeps written files in memory.
final class MemoryWriter: PhotoWriting, @unchecked Sendable {
    let lock = NSLock()
    var files: [String: [UInt8]] = [:]

    func write(_ data: [UInt8], folder: URL, preferredName: String) throws -> URL {
        lock.sync { files[preferredName] = data }
        return folder.appendingPathComponent(preferredName)
    }
}

/// Collects engine events.
final class EventBox: @unchecked Sendable {
    let lock = NSLock()
    var events: [TetherEvent] = []

    func add(_ e: TetherEvent) { lock.sync { events.append(e) } }

    func first<T>(_ pick: (TetherEvent) -> T?) -> T? {
        lock.sync {
            for e in events { if let value = pick(e) { return value } }
            return nil
        }
    }
}
