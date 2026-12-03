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
    var pricedTypes: Set<ModelType>? = nil
    var discountedTypes: Set<ModelType>? = nil

    func hasListedPrice(for type: ModelType) -> Bool {
        let listed = pricedTypes ?? (rates == nil ? [] : Set((outputTypes ?? [.text]).filter(\.canRank)))
        return type == .all ? !listed.isEmpty : listed.contains(type)
    }

    func isFree(for type: ModelType) -> Bool {
        switch type {
        case .text: return rates?.isFree == true
        case .embeddings: return rates?.input == 0
        case .all:
            if modelID.hasSuffix(":free") { return true }
            let types = pricedTypes ?? outputTypes ?? [.text]
            return !types.isEmpty && types.allSatisfy { $0.canRank && isFree(for: $0) }
        default: return modelID.hasSuffix(":free")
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
        async let pricedVideos = videoPrices(for: gateway)
        let data = try await catalogData(at: gateway.endpoint)
        let videos = await pricedVideos
        let models = try decode(data, pricedVideos: videos)
        return CatalogSnapshot(fetchedAt: .now, models: models)
    }

    static func openRouterDiscount(_ modelID: String) async throws -> Bool {
        let parts = modelID.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0 != ".." && $0 != "." }) else { return false }
        let url = URL(string: "https://openrouter.ai/api/v1/models")!
            .appending(component: String(parts[0])).appending(component: String(parts[1]))
            .appending(path: "endpoints")
        let data = try await catalogData(at: url, timeout: 8)
        let payload = try JSONDecoder().decode(EndpointPayload.self, from: data)
        return payload.data.endpoints.contains { endpoint in
            guard let discount = endpoint.pricing?.amount(.discount) else { return false }
            return discount > 0 && discount <= 1
        }
    }

    private static func videoPrices(for gateway: Gateway) async -> Set<String> {
        guard gateway == .openRouter,
              let data = try? await catalogData(at: URL(string: "https://openrouter.ai/api/v1/videos/models")!, timeout: 8),
              let payload = try? JSONDecoder().decode(VideoPayload.self, from: data) else { return [] }
        return Set(payload.data.filter { video in
            video.pricingSKUs?.values.contains { price in
                guard let amount = price.amount else { return false }
                return amount > 0 || (amount == 0 && video.id.hasSuffix(":free"))
            } == true
        }.map(\.id))
    }

    private static func catalogData(at url: URL, timeout: TimeInterval = 20) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw CatalogError.http((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        return data
    }

    static func decode(_ data: Data, pricedVideos: Set<String> = []) throws -> [String: ModelQuote] {
        let entries = try JSONDecoder().decode(Payload.self, from: data).data
        var models: [String: ModelQuote] = [:]
        for entry in entries {
            let types = Set((entry.architecture?.outputModalities ?? []).compactMap(ModelType.init(rawValue:)))
            guard !types.isEmpty, !entry.id.isEmpty else { continue }
            let rates: TokenRates?
            if entry.architecture?.inputModalities?.contains("text") == true,
               let input = entry.pricing?.amount(.prompt), input >= 0 {
                if types.contains(.text), let output = entry.pricing?.amount(.completion), output >= 0 {
                    rates = TokenRates(input: input * 1_000_000, output: output * 1_000_000)
                } else if !types.contains(.text), types.contains(.embeddings) {
                    rates = TokenRates(input: input * 1_000_000, output: 0)
                } else {
                    rates = nil
                }
            } else {
                rates = nil
            }
            let pricedTypes = types.filter { type in
                switch type {
                case .text:
                    return rates != nil && (types.count == 1 || rates?.isFree == false || entry.id.hasSuffix(":free"))
                case .embeddings: return rates != nil
                case .video: return pricedVideos.contains(entry.id)
                default:
                    return priceFields(for: type).contains { field in
                        guard let amount = entry.pricing?.amount(field) else { return false }
                        return amount > 0 || (amount == 0 && entry.id.hasSuffix(":free"))
                    }
                }
            }
            guard !pricedTypes.isEmpty else { continue }
            let discountedTypes = pricedTypes.filter { type in
                priceFields(for: type).contains { field in
                    guard let current = entry.pricing?.amount(field), current >= 0,
                          let original = entry.pricing?.original?[field.rawValue]?.amount else { return false }
                    return current < original
                }
            }
            models[entry.id] = ModelQuote(
                modelID: entry.id, name: entry.name ?? entry.id,
                rates: pricedTypes.contains(where: \.canRank) ? rates : nil,
                outputTypes: types, pricedTypes: pricedTypes, discountedTypes: discountedTypes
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
                guard quote.hasListedPrice(for: type), let rates = quote.rates,
                      !hideFree || !quote.isFree(for: type) else { continue }
                let item = RankedModel(quote: quote, gateway: gateway, rates: rates)
                if let existing = cheapest[item.id], !comesBefore(item, existing, mix: mix) { continue }
                cheapest[item.id] = item
            }
        }
        return Array(cheapest.values.sorted { comesBefore($0, $1, mix: mix) }.prefix(limit))
    }

    private enum PriceField: String, CodingKey, CaseIterable {
        case prompt, completion, request, discount, original
        case imageOutput = "image_output"
        case audioOutput = "audio_output"
    }

    private static func priceFields(for type: ModelType) -> [PriceField] {
        switch type {
        case .text: [.prompt, .completion]
        case .embeddings: [.prompt]
        case .image: [.imageOutput]
        case .audio: [.audioOutput]
        case .video, .all: []
        default: [.prompt, .completion, .request]
        }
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
        let original: [String: WirePrice]?
        private let amounts: [PriceField: WirePrice]

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: PriceField.self)
            original = try? fields.decodeIfPresent([String: WirePrice].self, forKey: .original)
            amounts = Dictionary(uniqueKeysWithValues: PriceField.allCases.compactMap { field in
                guard field != .original, let price = try? fields.decode(WirePrice.self, forKey: field) else { return nil }
                return (field, price)
            })
        }

        func amount(_ field: PriceField) -> Decimal? { amounts[field]?.amount }
    }

    private struct EndpointPayload: Decodable {
        struct Data: Decodable {
            struct Endpoint: Decodable { let pricing: Pricing? }
            let endpoints: [Endpoint]
        }
        let data: Data
    }

    private struct VideoPayload: Decodable {
        struct Video: Decodable {
            let id: String
            let pricingSKUs: [String: WirePrice]?

            enum CodingKeys: String, CodingKey {
                case id
                case pricingSKUs = "pricing_skus"
            }
        }
        let data: [Video]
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
