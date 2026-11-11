import AppKit
import SwiftUI
import Charts
import ChargeGuardShared

/// Battery history: charge level over 6 h / 24 h / 7 d with the charge limit and the
/// plugged-in periods, plus an optional, time-aligned temperature or power panel.
///
/// Temperature and power get their own panel under the charge chart (sharing the time
/// axis and the hover cross-hair) instead of a second y-axis on the same plot, so each
/// series keeps an honest scale.
struct DashboardHistoryCard: View {
    @Bindable var model: AppModel
    @State private var range: DashboardHistoryRange = .day
    @State private var detail: DashboardHistoryDetail = .none
    @State private var isLoading = false

    /// The helper writes a sample every 2 minutes; refreshing at that pace keeps the
    /// chart current without polling more often than new data can appear.
    private let refreshInterval: Duration = .seconds(120)

    private var limit: Int? {
        model.isHelperReady && model.config.controlEnabled && model.config.hasLimit ? model.config.chargeLimit : nil
    }

    private var heatLimit: Double? {
        model.config.heatProtection ? model.config.maxTemperatureC : nil
    }

    var body: some View {
        let series = DashboardHistorySeries(samples: model.history, hours: range.hours,
                                            useHardwarePercent: model.prefs.showHardwarePercentage)
        CGCard {
            header
            if series.isEmpty {
                emptyState
            } else {
                DashboardHistoryCharts(series: series, range: range, detail: detail,
                                       limit: limit, heatLimit: heatLimit)
                    .opacity(isLoading ? 0.6 : 1)
                legend
            }
        }
        .task(id: range) {
            while !Task.isCancelled {
                isLoading = true
                await model.loadHistory(hours: range.hours)
                isLoading = false
                try? await Task.sleep(for: refreshInterval)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                title
                Spacer(minLength: 8)
                detailPicker
                rangePicker
            }
            VStack(alignment: .leading, spacing: 10) {
                title
                HStack(spacing: 12) {
                    detailPicker
                    Spacer(minLength: 8)
                    rangePicker
                }
            }
        }
    }

    private var title: some View {
        HStack(spacing: 8) {
            Image(systemName: "chart.xyaxis.line")
                .font(.body.weight(.semibold))
                .foregroundStyle(.tint)
                .frame(width: 22)
            Text("Battery History").font(.headline).accessibilityAddTraits(.isHeader)
            if isLoading {
                ProgressView().controlSize(.mini)
            }
        }
        .fixedSize()
    }

    /// Toggle chips: at most one companion panel; clicking the active chip removes it.
    private var detailPicker: some View {
        CGChoiceChips([DashboardHistoryDetail.temperature, .power],
                      selection: detail == .none ? nil : detail,
                      label: { $0.title }) { choice in
            detail = detail == choice ? .none : choice
        }
        .fixedSize()
        .help("Show temperature or battery power under the charge chart")
    }

