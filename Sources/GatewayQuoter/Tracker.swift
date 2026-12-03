import Foundation
import Observation

struct PriceRun: Codable, Equatable {
    let start: Date
    var end: Date
    let rates: TokenRates
    let seriesStart: Date
}

struct SavedTracker: Codable {
    var snapshots: [Gateway: CatalogSnapshot] = [:]
    var history: [Gateway: [String: [PriceRun]]] = [:]
    var favourites: [String: String] = [:]
    var mix = TokenMix()
    var hideFree = false
    var selectedType: ModelType?

    mutating func record(_ snapshot: CatalogSnapshot, for gateway: Gateway) {
        let previous = snapshots.updateValue(snapshot, forKey: gateway)
        let continuous = previous.map {
            snapshot.fetchedAt.timeIntervalSince($0.fetchedAt) <= Catalog.maximumGap
        } ?? false

        let cutoff = snapshot.fetchedAt.addingTimeInterval(-31 * 86_400)
        var gatewayHistory = history[gateway, default: [:]]
        for id in Set(gatewayHistory.keys).union(snapshot.models.keys) {
            var runs = gatewayHistory[id, default: []].filter { $0.end >= cutoff }
            if let rates = snapshot.models[id]?.rates {
                if continuous, previous?.models[id]?.rates != nil, let last = runs.last {
                    if last.rates == rates {
                        runs[runs.count - 1].end = snapshot.fetchedAt
                    } else {
                        runs.append(PriceRun(
                            start: snapshot.fetchedAt, end: snapshot.fetchedAt,
                            rates: rates, seriesStart: last.seriesStart
                        ))
                    }
                } else {
                    runs.append(PriceRun(
                        start: snapshot.fetchedAt, end: snapshot.fetchedAt,
                        rates: rates, seriesStart: snapshot.fetchedAt
                    ))
                }
            }
            gatewayHistory[id] = runs.isEmpty ? nil : runs
        }
        history[gateway] = gatewayHistory
    }
}

@MainActor @Observable
final class Tracker {
    private(set) var saved: SavedTracker
    private(set) var failures: [Gateway: String] = [:]
    private(set) var refreshing = false
    private(set) var storageIssue: String?

    private let storage: URL
    @ObservationIgnored private var openRouterDiscounts: [String: (date: Date, task: Task<Bool, Never>)] = [:]
    private var storageWritable = true

    init(storage: URL) {
        self.storage = storage
        do {
            saved = try JSONDecoder().decode(SavedTracker.self, from: Data(contentsOf: storage))
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            saved = SavedTracker()
        } catch {
            saved = SavedTracker()
            storageIssue = "Saved data could not be read. A new history will be used."
            // Preserve a damaged or incompatible file beside the new store.
            do {
                try FileManager.default.moveItem(
                    at: storage,
                    to: storage.appendingPathExtension("backup-\(UUID().uuidString)")
                )
            } catch {
                storageIssue = "Saved data is unavailable. Check the application support folder."
                storageWritable = false
            }
        }
    }

    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        await withTaskGroup(of: (Gateway, Result<CatalogSnapshot, any Error>).self) { group in
            for gateway in Gateway.allCases {
                group.addTask {
                    do {
                        return (gateway, .success(try await Catalog.fetch(gateway)))
                    } catch {
                        return (gateway, .failure(error))
                    }
                }
            }
            for await (gateway, result) in group {
                switch result {
                case .success(let snapshot):
                    saved.record(snapshot, for: gateway)
                    failures[gateway] = nil
                    persist()
                case .failure(let error):
                    failures[gateway] = error.localizedDescription
                }
            }
        }
    }

    func toggleFavourite(id: String, name: String) {
        saved.favourites[id] = saved.favourites[id] == nil ? name : nil
        persist()
    }

    func setMix(_ mix: TokenMix) {
        guard mix.input >= 0, mix.output >= 0, mix.input > 0 || mix.output > 0 else { return }
        saved.mix = mix
        persist()
    }

    func setHideFree(_ value: Bool) {
        saved.hideFree = value
        persist()
    }

    func setModelType(_ type: ModelType) {
        saved.selectedType = type
        persist()
    }

    func openRouterDiscount(_ modelID: String) async -> Bool {
        if let cached = openRouterDiscounts[modelID],
           Date.now.timeIntervalSince(cached.date) < Catalog.refreshInterval {
            return await cached.task.value
        }
        let task = Task { (try? await Catalog.openRouterDiscount(modelID)) ?? false }
        openRouterDiscounts[modelID] = (.now, task)
        return await task.value
    }

    private func persist() {
        guard storageWritable else { return }
        do {
            try FileManager.default.createDirectory(at: storage.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(saved).write(to: storage, options: .atomic)
            storageIssue = nil
        } catch {
            storageIssue = "Prices and favourites could not be saved."
        }
    }
}
