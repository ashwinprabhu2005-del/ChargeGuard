import Foundation
import ChargeGuardShared

/// Time ranges offered by the dashboard history chart.
enum DashboardHistoryRange: Int, CaseIterable, Identifiable {
    case sixHours = 6
    case day = 24
    case week = 168

    var id: Int { rawValue }
    var hours: Int { rawValue }

    var title: String {
        switch self {
        case .sixHours: return "6h"
        case .day: return "24h"
        case .week: return "7d"
        }
    }

    /// X-axis tick dates on round boundaries (every hour / every 4 hours / midnight),
    /// skipping ticks too close to either edge where their labels would be clipped.
    func ticks(from start: Date, to end: Date, calendar: Calendar = .current) -> [Date] {
        guard end > start else { return [] }
        let margin = end.timeIntervalSince(start) * 0.07
        let first: Date?
        let component: Calendar.Component
        let step: Int
        switch self {
        case .sixHours, .day:
            component = .hour
            step = self == .sixHours ? 1 : 4
            // Next full hour whose hour-of-day is a multiple of `step`.
            var t = calendar.dateInterval(of: .hour, for: start)?.end
            while let d = t, calendar.component(.hour, from: d) % step != 0 {
                t = calendar.date(byAdding: .hour, value: 1, to: d)
            }
            first = t
        case .week:
            component = .day
            step = 1
            first = calendar.dateInterval(of: .day, for: start)?.end
        }
        var ticks: [Date] = []
        var t = first
        while let d = t, d <= end.addingTimeInterval(-margin) {
            if d >= start.addingTimeInterval(margin) { ticks.append(d) }
            t = calendar.date(byAdding: component, value: step, to: d)
        }
        return ticks
    }
}

/// Optional companion series drawn under the charge-level chart.
enum DashboardHistoryDetail: String, CaseIterable, Identifiable {
    case none, temperature, power
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return "Charge"
        case .temperature: return "Temperature"
        case .power: return "Power"
        }
    }
}

struct DashboardHistoryPoint: Identifiable, Equatable {
    let id: Int
    let time: Date
    let percent: Double
    let temperatureC: Double
    let batteryPowerW: Double
    let pluggedIn: Bool
    /// Consecutive points share a segment; a gap in recording starts a new one so the
    /// chart does not draw a misleading straight line across missing data.
    let segment: Int
}

struct DashboardPluggedRange: Identifiable, Equatable {
    let id: Int
    let start: Date
    let end: Date
}

/// Chart-ready view of the raw helper history for one time range: filtered to the
/// window, averaged into at most `maxPoints` buckets (7 days at one sample per 2 min
/// would be ~5000 points), split at recording gaps, plus the plugged-in spans.
struct DashboardHistorySeries {
    let start: Date
    let end: Date
    let points: [DashboardHistoryPoint]
    let pluggedRanges: [DashboardPluggedRange]

    init(samples: [HistorySample], hours: Int, now: Date = Date(), useHardwarePercent: Bool = false,
         maxPoints: Int = 360) {
        let span = TimeInterval(max(hours, 1)) * 3600
        let windowStart = now.addingTimeInterval(-span)
        start = windowStart
        end = now
        let window = samples
            .filter { $0.time >= windowStart && $0.time <= now }
            .sorted { $0.time < $1.time }

        let bucketSeconds = span / Double(max(maxPoints, 1))
        let points = Self.bucket(window, from: windowStart, bucketSeconds: bucketSeconds,
                                 gapSeconds: max(10 * 60, bucketSeconds * 2.5),
                                 useHardwarePercent: useHardwarePercent)
        self.points = points
        pluggedRanges = Self.pluggedRanges(points, minimumWidth: max(bucketSeconds, 120))
    }

