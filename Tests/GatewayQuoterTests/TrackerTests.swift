import Foundation
import Testing
@testable import GatewayQuoter

@Test func decodesCatalogPricingAndFiltersUnsupportedModels() throws {
    let payload = """
    {"data":[
      {"id":"priced","architecture":{"input_modalities":["text","image"],"output_modalities":["text"]},
        "pricing":{"prompt":"0.000000125","completion":0.0000005,"original":{"prompt":"0.00000025"}}},
      {"id":"free","architecture":{"input_modalities":["text"],"output_modalities":["text"]},
        "pricing":{"prompt":"0","completion":"0"}},
      {"id":"auto","architecture":{"input_modalities":["text"],"output_modalities":["text"]},
        "pricing":{"prompt":"-1","completion":"-1"}},
      {"id":"unknown","architecture":{"input_modalities":["text"],"output_modalities":["text"]},
        "pricing":{"prompt":"0"}},
      {"id":"embedding","architecture":{"input_modalities":["text"],"output_modalities":["embeddings"]},
        "pricing":{"prompt":"0.0000001","completion":"0"}},
      {"id":"image","architecture":{"input_modalities":["text"],"output_modalities":["image"]},
        "pricing":{"prompt":"0","completion":"0","image_output":"0.01"}},
      {"id":"speech","architecture":{"input_modalities":["text"],"output_modalities":["speech"]},
        "pricing":{"prompt":"0","completion":"0.0025"}},
      {"id":"placeholder","architecture":{"input_modalities":["text"],"output_modalities":["video"]},
        "pricing":{"prompt":"0","completion":"0"}},
      {"id":"video","architecture":{"input_modalities":["text"],"output_modalities":["text","video"]},
        "pricing":{"prompt":"0","completion":"0"}}
    ]}
    """
    let quotes = try Catalog.decode(Data(payload.utf8), pricedVideos: ["video"])
    #expect(Set(quotes.keys) == ["priced", "free", "embedding", "image", "speech", "video"])
    #expect(quotes["priced"]?.rates == TokenRates(input: Decimal(string: "0.125")!, output: Decimal(string: "0.5")!))
    #expect(quotes["free"]?.rates?.isFree == true)
    #expect(quotes["image"]?.hasListedPrice(for: .image) == true)
    #expect(quotes["image"]?.isFree(for: .image) == false)
    #expect(quotes["image"]?.rates == nil)
    #expect(quotes["speech"]?.rates == nil)
    #expect(quotes["video"]?.hasListedPrice(for: .video) == true)
    #expect(quotes["video"]?.hasListedPrice(for: .text) == false)
    #expect(quotes["priced"]?.discountedTypes == [.text])
    #expect(quotes["priced"]?.hasListedPrice(for: .image) == false)
    let now = Date.now
    let catalog = [Gateway.openRouter: CatalogSnapshot(fetchedAt: now, models: quotes)]
    let embeddings = Catalog.ranked(catalog, gateways: [.openRouter], mix: TokenMix(), hideFree: true,
                                    now: now, type: .embeddings)
    #expect(embeddings.map(\.id) == ["embedding"])
    #expect(embeddings.first?.rates.output == 0)
}

@Test func readsSavedQuotesFromBeforeModelTypes() throws {
    let payload = #"{"modelID":"example/model","name":"Example","rates":{"input":2,"output":3}}"#
    let quote = try JSONDecoder().decode(ModelQuote.self, from: Data(payload.utf8))
    #expect(quote.hasListedPrice(for: .text))
    #expect(!quote.hasListedPrice(for: .image))
    #expect(quote.rates?.input == 2)
}

