import Foundation

/// GetTransferCandidateFileInfo (0x900B) reply: format, quality and size codes,
/// then a UTF-16LE file name whose length (in characters) is in byte 3.
public struct PentaxCandidateInfo: Sendable {
    public var format: UInt8
    public var quality: UInt8
    public var sizeCode: UInt8
    public var fileName: String?
    public var raw: [UInt8]

    public init(_ bytes: [UInt8]) throws {
        guard bytes.count >= 4 else { throw PTPError.malformed("candidate info is \(bytes.count) bytes") }
        raw = bytes
        format = bytes[0]
        quality = bytes[1]
        sizeCode = bytes[2]
        let count = Int(bytes[3])
        var units: [UInt16] = []
        var i = 4
        while units.count < count, i + 1 < bytes.count {
            let unit = UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8
            if unit == 0 { break }
            units.append(unit)
            i += 2
        }
        fileName = FileNaming.safeCameraName(String(decoding: units, as: UTF16.self))
    }

    /// File extension implied by the format code (1 JPEG, 2 PEF, 3 DNG, 4 TIFF).
    public var formatExtension: String {
        switch format {
        case 1: return "JPG"
        case 2: return "PEF"
        case 3: return "DNG"
        case 4: return "TIF"
        default: return "bin"
        }
    }
}

/// One GetCamFileOperationCommand (0x900C) record: an operation byte and a
/// signed little-endian 32-bit value.
public struct PentaxFileOperation: Sendable, Equatable, CustomStringConvertible {
    public enum Kind: UInt8, Sendable {
        case begin = 1, end = 2, read = 3, seekFromStart = 4, seekFromCurrent = 5, seekFromEnd = 6
    }

    public var rawOperation: UInt8
    public var value: Int32

    public init(_ bytes: [UInt8]) throws {
        guard bytes.count >= 5 else { throw PTPError.malformed("file command is \(bytes.count) bytes") }
        rawOperation = bytes[0]
        value = Int32(bitPattern: ByteReader.u32(bytes, at: 1)!)
    }

    public init(_ kind: Kind, _ value: Int32 = 0) {
        rawOperation = kind.rawValue
        self.value = value
    }

    public var kind: Kind? { Kind(rawValue: rawOperation) }

    public var description: String {
        "\(kind.map { "\($0)" } ?? "op\(rawOperation)")(\(value))"
    }
}

/// Builds the file in memory from the camera's file commands. The camera can
/// seek before writing, so this is a growable buffer with a write position.
public struct TransferAssembler: Sendable {
    public static let maxFileSize = 2 * 1024 * 1024 * 1024 - 1

    public private(set) var data: [UInt8] = []
    public private(set) var position = 0
    public private(set) var began = false
    public private(set) var ended = false

    public init() {}

    /// Applies a begin, end or seek command. Read commands are handled by the
    /// caller, which fetches the blocks and passes them to `write`.
    public mutating func apply(_ op: PentaxFileOperation) throws {
        guard let kind = op.kind else { throw PTPError.malformed("unknown file command \(op)") }
        switch kind {
        case .begin:
            guard !began else { throw PTPError.malformed("second begin command") }
            began = true
        case .end:
            guard began else { throw PTPError.malformed("end before begin") }
            ended = true
        case .read:
            guard began else { throw PTPError.malformed("read before begin") }
        case .seekFromStart, .seekFromCurrent, .seekFromEnd:
            guard began else { throw PTPError.malformed("seek before begin") }
            let base = kind == .seekFromStart ? 0 : (kind == .seekFromCurrent ? position : data.count)
            let target = base + Int(op.value)
            guard target >= 0, target <= Self.maxFileSize else { throw PTPError.malformed("seek to \(target)") }
            position = target
        }
    }

    public mutating func write(_ block: ArraySlice<UInt8>) throws {
        guard began, !ended else { throw PTPError.malformed("data outside begin/end") }
        let end = position + block.count
        guard end <= Self.maxFileSize else { throw PTPError.malformed("file larger than 2 GB") }
        if position > data.count { data.append(contentsOf: repeatElement(0, count: position - data.count)) }
        let overlap = min(end, data.count) - position
        if overlap > 0 {
            data.replaceSubrange(position..<(position + overlap), with: block.prefix(overlap))
            data.append(contentsOf: block.dropFirst(overlap))
        } else {
            data.append(contentsOf: block)
        }
        position = end
    }
}

/// Simple checks on a finished file so the log can say whether it looks whole.
public enum FileCheck {
    public static func describe(_ data: [UInt8]) -> String {
        if data.count >= 4, data[0] == 0xFF, data[1] == 0xD8 {
            let tail = data.suffix(64)
            let ended = zip(tail, tail.dropFirst()).contains { $0 == 0xFF && $1 == 0xD9 }
            return ended ? "JPEG, end marker present" : "JPEG, END MARKER MISSING (file may be cut short)"
        }
        if data.count >= 4, (data[0] == 0x49 && data[1] == 0x49) || (data[0] == 0x4D && data[1] == 0x4D) {
            return "TIFF-based RAW (PEF/DNG)"
        }
        return "unrecognised start " + Hex.string(Array(data.prefix(8)))
    }

    /// Finds the first JPEG start marker, for live view frames that may carry a
    /// small header before the JPEG.
    public static func jpegStart(_ data: [UInt8]) -> Int? {
        guard data.count > 3 else { return nil }
        for i in 0..<(data.count - 2) where data[i] == 0xFF && data[i + 1] == 0xD8 && data[i + 2] == 0xFF {
            return i
        }
        return nil
    }
}
