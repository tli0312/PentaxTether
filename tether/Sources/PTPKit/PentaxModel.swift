import Foundation

/// Pentax vendor PTP operation and property codes (vendor extension 0x0000000D).
public enum PentaxOp {
    public static let setVendorMode: UInt16 = 0x9001
    /// Older bodies' acknowledgement after a photo was fetched with standard
    /// GetObject: one parameter, the object handle.
    public static let receivedCreatedObject: UInt16 = 0x9003
    public static let getLiveViewFrame: UInt16 = 0x9006
    public static let getTransferCandidateFileInfo: UInt16 = 0x900B
    public static let getCamFileOperationCommand: UInt16 = 0x900C
    public static let getTransferFileDataBlock: UInt16 = 0x900D
    public static let deleteTransferCandidate: UInt16 = 0x900E
    public static let getAllConditions: UInt16 = 0x900F
    public static let initiateCapture: UInt16 = 0x9011
    public static let terminateCapture: UInt16 = 0x9012
    public static let focusControl: UInt16 = 0x9016
    public static let focusControlNew: UInt16 = 0x9017

    /// The vendor identifier sent as the first SetVendorMode parameter.
    public static let vendorID: UInt32 = 13
}

public enum PentaxProp {
    public static let shutterSpeed: UInt16 = 0xD00F     // UINT64: numerator (low 32) / denominator (high 32)
    public static let fNumber: UInt16 = 0x5007          // UINT16, f-number × 100 (standard PTP)
    public static let extendedISO: UInt16 = 0xD01E      // UINT32 ISO
    public static let standardISO: UInt16 = 0x500F      // UINT16 ISO, fallback
    public static let exposureBias: UInt16 = 0x5010     // INT16 (standard PTP)
    public static let usbLiveViewMode: UInt16 = 0xD035  // UINT8, 1 = PC live view on
}

/// Which focus-drive command a body uses.
public enum PentaxFocusFamily: String, Sendable {
    /// 0x9016 with (amount, direction).
    case old
    /// 0x9017 with one signed displacement.
    case new
}

/// A Pentax body known to speak the vendor protocol over USB in PTP mode.
public struct PentaxModel: Sendable, Equatable {
    public var name: String
    /// Prefix of the DeviceInfo model string. Longer prefixes are checked first.
    public var modelPrefix: String
    public var usbProductID: Int
    /// Number sent as SetVendorMode parameter 2 (the same ID pktriggercord uses).
    public var modelNumber: UInt32
    public var extensionVersion: UInt32
    public var focusFamily: PentaxFocusFamily
    /// Whether this body has been seen working with PentaxTether itself.
    public var testedWithPentaxTether: Bool
    /// Whether the body has the newer "transfer candidate" download commands
    /// (0x900B to 0x900E). IMAGE Transmitter 2 marks the 645Z without them: it
    /// fetches photos with standard PTP GetObject and acknowledges them with
    /// 0x9003 instead. A body listed as true still falls back to that path if
    /// it answers 0x900B with OperationNotSupported.
    public var newTransfer: Bool = true

    public static let usbVendorID = 0x25FB

    /// Model numbers and focus families as published by the libgphoto2 Pentax
    /// research fork (docs/pentax). The 645Z has no new-transfer commands there,
    /// which a user's 645Z (firmware 1.30) confirmed in December 2026 by
    /// answering 0x900B with OperationNotSupported. The K-1, KP and K-3 Mark III rows were
    /// confirmed on hardware with PentaxTether 0.1.1 on 12 December 2026
    /// (vendor mode, capture, download); the others are still unconfirmed.
    public static let all: [PentaxModel] = [
        PentaxModel(name: "K-1 Mark II", modelPrefix: "PENTAX K-1 Mark II", usbProductID: 0x0183, modelNumber: 78400, extensionVersion: 1, focusFamily: .old, testedWithPentaxTether: false),
        PentaxModel(name: "K-1", modelPrefix: "PENTAX K-1", usbProductID: 0x0179, modelNumber: 77970, extensionVersion: 1, focusFamily: .old, testedWithPentaxTether: true),
        PentaxModel(name: "KP", modelPrefix: "PENTAX KP", usbProductID: 0x017F, modelNumber: 78380, extensionVersion: 1, focusFamily: .new, testedWithPentaxTether: true),
        PentaxModel(name: "K-3 Mark III Monochrome", modelPrefix: "PENTAX K-3 Mark III Monochrome", usbProductID: 0x018F, modelNumber: 78550, extensionVersion: 1, focusFamily: .new, testedWithPentaxTether: false),
        PentaxModel(name: "K-3 Mark III", modelPrefix: "PENTAX K-3 Mark III", usbProductID: 0x0189, modelNumber: 78420, extensionVersion: 1, focusFamily: .new, testedWithPentaxTether: true),
        PentaxModel(name: "K-70", modelPrefix: "PENTAX K-70", usbProductID: 0x017D, modelNumber: 78370, extensionVersion: 1, focusFamily: .old, testedWithPentaxTether: false),
        PentaxModel(name: "KF", modelPrefix: "PENTAX KF", usbProductID: 0x018E, modelNumber: 78520, extensionVersion: 1, focusFamily: .old, testedWithPentaxTether: false),
        PentaxModel(name: "645Z", modelPrefix: "PENTAX 645Z", usbProductID: 0x0167, modelNumber: 77840, extensionVersion: 1, focusFamily: .old, testedWithPentaxTether: false, newTransfer: false),
        PentaxModel(name: "K-3", modelPrefix: "PENTAX K-3", usbProductID: 0x0165, modelNumber: 77760, extensionVersion: 1, focusFamily: .old, testedWithPentaxTether: false),
    ]

    /// Finds the body from the DeviceInfo model string (as IMAGE Transmitter 2
    /// does), falling back to the USB product ID when the string is unknown.
    /// "PENTAX K-3 II" must not match "PENTAX K-3", so a prefix only counts when
    /// the next character is the end of the string or a space that isn't
    /// followed by a generation suffix we don't know.
    public static func identify(deviceModel: String?, usbProductID: Int?) -> PentaxModel? {
        if let model = deviceModel?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
            let sorted = all.sorted { $0.modelPrefix.count > $1.modelPrefix.count }
            for candidate in sorted where model.hasPrefix(candidate.modelPrefix) {
                let rest = model.dropFirst(candidate.modelPrefix.count)
                if rest.isEmpty { return candidate }
                if rest.first == " " && !rest.dropFirst().hasPrefix("II") && !rest.dropFirst().hasPrefix("Mark") {
                    return candidate
                }
            }
            // An unfamiliar model string: product IDs are unique per body, so trust
            // the ID only when the string doesn't name a different listed body.
            guard let pid = usbProductID, let byID = all.first(where: { $0.usbProductID == pid }) else { return nil }
            let namesOther = all.contains { $0.usbProductID != pid && model.hasPrefix($0.modelPrefix) }
            return namesOther ? nil : byID
        }
        if let pid = usbProductID { return all.first { $0.usbProductID == pid } }
        return nil
    }
}