@Test func ranksUniqueModelsByTokenMixWithFreeAndStaleFilters() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    let open = snapshot(now, [
        quote("shared", input: 1, output: 7), quote("free", input: 0, output: 0),
        quote("cheap-input", input: 1, output: 10)
    ])
    let nous = snapshot(now, [
        quote("shared", input: 2, output: 1), quote("cheap-output", input: 8, output: 1),
        quote("extra-1", input: 20, output: 20), quote("extra-2", input: 21, output: 21),
        quote("extra-3", input: 22, output: 22)
    ] + (4...8).map { quote("extra-\($0)", input: 20 + $0, output: 20 + $0) })
    let catalogs: [Gateway: CatalogSnapshot] = [.openRouter: open, .nous: nous]
    let ranked = Catalog.ranked(catalogs, gateways: Gateway.allCases, mix: TokenMix(), hideFree: true, now: now)
    #expect(ranked.map(\.id) == ["shared", "cheap-input", "cheap-output", "extra-1", "extra-2"])
    #expect(ranked.first?.gateway == .nous)
    #expect(ranked.first?.rates.quote(SavedTracker().mix) == Decimal(string: "2.5"))
    let expanded = Catalog.ranked(catalogs, gateways: Gateway.allCases, mix: TokenMix(),
                                  hideFree: true, now: now, limit: 10)
    #expect(expanded.map(\.id) == ["shared", "cheap-input", "cheap-output"] + (1...7).map { "extra-\($0)" })

    let inputOnly = TokenMix(input: 1_000, output: 0)
    let reranked = Catalog.ranked(catalogs, gateways: [.openRouter], mix: inputOnly, hideFree: false, now: now)
    #expect(reranked.map(\.id) == ["free", "cheap-input", "shared"])
    #expect(Catalog.ranked(catalogs, gateways: Gateway.allCases, mix: TokenMix(),
                           hideFree: false, now: now.addingTimeInterval(751)).isEmpty)
}

@Test func tracksPriceChangesAndBreaksHistoryAfterMissingObservations() throws {
    let start = Date(timeIntervalSince1970: 1_000_000)
    var saved = SavedTracker()
    let original = quote("a", input: 1, output: 2)
    let cheaper = quote("a", input: 1, output: 1)
    saved.record(snapshot(start, [original]), for: .nous)
    saved.record(snapshot(start.addingTimeInterval(300), [original]), for: .nous)
    saved.record(snapshot(start.addingTimeInterval(600), [cheaper]), for: .nous)
    saved.record(snapshot(start.addingTimeInterval(900), [quote("b", input: 2, output: 2)]), for: .nous)
    saved.record(snapshot(start.addingTimeInterval(1_200), [cheaper]), for: .nous)
    saved.record(snapshot(start.addingTimeInterval(2_400), [cheaper]), for: .nous)
    saved.favourites["a"] = "a"
    let restored = try JSONDecoder().decode(SavedTracker.self, from: JSONEncoder().encode(saved))
    let runs = try #require(restored.history[.nous]?["a"])
    #expect(runs.map(\.rates) == [original.rates, cheaper.rates, cheaper.rates, cheaper.rates])
    #expect(runs.map(\.seriesStart) == [start, start, start.addingTimeInterval(1_200), start.addingTimeInterval(2_400)])
    #expect(runs.first?.end == start.addingTimeInterval(300))
    #expect(restored.favourites["a"] == "a")
    #expect(restored.snapshots[.nous]?.models["a"] == cheaper)
}

@Test func liveFeeds() async throws {
    guard ProcessInfo.processInfo.environment["GATEWAY_QUOTER_LIVE_TEST"] == "1" else { return }
    async let open = Catalog.fetch(.openRouter)
    async let nous = Catalog.fetch(.nous)
    let snapshots = try await [Gateway.openRouter: open, .nous: nous]
    for gateway in Gateway.allCases {
        let quotes = try #require(snapshots[gateway]?.models)
        print("\(gateway.rawValue): \(quotes.count) listings across \(Set(quotes.values.flatMap { $0.outputTypes ?? [] }).count) model types")
        #expect(quotes.count >= 5)
        #expect(quotes.values.contains { $0.hasListedPrice(for: .image) })
        #expect(quotes.values.contains { $0.hasListedPrice(for: .embeddings) })
        if gateway == .openRouter {
            #expect(quotes.values.filter { $0.hasListedPrice(for: .video) }.count >= 10)
        }
    }
    #expect(Catalog.ranked(snapshots, gateways: Gateway.allCases, mix: TokenMix(), hideFree: true, now: .now).count == 5)
}

private func quote(_ id: String, input: Int, output: Int) -> ModelQuote {
    ModelQuote(modelID: id, name: id, rates: TokenRates(input: Decimal(input), output: Decimal(output)))
}

private func snapshot(_ date: Date, _ models: [ModelQuote]) -> CatalogSnapshot {
    CatalogSnapshot(fetchedAt: date, models: Dictionary(uniqueKeysWithValues: models.map { ($0.modelID, $0) }))
}