    private var rangePicker: some View {
        Picker("Range", selection: $range) {
            ForEach(DashboardHistoryRange.allCases) { r in Text(r.title).tag(r) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    // MARK: Legend & empty state

    private var legend: some View {
        HStack(spacing: 16) {
            DashboardLegendItem(title: model.prefs.showHardwarePercentage ? "Charge (hardware %)" : "Charge level",
                                key: .line(DashboardHistoryCharts.chargeColor))
            if let limit { DashboardLegendItem(title: "Limit \(limit)%", key: .dashed(.secondary)) }
            DashboardLegendItem(title: "Plugged in", key: .area(DashboardHistoryCharts.pluggedColor))
            switch detail {
            case .none: EmptyView()
            case .temperature: DashboardLegendItem(title: "Temperature", key: .line(DashboardHistoryCharts.temperatureColor))
            case .power: DashboardLegendItem(title: "Battery power (+ charging)", key: .line(DashboardHistoryCharts.powerColor))
            }
            Spacer(minLength: 0)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "chart.line.uptrend.xyaxis")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.tertiary)
            Text("No history yet").font(.headline)
            Text(model.isHelperReady
                 ? "The helper records a sample every 2 minutes. Check back in a little while."
                 : "History is recorded by the background helper. Install it to start collecting data.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity, minHeight: 200)
    }
}

// MARK: - Charts

/// The chart panels. Owns the hover state so pointer movement only re-renders the
/// charts, not the whole card (and never re-buckets the series).
struct DashboardHistoryCharts: View {
    let series: DashboardHistorySeries
    let range: DashboardHistoryRange
    let detail: DashboardHistoryDetail
    let limit: Int?
    let heatLimit: Double?

    @State private var hoverDate: Date?

    static let chargeColor = Color.accentColor
    static let pluggedColor = Color.green
    static let temperatureColor = Color.orange
    static let powerColor = Color.teal
    /// Fixed y-label width so the plot areas of stacked panels line up exactly.
    static let axisLabelWidth: CGFloat = 38

    private var hovered: DashboardHistoryPoint? { hoverDate.flatMap { series.nearest(to: $0) } }

    /// Tooltip goes left of the cross-hair in the right half of the chart.
    private func tooltipOnLeading(_ point: DashboardHistoryPoint) -> Bool {
        let span = series.end.timeIntervalSince(series.start)
        return span > 0 && point.time.timeIntervalSince(series.start) > span / 2
    }

    var body: some View {
        VStack(spacing: 6) {
            chargeChart
                .frame(height: detail == .none ? 210 : 170)
            if detail != .none {
                detailChart
                    .frame(height: 96)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.smooth(duration: 0.25), value: detail)
    }

    // MARK: Charge level

    private var chargeChart: some View {
        Chart {
            ForEach(series.pluggedRanges) { r in
                RectangleMark(xStart: .value("Plugged from", r.start), xEnd: .value("Plugged until", r.end),
                              yStart: .value("Bottom", 0), yEnd: .value("Top", 100))
                    .foregroundStyle(Self.pluggedColor.opacity(0.08))
            }
            ForEach(series.points) { p in
                AreaMark(x: .value("Time", p.time),
                         yStart: .value("Base", 0),
                         yEnd: .value("Charge", p.percent),
                         series: .value("Segment", "area-\(p.segment)"))
                    .foregroundStyle(LinearGradient(colors: [Self.chargeColor.opacity(0.20), Self.chargeColor.opacity(0.0)],
                                                    startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Time", p.time), y: .value("Charge", p.percent),
                         series: .value("Segment", "line-\(p.segment)"))
                    .foregroundStyle(Self.chargeColor)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)
            }
            if let limit {
                RuleMark(y: .value("Limit", limit))
                    .foregroundStyle(Color.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            if let h = hovered {
                PointMark(x: .value("Time", h.time), y: .value("Charge", h.percent))
                    .symbolSize(70)
                    .foregroundStyle(Self.chargeColor)
                // Declared after the point so the tooltip draws above it; placed beside the
                // cross-hair on the side with more room, so it never hides the point.
                RuleMark(x: .value("Selected", h.time))
                    .foregroundStyle(Color.primary.opacity(0.35))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(position: tooltipOnLeading(h) ? .leading : .trailing, alignment: .top, spacing: 8,
                                overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        DashboardHistoryTooltip(point: h, range: range, detail: detail)
                    }
            }
        }
        .chartXScale(domain: series.start...series.end)
        .chartYScale(domain: 0...100)
        .chartYAxis {
            AxisMarks(position: .leading, values: [0, 25, 50, 75, 100]) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Color.primary.opacity(0.08))
                AxisValueLabel {
                    if let v = value.as(Int.self) {
                        Text("\(v)%").frame(width: Self.axisLabelWidth, alignment: .trailing)
                    }
                }
            }
        }
        .chartXAxis { xAxis(showLabels: detail == .none) }
        .chartOverlay { proxy in hoverLayer(proxy) }
        .accessibilityLabel("Charge level history, \(range.title)")
    }

    // MARK: Temperature / power panel

    @ViewBuilder private var detailChart: some View {
        switch detail {
        case .none: EmptyView()
        case .temperature: temperatureChart
        case .power: powerChart
        }
    }

    private var temperatureChart: some View {
        Chart {
            ForEach(series.points) { p in
                LineMark(x: .value("Time", p.time), y: .value("Temperature", p.temperatureC),
                         series: .value("Segment", "temp-\(p.segment)"))
                    .foregroundStyle(Self.temperatureColor)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)
            }
            if let heatLimit {
                RuleMark(y: .value("Heat limit", heatLimit))
                    .foregroundStyle(Color.red.opacity(0.7))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            hoverRule
        }
        .chartXScale(domain: series.start...series.end)
        .chartYScale(domain: series.temperatureDomain(including: heatLimit))
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Color.primary.opacity(0.08))
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(String(format: "%.0f°", v)).frame(width: Self.axisLabelWidth, alignment: .trailing)
                    }
                }
            }
        }
        .chartXAxis { xAxis(showLabels: true) }
        .chartOverlay { proxy in hoverLayer(proxy) }
        .accessibilityLabel("Battery temperature history")
    }

    private var powerChart: some View {
        Chart {
            ForEach(series.points) { p in
                AreaMark(x: .value("Time", p.time),
                         yStart: .value("Zero", 0),
                         yEnd: .value("Power", p.batteryPowerW),
                         series: .value("Segment", "parea-\(p.segment)"))
                    .foregroundStyle(Self.powerColor.opacity(0.12))
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Time", p.time), y: .value("Power", p.batteryPowerW),
                         series: .value("Segment", "power-\(p.segment)"))
                    .foregroundStyle(Self.powerColor)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)
            }
            RuleMark(y: .value("Zero", 0))
                .foregroundStyle(Color.primary.opacity(0.25))
                .lineStyle(StrokeStyle(lineWidth: 1))
            hoverRule
        }
        .chartXScale(domain: series.start...series.end)
        .chartYScale(domain: series.powerDomain())
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Color.primary.opacity(0.08))
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(String(format: "%+.0f W", v).replacingOccurrences(of: "+0 W", with: "0 W"))
                            .frame(width: Self.axisLabelWidth, alignment: .trailing)
                    }
                }
            }
        }
        .chartXAxis { xAxis(showLabels: true) }
        .chartOverlay { proxy in hoverLayer(proxy) }
        .accessibilityLabel("Battery power history")
    }

    @ChartContentBuilder private var hoverRule: some ChartContent {
        if let h = hovered {
            RuleMark(x: .value("Selected", h.time))
                .foregroundStyle(Color.primary.opacity(0.35))
                .lineStyle(StrokeStyle(lineWidth: 1))
        }
    }

    // MARK: Shared axis + hover

    private func xAxis(showLabels: Bool) -> some AxisContent {
        AxisMarks(values: range.ticks(from: series.start, to: series.end)) { _ in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Color.primary.opacity(0.06))
            AxisValueLabel(format: xFormat)
                .foregroundStyle(showLabels ? Color.secondary : Color.clear)
        }
    }

    private var xFormat: Date.FormatStyle {
        switch range {
        case .sixHours, .day: return .dateTime.hour()
        case .week: return .dateTime.weekday(.abbreviated)
        }
    }

    /// Transparent layer that maps the pointer to a time and publishes it, so every
    /// panel shows the same cross-hair. Hover (not click) is the natural macOS gesture.
    private func hoverLayer(_ proxy: ChartProxy) -> some View {
        GeometryReader { geo in
            Rectangle()
                .fill(Color.clear)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        guard let frame = proxy.plotFrame else { return }
                        let x = location.x - geo[frame].origin.x
                        hoverDate = proxy.value(atX: x, as: Date.self)
                    case .ended:
                        hoverDate = nil
                    }
                }
        }
    }
}