    private static func bucket(_ samples: [HistorySample], from start: Date, bucketSeconds: TimeInterval,
                               gapSeconds: TimeInterval, useHardwarePercent: Bool) -> [DashboardHistoryPoint] {
        var result: [DashboardHistoryPoint] = []
        var group: [HistorySample] = []
        var groupKey = Int.min
        var segment = 0
        var lastTime: Date?

        func flush() {
            guard !group.isEmpty else { return }
            let n = Double(group.count)
            let time = Date(timeIntervalSince1970: group.map(\.time.timeIntervalSince1970).reduce(0, +) / n)
            if let lastTime, time.timeIntervalSince(lastTime) > gapSeconds { segment += 1 }
            let percent = group.map { useHardwarePercent ? $0.hardwarePercent : Double($0.percent) }.reduce(0, +) / n
            let plugged = group.filter(\.pluggedIn).count * 2 >= group.count
            result.append(DashboardHistoryPoint(
                id: result.count, time: time,
                percent: min(max(percent, 0), 100),
                temperatureC: group.map(\.temperatureC).reduce(0, +) / n,
                batteryPowerW: group.map(\.batteryPowerW).reduce(0, +) / n,
                pluggedIn: plugged, segment: segment))
            lastTime = time
            group.removeAll(keepingCapacity: true)
        }

        for sample in samples {
            let key = Int(sample.time.timeIntervalSince(start) / bucketSeconds)
            if key != groupKey { flush(); groupKey = key }
            group.append(sample)
        }
        flush()
        return result
    }

    /// Contiguous plugged-in spans. A span runs from its first plugged point up to the
    /// following point (so the shading covers the whole interval) and never crosses a
    /// recording gap. A lone plugged point gets one bucket of width so it stays visible.
    static func pluggedRanges(_ points: [DashboardHistoryPoint], minimumWidth: TimeInterval) -> [DashboardPluggedRange] {
        var spans: [(start: Date, end: Date)] = []
        var current: (start: Date, end: Date)?
        for (i, p) in points.enumerated() {
            let continuesSegment = i > 0 && points[i - 1].segment == p.segment
            if !continuesSegment, let open = current {
                spans.append(open)
                current = nil
            }
            if var open = current {
                open.end = p.time
                if p.pluggedIn { current = open } else { spans.append(open); current = nil }
            } else if p.pluggedIn {
                current = (p.time, p.time)
            }
        }
        if let open = current { spans.append(open) }
        return spans.enumerated().map { i, span in
            let end = span.end > span.start ? span.end : span.start.addingTimeInterval(minimumWidth)
            return DashboardPluggedRange(id: i, start: span.start, end: end)
        }
    }

    var isEmpty: Bool { points.isEmpty }

    /// Point closest in time to `date` (for the hover read-out).
    func nearest(to date: Date) -> DashboardHistoryPoint? {
        guard !points.isEmpty else { return nil }
        // Points are sorted by time: binary search the insertion index, then compare neighbours.
        var lo = 0, hi = points.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if points[mid].time < date { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0, abs(points[lo - 1].time.timeIntervalSince(date)) < abs(points[lo].time.timeIntervalSince(date)) {
            return points[lo - 1]
        }
        return points[lo]
    }

    /// Y domain for the temperature panel, padded and at least 4 °C tall. `include`
    /// lets a reference line (heat-protection limit) stay visible.
    func temperatureDomain(including extra: Double? = nil) -> ClosedRange<Double> {
        Self.niceDomain(points.map(\.temperatureC) + (extra.map { [$0] } ?? []), minimumSpan: 4, includeZero: false)
    }

    /// Y domain for the power panel; always includes 0 W so charge/discharge read
    /// against a baseline.
    func powerDomain() -> ClosedRange<Double> {
        Self.niceDomain(points.map(\.batteryPowerW), minimumSpan: 4, includeZero: true)
    }

    static func niceDomain(_ values: [Double], minimumSpan: Double, includeZero: Bool) -> ClosedRange<Double> {
        guard var lo = values.min(), var hi = values.max() else { return 0...minimumSpan }
        if includeZero { lo = min(lo, 0); hi = max(hi, 0) }
        if hi - lo < minimumSpan {
            let mid = (hi + lo) / 2
            lo = mid - minimumSpan / 2
            hi = mid + minimumSpan / 2
            if includeZero { lo = min(lo, 0); hi = max(hi, 0) }
        }
        let pad = (hi - lo) * 0.08
        return (lo - pad).rounded(.down)...(hi + pad).rounded(.up)
    }
}
