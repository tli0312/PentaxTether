import Foundation

/// The standard PTP DeviceInfo dataset (GetDeviceInfo, 0x1001).
public struct DeviceInfo: Sendable {
    public var standardVersion: UInt16
    public var vendorExtensionID: UInt32
    public var vendorExtensionVersion: UInt16
    public var vendorExtensionDesc: String
    public var functionalMode: UInt16
    public var operations: [UInt16]
    public var events: [UInt16]
    public var properties: [UInt16]
    public var captureFormats: [UInt16]
    public var imageFormats: [UInt16]
    public var manufacturer: String
    public var model: String
    public var deviceVersion: String
    /// Kept out of logs and reports on purpose; it identifies one camera.
    public var serialNumber: String

    public init(_ bytes: [UInt8]) throws {
        var r = ByteReader(bytes)
        standardVersion = try r.u16()
        vendorExtensionID = try r.u32()
        vendorExtensionVersion = try r.u16()
        vendorExtensionDesc = try r.ptpString()
        functionalMode = try r.u16()
        operations = try r.u16Array()
        events = try r.u16Array()
        properties = try r.u16Array()
        captureFormats = try r.u16Array()
        imageFormats = try r.u16Array()
        manufacturer = try r.ptpString()
        model = try r.ptpString()
        deviceVersion = (try? r.ptpString()) ?? ""
        serialNumber = (try? r.ptpString()) ?? ""
    }

    /// A readable summary for the diagnostics report (no serial number).
    public var report: String {
        func list(_ codes: [UInt16], _ name: (UInt16) -> String) -> String {
            codes.map { String(format: "0x%04X", $0) + " " + name($0) }.joined(separator: "\n    ")
        }
        return """
        Manufacturer: \(manufacturer)
        Model: \(model)
        Firmware: \(deviceVersion)
        PTP version: \(standardVersion), vendor extension 0x\(String(vendorExtensionID, radix: 16)) v\(vendorExtensionVersion) "\(vendorExtensionDesc)"
        Functional mode: \(functionalMode)
        Operations (\(operations.count)):
            \(list(operations, PTPCode.operationName))
        Events (\(events.count)): \(events.map { String(format: "0x%04X", $0) }.joined(separator: " "))
        Properties (\(properties.count)):
            \(list(properties, PTPCode.propertyName))
        Capture formats: \(captureFormats.map { String(format: "0x%04X", $0) }.joined(separator: " "))
        Image formats: \(imageFormats.map { String(format: "0x%04X", $0) }.joined(separator: " "))
        """
    }
}

/// The standard PTP ObjectInfo dataset (GetObjectInfo, 0x1008). Used for
/// bodies that hand over photos with standard GetObject, such as the 645Z.
public struct ObjectInfo: Sendable {
    public static let associationFormat: UInt16 = 0x3001

    public var storageID: UInt32
    public var format: UInt16
    public var compressedSize: UInt32
    public var parent: UInt32
    public var fileName: String
    public var captureDate: String

    public init(_ bytes: [UInt8]) throws {
        var r = ByteReader(bytes)
        storageID = try r.u32()
        format = try r.u16()
        _ = try r.u16()              // protection status
        compressedSize = try r.u32()
        _ = try r.u16()              // thumb format
        _ = try r.u32()              // thumb size
        _ = try r.u32(); _ = try r.u32() // thumb width, height
        _ = try r.u32(); _ = try r.u32() // image width, height
        _ = try r.u32()              // bit depth
        parent = try r.u32()
        _ = try r.u16()              // association type
        _ = try r.u32()              // association description
        _ = try r.u32()              // sequence number
        fileName = try r.ptpString()
        captureDate = (try? r.ptpString()) ?? ""
    }

    /// A folder rather than a file.
    public var isAssociation: Bool { format == ObjectInfo.associationFormat }

    /// The size is unknown when the camera reports 0xFFFFFFFF (over 4 GB) or 0.
    public var knownSize: Int? {
        compressedSize == 0 || compressedSize == UInt32.max ? nil : Int(compressedSize)
    }