// MARK: - Tooltip & legend

/// Hover read-out listing every series at the pointer's time.
struct DashboardHistoryTooltip: View {
    let point: DashboardHistoryPoint
    let range: DashboardHistoryRange
    let detail: DashboardHistoryDetail

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(point.time, format: range == .week
                 ? .dateTime.weekday(.abbreviated).hour().minute()
                 : .dateTime.hour().minute())
                .font(.caption)
                .foregroundStyle(.secondary)
            row(color: DashboardHistoryCharts.chargeColor, value: String(format: "%.0f%%", point.percent), label: "Charge")
            row(color: DashboardHistoryCharts.temperatureColor, value: DashboardFormat.temperature(point.temperatureC),
                label: "Temp.")
            row(color: DashboardHistoryCharts.powerColor, value: DashboardFormat.watts(point.batteryPowerW, signed: true),
                label: "Battery")
            Text(point.pluggedIn ? "Plugged in" : "On battery")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        // Opaque so chart lines never show through the numbers.
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        )
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        .fixedSize()
    }

    private func row(color: Color, value: String, label: String) -> some View {
        HStack(spacing: 6) {
            Capsule().fill(color).frame(width: 10, height: 2.5)
            Text(value).font(.callout.weight(.semibold)).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct DashboardLegendItem: View {
    enum Key { case line(Color), dashed(Color), area(Color) }
    let title: String
    let key: Key

    var body: some View {
        HStack(spacing: 6) {
            keyView.frame(width: 16, height: 10)
            Text(title)
        }
    }

    @ViewBuilder private var keyView: some View {
        switch key {
        case .line(let c):
            Capsule().fill(c).frame(height: 2.5)
        case .dashed(let c):
            Path { p in
                p.move(to: CGPoint(x: 0, y: 5))
                p.addLine(to: CGPoint(x: 16, y: 5))
            }
            .stroke(c, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
        case .area(let c):
            RoundedRectangle(cornerRadius: 2).fill(c.opacity(0.22))
        }
    }
}
