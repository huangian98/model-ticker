import Foundation

enum Gateway: String, CaseIterable, Codable, Identifiable, Sendable {
    case openRouter = "OpenRouter"
    case nous = "Nous"

    var id: Self { self }

    var endpoint: URL {
        switch self {
        case .openRouter: URL(string: "https://openrouter.ai/api/v1/models?output_modalities=all")!
        case .nous: URL(string: "https://inference-api.nousresearch.com/v1/models")!
        }
    }

    func listing(for modelID: String) -> URL {
        switch self {
        case .openRouter: URL(string: "https://openrouter.ai")!.appending(path: modelID)
        case .nous: URL(string: "https://portal.nousresearch.com/models")!
        }
    }
}

enum ModelType: String, CaseIterable, Codable, Identifiable, Sendable {
    case all
    case text
    case image
    case audio
    case speech
    case transcription
    case video
    case embeddings
    case rerank
    case decisions

    var id: Self { self }

    var label: String {
        switch self {
        case .all: "All types"
        case .rerank: "Reranking"
        default: rawValue.capitalized
        }
    }

    var canRank: Bool { self == .text || self == .embeddings }

    func tokenMix(_ mix: TokenMix) -> TokenMix {
        self == .embeddings ? TokenMix(input: mix.input, output: 0) : mix
    }
}

struct TokenMix: Codable, Equatable {
    var input = 1_000_000
    var output = 500_000
}

struct TokenRates: Codable, Equatable, Sendable {
    let input: Decimal
    let output: Decimal

    var isFree: Bool { input == 0 && output == 0 }

    func quote(_ mix: TokenMix) -> Decimal {
        (input * Decimal(mix.input) + output * Decimal(mix.output)) / 1_000_000
    }
}

struct ModelQuote: Codable, Equatable, Sendable {
    let modelID: String
    let name: String
    let rates: TokenRates?
    var outputTypes: Set<ModelType>? = nil

    func matches(_ type: ModelType) -> Bool {
        type == .all || (outputTypes ?? [.text]).contains(type)
    }

    func isFree(for type: ModelType) -> Bool {
        switch type {
        case .text: rates?.isFree == true
        case .embeddings: rates?.input == 0
        default: modelID.hasSuffix(":free")
        }
    }
}

struct CatalogSnapshot: Codable, Sendable {
    let fetchedAt: Date
    let models: [String: ModelQuote]
}

struct RankedModel: Identifiable {
    let quote: ModelQuote
    let gateway: Gateway
    let rates: TokenRates

    var id: String { quote.modelID }
}

enum Catalog {
    static let refreshInterval: TimeInterval = 300
    static let maximumGap: TimeInterval = 750

    static func fetch(_ gateway: Gateway) async throws -> CatalogSnapshot {
        var request = URLRequest(url: gateway.endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw CatalogError.http((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        return CatalogSnapshot(fetchedAt: .now, models: try decode(data))
    }

    static func decode(_ data: Data) throws -> [String: ModelQuote] {
        let entries = try JSONDecoder().decode(Payload.self, from: data).data
        var models: [String: ModelQuote] = [:]
        for entry in entries {
            let types = Set((entry.architecture?.outputModalities ?? []).compactMap(ModelType.init(rawValue:)))
            guard !types.isEmpty, !entry.id.isEmpty else { continue }
            var rates: TokenRates?
            if entry.architecture?.inputModalities?.contains("text") == true,
               let input = entry.pricing?.prompt?.amount, input >= 0 {
                if types.contains(.text), let output = entry.pricing?.completion?.amount, output >= 0 {
                    rates = TokenRates(input: input * 1_000_000, output: output * 1_000_000)
                } else if !types.contains(.text), types.contains(.embeddings) {
                    rates = TokenRates(input: input * 1_000_000, output: 0)
                }
            }
            // Keep specialized models in the catalog even if they lack comparable token rates.
            guard rates != nil || types != [.text] else { continue }
            models[entry.id] = ModelQuote(
                modelID: entry.id, name: entry.name ?? entry.id,
                rates: rates, outputTypes: types
            )
        }
        guard !models.isEmpty else { throw CatalogError.empty }
        return models
    }

    static func ranked(
        _ snapshots: [Gateway: CatalogSnapshot], gateways: [Gateway], mix: TokenMix,
        hideFree: Bool, now: Date, type: ModelType = .text, limit: Int = 5
    ) -> [RankedModel] {
        guard type.canRank, limit > 0 else { return [] }
        let mix = type.tokenMix(mix)
        var cheapest: [String: RankedModel] = [:]
        for gateway in gateways {
            guard let snapshot = snapshots[gateway],
                  now.timeIntervalSince(snapshot.fetchedAt) <= maximumGap else { continue }
            for quote in snapshot.models.values {
                guard quote.matches(type), let rates = quote.rates,
                      !hideFree || !quote.isFree(for: type) else { continue }
                let item = RankedModel(quote: quote, gateway: gateway, rates: rates)
                if let existing = cheapest[item.id], !comesBefore(item, existing, mix: mix) { continue }
                cheapest[item.id] = item
            }
        }
        return Array(cheapest.values.sorted { comesBefore($0, $1, mix: mix) }.prefix(limit))
    }

    private static func comesBefore(_ lhs: RankedModel, _ rhs: RankedModel, mix: TokenMix) -> Bool {
        let left = lhs.rates.quote(mix)
        let right = rhs.rates.quote(mix)
        if left != right { return left < right }
        if lhs.id != rhs.id { return lhs.id < rhs.id }
        return lhs.gateway.rawValue < rhs.gateway.rawValue
    }

    private struct Payload: Decodable {
        let data: [Entry]
    }

    private struct Entry: Decodable {
        let id: String
        let name: String?
        let architecture: Architecture?
        let pricing: Pricing?
    }

    private struct Architecture: Decodable {
        let inputModalities: [String]?
        let outputModalities: [String]?

        enum CodingKeys: String, CodingKey {
            case inputModalities = "input_modalities"
            case outputModalities = "output_modalities"
        }
    }

    private struct Pricing: Decodable {
        let prompt: WirePrice?
        let completion: WirePrice?
    }

    private struct WirePrice: Decodable {
        let amount: Decimal?

        init(from decoder: any Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let string = try? value.decode(String.self) {
                amount = Decimal(string: string, locale: Locale(identifier: "en_US_POSIX"))
            } else {
                amount = try? value.decode(Decimal.self)
            }
        }
    }

    private enum CatalogError: LocalizedError {
        case http(Int)
        case empty

        var errorDescription: String? {
            switch self {
            case .http(let status): "HTTP \(status)"
            case .empty: "No supported models returned"
            }
        }
    }
}