    /// File extension for a generated name when the camera gives none.
    public var formatExtension: String {
        switch format {
        case 0x3801: return "JPG"
        case 0x380D: return "TIF"
        default: return "bin"
        }
    }
}

/// PTP data type codes for device property values.
public enum PTPDataType: UInt16, Sendable {
    case int8 = 0x0001, uint8 = 0x0002, int16 = 0x0003, uint16 = 0x0004
    case int32 = 0x0005, uint32 = 0x0006, int64 = 0x0007, uint64 = 0x0008
    case string = 0xFFFF

    public var byteCount: Int? {
        switch self {
        case .int8, .uint8: return 1
        case .int16, .uint16: return 2
        case .int32, .uint32: return 4
        case .int64, .uint64: return 8
        case .string: return nil
        }
    }

    public var isSigned: Bool { self == .int8 || self == .int16 || self == .int32 || self == .int64 }

    /// Reads one integer value of this type. Signed values are sign-extended into
    /// the Int64 bit pattern so that they compare and print correctly.
    func read(_ r: inout ByteReader) throws -> Int64 {
        switch self {
        case .int8: return Int64(Int8(bitPattern: try r.u8()))
        case .uint8: return Int64(try r.u8())
        case .int16: return Int64(Int16(bitPattern: try r.u16()))
        case .uint16: return Int64(try r.u16())
        case .int32: return Int64(Int32(bitPattern: try r.u32()))
        case .uint32: return Int64(try r.u32())
        case .int64: return Int64(bitPattern: try r.u64())
        case .uint64: return Int64(bitPattern: try r.u64())
        case .string: throw PTPError.notSupported("string property")
        }
    }

    /// Encodes a value of this type for SetDevicePropValue.
    public func encode(_ value: Int64) -> [UInt8] {
        var w = ByteWriter()
        switch self {
        case .int8, .uint8: w.u8(UInt8(truncatingIfNeeded: value))
        case .int16, .uint16: w.u16(UInt16(truncatingIfNeeded: value))
        case .int32, .uint32: w.u32(UInt32(truncatingIfNeeded: value))
        case .int64, .uint64: w.u64(UInt64(bitPattern: value))
        case .string: break
        }
        return w.bytes
    }
}

/// The standard PTP DevicePropDesc dataset (GetDevicePropDesc, 0x1014), for
/// integer properties. The allowed values come from the camera, so the app
/// never has to guess which shutter speeds or apertures exist.
public struct DevicePropDesc: Sendable {
    public enum Form: Sendable {
        case none
        case range(min: Int64, max: Int64, step: Int64)
        case enumeration([Int64])
    }

    public var code: UInt16
    public var dataType: PTPDataType
    public var writable: Bool
    public var factoryDefault: Int64
    public var current: Int64
    public var form: Form

    public init(_ bytes: [UInt8]) throws {
        var r = ByteReader(bytes)
        code = try r.u16()
        let rawType = try r.u16()
        guard let type = PTPDataType(rawValue: rawType), type != .string else {
            throw PTPError.notSupported(String(format: "property 0x%04X has data type 0x%04X", code, rawType))
        }
        dataType = type
        writable = try r.u8() == 1
        factoryDefault = try type.read(&r)
        current = try type.read(&r)
        switch try r.u8() {
        case 1:
            form = .range(min: try type.read(&r), max: try type.read(&r), step: try type.read(&r))
        case 2:
            let count = Int(try r.u16())
            var values: [Int64] = []
            for _ in 0..<count { values.append(try type.read(&r)) }
            form = .enumeration(values)
        default:
            form = .none
        }
    }

    /// The values a picker can offer. Ranges are expanded only when small.
    public var allowedValues: [Int64] {
        switch form {
        case .enumeration(let values): return values
        case .range(let lo, let hi, let step):
            guard step > 0, (hi - lo) / step <= 400 else { return [current] }
            return Array(stride(from: lo, through: hi, by: Int64.Stride(step)))
        case .none: return [current]
        }
    }
}
