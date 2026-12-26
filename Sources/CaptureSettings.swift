import Foundation

/// Change only the screenshot destination and thumbnail settings. Keep a
/// persistent before-image so a crashed app can't lose the user's settings.
final class CaptureSettings {
    private let domain: CFString
    private let defaults: UserDefaults
    private let backupKey = "OriginalScreenshotSettings"
    private let desired: [String: Any]

    init(folder: URL, domain: String = "com.apple.screencapture", defaults: UserDefaults = .standard) {
        self.domain = domain as CFString
        self.defaults = defaults
        self.desired = ["location": folder.path, "target": "file", "show-thumbnail": false]
    }

    private func read(_ key: String) -> Any? {
        CFPreferencesCopyValue(key as CFString, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    @discardableResult private func sync() -> Bool {
        CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    private func matches(_ key: String) -> Bool {
        guard let value = read(key) as? NSObject else { return false }
        return value.isEqual(desired[key])
    }

    var active: Bool {
        sync()
        return desired.keys.allSatisfy(matches)
    }

    func apply() throws {
        sync()
        var saved = defaults.dictionary(forKey: backupKey) ?? [:]
        for key in desired.keys where saved[key] == nil || !matches(key) {
            // An empty dictionary encodes a key that was previously unset.
            var record: [String: Any] = [:]
            record["value"] = read(key)
            saved[key] = record
        }
        defaults.set(saved, forKey: backupKey)
        guard defaults.synchronize() else { throw Failure.backup }
        CFPreferencesSetMultiple(desired as CFDictionary, nil, domain,
                                 kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard sync(), active else {
            restore()
            throw Failure.destination
        }
    }

    @discardableResult func restore() -> Bool {
        guard let saved = defaults.dictionary(forKey: backupKey) as? [String: [String: Any]] else { return true }
        sync()
        // Respect changes the user made in the system Screenshot toolbar.
        for (key, record) in saved where matches(key) {
            CFPreferencesSetValue(key as CFString, record["value"] as CFPropertyList?, domain,
                                  kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
        guard sync() else { return false }
        defaults.removeObject(forKey: backupKey)
        defaults.synchronize()
        return true
    }

    enum Failure: LocalizedError {
        case backup, destination
        var errorDescription: String? {
            switch self {
            case .backup: return "The current screenshot settings could not be saved."
            case .destination: return "macOS did not accept the new screenshot destination."
            }
        }
    }
}
