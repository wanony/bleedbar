import Foundation

final class PreferencesStore {
    let fileURL: URL
    private let encoder = JSONEncoder()

    init(fileURL: URL? = nil) {
        if let explicit = fileURL {
            self.fileURL = explicit
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            self.fileURL = appSupport.appendingPathComponent("BleedBar/preferences.json")
        }
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    }

    func load() -> Preferences {
        guard let data = try? Data(contentsOf: fileURL) else {
            return .defaults()
        }
        return BloodBridge.shared.normalizePreferences(raw: data)
    }

    @discardableResult
    func save(_ prefs: Preferences) -> Preferences {
        let normalized: Preferences
        if let raw = try? encoder.encode(prefs) {
            normalized = BloodBridge.shared.normalizePreferences(raw: raw)
        } else {
            normalized = .defaults()
        }
        do {
            let dir = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try encoder.encode(normalized)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Keep running cleanly with in-memory preferences if disk is temporarily read-only.
        }
        return normalized
    }
}
