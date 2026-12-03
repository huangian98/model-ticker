import AppKit
import Charts
import SwiftUI

private enum GatewayFilter: String, CaseIterable, Identifiable {
    case all = "Both"
    case openRouter = "OpenRouter"
    case nous = "Nous"

    var id: Self { self }

    var gateways: [Gateway] {
        switch self {
        case .all: Gateway.allCases
        case .openRouter: [.openRouter]
        case .nous: [.nous]
        }
    }
}

private enum HistoryRange: String, CaseIterable, Identifiable {
    case day = "24h"
    case week = "7d"
    case month = "30d"

    var id: Self { self }
    var seconds: TimeInterval {
        switch self {
        case .day: 86_400
        case .week: 7 * 86_400
        case .month: 30 * 86_400
        }
    }
}

struct TrackerView: View {
    let tracker: Tracker
    var height: CGFloat = 610
    var onCollapse: (() -> Void)? = nil
    var onRevealTab: (() -> Void)? = nil
    @State private var filter = GatewayFilter.all
    @State private var range = HistoryRange.week
    @State private var query = ""
    @State private var expandedTypes: Set<ModelType> = []
    @State private var selection: String?
    @State private var editingMix = false
    @State private var input = ""
    @State private var output = ""

    private var modelType: ModelType { tracker.saved.selectedType ?? .text }
    private var showTopTen: Bool { expandedTypes.contains(modelType) }
    private var modelLimit: Int { showTopTen ? 10 : 5 }
    private var mixLabel: String {
        let mix = tracker.saved.mix
        if modelType == .embeddings { return "\(mix.input.formatted()) input tokens" }
        return "\(mix.input.formatted()) in / \(mix.output.formatted()) out"
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            VStack(spacing: 0) {
                header
                Divider()
                if let selection {
                    detail(selection, now: timeline.date)
                } else {
                    dashboard(now: timeline.date)
                }
                Divider()
                footer(now: timeline.date)
            }
        }
        .frame(width: 460, height: height)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .scaledToFit()
                .frame(width: 34, height: 34)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Model Ticker").font(.headline)
                Text("Model prices · USD").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if tracker.refreshing {
                ProgressView().controlSize(.small).accessibilityLabel("Refreshing prices")
            }
            Button {
                Task { await tracker.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .disabled(tracker.refreshing)
            .help("Refresh prices")
            .accessibilityLabel("Refresh prices")

            Menu {
                if let onRevealTab {
                    Button("Reset Edge Tab Position", action: onRevealTab)
                }
                Button("Quit Model Ticker") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("App menu")

            if let onCollapse {
                Button(action: onCollapse) {
                    Image(systemName: "chevron.right")
                }
                .help("Collapse sidebar")
                .accessibilityLabel("Collapse sidebar")
                .keyboardShortcut(.escape, modifiers: [])
            }
        }
        .buttonStyle(.borderless)
        .padding(16)
    }

    private func dashboard(now: Date) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                Picker("Gateway", selection: $filter) {
                    ForEach(GatewayFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                HStack(spacing: 8) {
                    Picker("Model type", selection: Binding(
                        get: { modelType },
                        set: { tracker.setModelType($0) }
                    )) {
                        ForEach(ModelType.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityLabel("Model type")

                    TextField("Find a model to favourite", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Find a model to favourite")
                }

                HStack {
                    if modelType.canRank {
                        Button {
                            input = String(tracker.saved.mix.input)
                            output = String(tracker.saved.mix.output)
                            editingMix = true
                        } label: {
                            Label(mixLabel, systemImage: "slider.horizontal.3")
                        }
                        .help("Set the token counts used to estimate and rank prices")
                        .popover(isPresented: $editingMix) { mixEditor }
                    }
                    Spacer()
                    Toggle("Hide free models", isOn: Binding(
                        get: { tracker.saved.hideFree },
                        set: { tracker.setHideFree($0) }
                    ))
                    .controlSize(.small)
                    .help("Hide models identified as free in the selected catalog")
                }
                .font(.caption)
            }
            .padding(14)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if modelType.canRank {
                            cheapest(now: now)
                        } else {
                            modelList(now: now)
                        }
                        favourites(now: now)
                    } else {
                        modelList(now: now)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func cheapest(now: Date) -> some View {
        let priced = Catalog.ranked(
            tracker.saved.snapshots, gateways: filter.gateways.filter { tracker.failures[$0] == nil },
            mix: tracker.saved.mix, hideFree: tracker.saved.hideFree, now: now, type: modelType, limit: 10
        )
        return VStack(alignment: .leading, spacing: 6) {
            modelListHeading("Cheapest", count: priced.count,
                             detail: modelType == .embeddings ? "Est. cost / input" : "Est. cost / request")
            if priced.isEmpty {
                Text(tracker.refreshing ? "Fetching catalog prices…" : "No current prices for this filter.")
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 8)
            }
            ForEach(priced.prefix(modelLimit)) { item in
                row(id: item.id, name: item.quote.name,
                    subtitle: "\(item.gateway.rawValue) · \(ratesLabel(item.rates, type: modelType))",
                    price: dollars(item.rates.quote(modelType.tokenMix(tracker.saved.mix)), places: 10))
            }
        }
    }

    private func modelListHeading(_ title: String, count: Int, detail: String) -> some View {
        HStack {
            Text(title).font(.headline)
            if count > 5 {
                Button {
                    if showTopTen {
                        expandedTypes.remove(modelType)
                    } else {
                        expandedTypes.insert(modelType)
                    }
                } label: {
                    Label(showTopTen ? "Show top 5" : "Show top 10",
                          systemImage: showTopTen ? "chevron.up" : "chevron.down")
                        .font(.caption)
                }
                .controlSize(.small)
            }
            Spacer()
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func favourites(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Favourites").font(.headline)
            if tracker.saved.favourites.isEmpty {
                Text("Star a model to keep its prices here.")
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 4)
            }
            let matchingFavourites = tracker.saved.favourites.keys.filter { id in
                quotes(for: id).contains { $0.hasListedPrice(for: modelType) }
            }
            if !tracker.saved.favourites.isEmpty && matchingFavourites.isEmpty {
                Text("No favourites with published pricing for this type.").font(.callout).foregroundStyle(.secondary)
            }
            LazyVStack(spacing: 6) {
                ForEach(matchingFavourites.sorted {
                    let lhs = tracker.saved.favourites[$0] ?? $0
                    let rhs = tracker.saved.favourites[$1] ?? $1
                    if lhs == rhs { return $0 < $1 }
                    return lhs.localizedStandardCompare(rhs) == .orderedAscending
                }, id: \.self) { id in
                    row(id: id, name: modelName(id), subtitle: priceComparison(id, now: now))
                }
            }
        }
    }

    private func modelList(now: Date) -> some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let models = filter.gateways.flatMap { gateway in
            tracker.saved.snapshots[gateway]?.models.values.filter {
                $0.hasListedPrice(for: modelType) && (!tracker.saved.hideFree || !$0.isFree(for: modelType))
            } ?? []
        }
        let unique = Dictionary(models.map { ($0.modelID, $0) }, uniquingKeysWith: { first, _ in first })
        let matches = unique.values.filter {
            term.isEmpty || $0.name.localizedCaseInsensitiveContains(term) || $0.modelID.localizedCaseInsensitiveContains(term)
        }.sorted { $0.modelID < $1.modelID }
        let displayed = term.isEmpty ? matches.prefix(modelLimit) : matches[...]
        return VStack(alignment: .leading, spacing: 6) {
            if term.isEmpty {
                modelListHeading(modelType == .all ? "All models" : "\(modelType.label) models",
                                 count: matches.count, detail: "By model ID")
            } else {
                Text("Search results").font(.headline)
            }
            if matches.isEmpty {
                Text("No matching models with published pricing.").font(.callout).foregroundStyle(.secondary)
            }
            LazyVStack(spacing: 6) {
                ForEach(displayed, id: \.modelID) { model in
                    row(id: model.modelID, name: model.name, subtitle: priceComparison(model.modelID, now: now))
                }
            }
        }
    }

    private func row(id: String, name: String, subtitle: String, price: String? = nil) -> some View {
        let favourite = tracker.saved.favourites[id] != nil
        return HStack(spacing: 8) {
            Button {
                selection = id
            } label: {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(name).font(.callout.weight(.medium)).lineLimit(1)
                            discountBadge(for: id)
                        }
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if let price {
                        Text(price).font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.teal)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("View details for \(name)")

            CopyModelIDButton(modelID: id)

            Button {
                tracker.toggleFavourite(id: id, name: name)
            } label: {
                Image(systemName: favourite ? "star.fill" : "star")
                    .foregroundStyle(favourite ? Color.orange : Color.secondary)
                    .frame(width: 22, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help(favourite ? "Remove favourite" : "Add to favourites")
            .accessibilityLabel(favourite ? "Remove \(name) from favourites" : "Favourite \(name)")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
    }

    private func discountBadge(for id: String) -> some View {
        let openRouter = discountSnapshot(.openRouter, id: id)
        let nous = discountSnapshot(.nous, id: id)?.models[id]?.discountedTypes ?? []
        return DiscountBadge(
            tracker: tracker, modelID: id, openRouterDate: openRouter?.fetchedAt,
            nousDiscounted: modelType == .all ? !nous.isEmpty : nous.contains(modelType)
        )
    }

    private func discountSnapshot(_ gateway: Gateway, id: String) -> CatalogSnapshot? {
        guard filter.gateways.contains(gateway), tracker.failures[gateway] == nil,
              let snapshot = tracker.saved.snapshots[gateway],
              Date.now.timeIntervalSince(snapshot.fetchedAt) <= Catalog.maximumGap,
              snapshot.models[id]?.hasListedPrice(for: modelType) == true else { return nil }
        return snapshot
    }

    private func detail(_ id: String, now: Date) -> some View {
        let start = now.addingTimeInterval(-range.seconds)
        let type = tokenPriceType(for: id)
        let mix = type?.tokenMix(tracker.saved.mix) ?? tracker.saved.mix
        let points = chartPoints(id: id, start: start, end: now, mix: mix)
        return VStack(alignment: .leading, spacing: 13) {
            Button {
                selection = nil
            } label: {
                Label("All models", systemImage: "chevron.left").font(.callout)
            }
            .buttonStyle(.borderless)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(modelName(id)).font(.title3.bold()).lineLimit(2)
                    Text(id).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .textSelection(.enabled).lineLimit(1)
                }
                Spacer(minLength: 0)
                CopyModelIDButton(modelID: id)
            }

            HStack(spacing: 8) {
                ForEach(Gateway.allCases) { gateway in
                    priceCard(id: id, gateway: gateway, now: now, type: type)
                }
            }

            if let type {
                HStack {
                    Text("Price history").font(.headline)
                    Spacer()
                    Picker("History range", selection: $range) {
                        ForEach(HistoryRange.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 132)
                }
                Text(type == .embeddings ? "USD per \(mix.input.formatted()) input tokens" :
                    "USD per \(mix.input.formatted()) input + \(mix.output.formatted()) output tokens")
                    .font(.caption).foregroundStyle(.secondary)

                if points.isEmpty {
                    ContentUnavailableView("No prices in this range", systemImage: "chart.xyaxis.line")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Chart(points) { point in
                        LineMark(
                            x: .value("Time", point.date),
                            y: .value("Estimated USD", point.price),
                            series: .value("Observations", point.series)
                        )
                        .foregroundStyle(by: .value("Gateway", point.gateway.rawValue))
                        .interpolationMethod(.stepEnd)
                        if point.single {
                            PointMark(x: .value("Time", point.date), y: .value("Estimated USD", point.price))
                                .foregroundStyle(by: .value("Gateway", point.gateway.rawValue))
                        }
                    }
                    .chartForegroundStyleScale(
                        domain: Gateway.allCases.map(\.rawValue),
                        range: [Color.teal, Color.purple]
                    )
                    .chartXScale(domain: start...now)
                    .chartYAxis {
                        AxisMarks(position: .leading) { tick in
                            AxisGridLine()
                            AxisValueLabel {
                                if let amount = tick.as(Double.self) {
                                    Text(dollars(Decimal(amount), places: 10))
                                }
                            }
                        }
                    }
                    .accessibilityLabel("Historical estimated request price by gateway")
                    .padding(.bottom, 4)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(15)
    }

    private func priceCard(id: String, gateway: Gateway, now: Date, type: ModelType?) -> some View {
        let snapshot = tracker.saved.snapshots[gateway]
        let current = snapshot?.models[id].flatMap { $0.hasListedPrice(for: modelType) ? $0 : nil }
        let last = tracker.saved.history[gateway]?[id]?.last
        let stale = current?.rates == nil || tracker.failures[gateway] != nil ||
            snapshot.map { now.timeIntervalSince($0.fetchedAt) > Catalog.maximumGap } == true
        return VStack(alignment: .leading, spacing: 4) {
            Text(gateway.rawValue).font(.caption.weight(.semibold))
                .foregroundStyle(gateway == .openRouter ? Color.teal : Color.purple)
            if let type, let rates = current?.rates ?? last?.rates {
                Text(dollars(rates.quote(type.tokenMix(tracker.saved.mix)), places: 10))
                    .font(.callout.monospacedDigit().weight(.semibold))
                Text(ratesLabel(rates, type: type)).font(.caption2).foregroundStyle(.secondary)
                if stale {
                    Text("Last observed").font(.caption2).foregroundStyle(.secondary)
                }
            } else if current == nil {
                Text("No published price").font(.caption).foregroundStyle(.secondary)
            }
            if current != nil {
                Link(destination: gateway.listing(for: id)) {
                    Label("Published pricing", systemImage: "arrow.up.right")
                        .font(.caption)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 61, alignment: .topLeading)
        .padding(9)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }

    private struct ChartPoint: Identifiable {
        let gateway: Gateway
        let date: Date
        let seriesStart: Date
        let price: Double
        let single: Bool

        var series: String { "\(gateway.rawValue)/\(seriesStart.timeIntervalSinceReferenceDate)" }
        var id: String { "\(series)/\(date.timeIntervalSinceReferenceDate)" }
    }

    private func chartPoints(id: String, start: Date, end: Date, mix: TokenMix) -> [ChartPoint] {
        Gateway.allCases.flatMap { gateway in
            let runs = tracker.saved.history[gateway]?[id] ?? []
            return runs.enumerated().flatMap { index, run -> [ChartPoint] in
                let next = runs.indices.contains(index + 1) ? runs[index + 1] : nil
                let continues = next?.seriesStart == run.seriesStart
                let visibleThrough = continues ? (next?.start ?? run.end) : run.end
                let first = max(start, run.start)
                let last = min(end, run.end)
                guard visibleThrough >= start, first <= end,
                      next?.start != first || !continues else { return [] }

                let amount = NSDecimalNumber(decimal: run.rates.quote(mix)).doubleValue
                let dates = last > first ? [first, last] : [first]
                return dates.map { date in
                    ChartPoint(gateway: gateway, date: date, seriesStart: run.seriesStart,
                               price: amount, single: dates.count == 1 && !continues)
                }
            }
        }
    }

    private var mixEditor: some View {
        let inputCount = Int(input)
        let outputCount = modelType == .embeddings ? tracker.saved.mix.output : Int(output)
        let inputRange = modelType == .embeddings ? 1...10_000_000 : 0...10_000_000
        let valid = inputCount.map(inputRange.contains) == true &&
            outputCount.map { (0...10_000_000).contains($0) } == true &&
            (inputCount != 0 || outputCount != 0)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Tokens per request").font(.headline)
            TextField("Input tokens", text: $input)
            if modelType != .embeddings {
                TextField("Output tokens", text: $output)
            }
            HStack {
                Spacer()
                Button("Apply") {
                    guard let inputCount, let outputCount else { return }
                    tracker.setMix(TokenMix(input: inputCount, output: outputCount))
                    editingMix = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!valid)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(14)
        .frame(width: 235)
    }

    private func footer(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                ForEach(Gateway.allCases) { gateway in
                    let snapshot = tracker.saved.snapshots[gateway]
                    let failed = tracker.failures[gateway] != nil
                    let fresh = !failed && snapshot.map {
                        now.timeIntervalSince($0.fetchedAt) <= Catalog.maximumGap
                    } == true
                    let status: String = if fresh, let snapshot {
                        snapshot.fetchedAt.formatted(.dateTime.hour().minute())
                    } else if snapshot != nil {
                        "stale"
                    } else if failed {
                        "unavailable"
                    } else {
                        "waiting"
                    }
                    HStack(spacing: 4) {
                        Circle().fill(fresh ? Color.green : failed ? Color.orange : Color.secondary)
                            .frame(width: 5, height: 5)
                        Text("\(gateway.rawValue) \(status)")
                    }
                    .help(tracker.failures[gateway] ?? "Time of the last successful refresh")
                }
                Spacer()
                if modelType.canRank { Text("Rates per 1M tokens") }
            }
            if let issue = tracker.storageIssue {
                Text(issue).foregroundStyle(.orange)
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func modelName(_ id: String) -> String {
        quotes(for: id).first?.name
            ?? tracker.saved.favourites[id] ?? id
    }

    private func quotes(for id: String) -> [ModelQuote] {
        Gateway.allCases.compactMap { tracker.saved.snapshots[$0]?.models[id] }
    }

    private func tokenPriceType(for id: String) -> ModelType? {
        if modelType.canRank { return modelType }
        guard modelType == .all else { return nil }
        let listings = quotes(for: id)
        return [ModelType.text, .embeddings].first { type in
            listings.contains { $0.hasListedPrice(for: type) && $0.rates != nil }
        }
    }

    private func priceComparison(_ id: String, now: Date) -> String {
        let type = tokenPriceType(for: id)
        let prices = Gateway.allCases.compactMap { gateway -> String? in
            guard let snapshot = tracker.saved.snapshots[gateway],
                  let quote = snapshot.models[id], quote.hasListedPrice(for: modelType) else { return nil }
            let stale = tracker.failures[gateway] != nil ||
                now.timeIntervalSince(snapshot.fetchedAt) > Catalog.maximumGap
            let suffix = stale ? " (stale)" : ""
            if let type, quote.hasListedPrice(for: type), let rates = quote.rates {
                return "\(gateway.rawValue) \(dollars(rates.quote(type.tokenMix(tracker.saved.mix)), places: 10))\(suffix)"
            }
            return gateway.rawValue + suffix
        }
        return prices.isEmpty ? "No current listing" : prices.joined(separator: "  ·  ")
    }

    private func ratesLabel(_ rates: TokenRates, type: ModelType) -> String {
        let input = "\(dollars(rates.input, places: 6)) in"
        if type == .embeddings { return input }
        return "\(input) / \(dollars(rates.output, places: 6)) out"
    }

    private func dollars(_ amount: Decimal, places: Int) -> String {
        "$" + amount.formatted(.number.locale(Locale(identifier: "en_US")).precision(.fractionLength(2...places)))
    }
}

private struct DiscountBadge: View {
    let tracker: Tracker
    let modelID: String
    let openRouterDate: Date?
    let nousDiscounted: Bool
    @State private var openRouterDiscounted = false

    var body: some View {
        Group {
            if nousDiscounted || (openRouterDate != nil && openRouterDiscounted) {
                Text("Discounted").font(.caption2.weight(.semibold)).foregroundStyle(.teal)
                    .lineLimit(1).fixedSize()
            }
        }
        .task(id: openRouterDate) {
            guard openRouterDate != nil else {
                openRouterDiscounted = false
                return
            }
            let discounted = await tracker.openRouterDiscount(modelID)
            if !Task.isCancelled { openRouterDiscounted = discounted }
        }
    }
}

private struct CopyModelIDButton: View {
    let modelID: String
    @State private var copiedAt: Date?

    var body: some View {
        let copied = copiedAt != nil
        return Button {
            let clipboard = NSPasteboard.general
            clipboard.clearContents()
            if clipboard.setString(modelID, forType: .string) {
                copiedAt = .now
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "document.on.document")
                .foregroundStyle(copied ? Color.teal : Color.secondary)
                .frame(width: 22, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(copied ? "Copied \(modelID)" : "Copy \(modelID)")
        .accessibilityLabel(copied ? "Copied model ID \(modelID)" : "Copy model ID \(modelID)")
        .task(id: copiedAt) {
            guard copied else { return }
            do {
                try await Task.sleep(for: .seconds(2))
                copiedAt = nil
            } catch {
                return
            }
        }
    }
}
