import AppKit
import TetherCore

enum StartMode: String {
    /// Show the newest photo already in the folder (fullscreen.sh -l).
    case newest
    /// Show nothing until a new photo arrives (fullscreen.sh -w).
    case waitForNext
}

/// Remembered choices, kept in the app's preferences (UserDefaults).
struct Settings {
    private let defaults = UserDefaults.standard

    static let defaultFolder = (NSHomeDirectory() as NSString).appendingPathComponent("Pictures/Temp")

    var folderPath: String {
        get { defaults.string(forKey: "folderPath") ?? Settings.defaultFolder }
        nonmutating set { defaults.set(newValue, forKey: "folderPath") }
    }

    var startMode: StartMode {
        get { StartMode(rawValue: defaults.string(forKey: "startMode") ?? "") ?? .newest }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "startMode") }
    }

    var pairPreference: PairPreference {
        get { PairPreference(rawValue: defaults.string(forKey: "pairPreference") ?? "") ?? .jpeg }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "pairPreference") }
    }

    var startInFullScreen: Bool {
        get { defaults.object(forKey: "startInFullScreen") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "startInFullScreen") }
    }

    var followNewShots: Bool {
        get { defaults.object(forKey: "followNewShots") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "followNewShots") }
    }

    var pinInfo: Bool {
        get { defaults.bool(forKey: "pinInfo") }
        nonmutating set { defaults.set(newValue, forKey: "pinInfo") }
    }

    var keepDisplayAwake: Bool {
        get { defaults.object(forKey: "keepDisplayAwake") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "keepDisplayAwake") }
    }

    /// The display the viewer was last shown on.
    var displayID: CGDirectDisplayID? {
        get { (defaults.object(forKey: "displayID") as? NSNumber)?.uint32Value }
        nonmutating set {
            if let newValue { defaults.set(NSNumber(value: newValue), forKey: "displayID") }
            else { defaults.removeObject(forKey: "displayID") }
        }
    }

    /// Display IDs can change after a restart, so the name is kept as a fallback.
    var displayName: String? {
        get { defaults.string(forKey: "displayName") }
        nonmutating set { defaults.set(newValue, forKey: "displayName") }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
