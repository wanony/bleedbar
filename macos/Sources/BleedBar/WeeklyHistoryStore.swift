import Foundation

// Stores strictly bounded, normalized weekly remaining snapshots locally on disk.
// Zero account IDs, tokens, or telemetry. Each provider is capped at 512 samples by Blood core.
final class WeeklyHistoryStore {
    let fileURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var histories: [ProviderId: ProviderHistory] = [:]

    init(fileURL: URL? = nil) {
        if let explicit = fileURL {
            self.fileURL = explicit
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            self.fileURL = appSupport.appendingPathComponent("BleedBar/history.json")
        }
        encoder.outputFormatting = [.sortedKeys]
        load()
    }

    func history(for provider: ProviderId) -> ProviderHistory {
        histories[provider] ?? .empty(provider)
    }

    @discardableResult
    func record(snapshot: ProviderSnapshot) -> ProviderHistory {
        let current = history(for: snapshot.provider)
        let updated = BloodBridge.shared.recordWeeklySample(history: current, snapshot: snapshot)
        if updated != current {
            histories[snapshot.provider] = updated
            save()
        }
        return updated
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let parsed = try? decoder.decode(HistoryStoreData.self, from: data)
        else {
            return
        }
        for entry in parsed.providers {
            histories[entry.provider] = entry
        }
    }

    private func save() {
        let list = ProviderId.allCases.compactMap { histories[$0] }
        let payload = HistoryStoreData(version: 1, providers: list)
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try encoder.encode(payload)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Keep running cleanly if disk is temporarily read-only.
        }
    }
}
