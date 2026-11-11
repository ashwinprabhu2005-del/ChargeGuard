import SwiftUI
import Charts
import ChargeGuardShared

/// Long-term battery health from the helper's daily log (health.csv): full-charge capacity
/// vs. design over the last year, and how fast cycles are being used.
struct DashboardHealthTrendCard: View {
    @Bindable var model: AppModel

    /// Shown once there are at least two days to compare.
    static func hasData(_ entries: [HealthLogEntry]) -> Bool { entries.count >= 2 }

    private var entries: [HealthLogEntry] {
        let cutoff = Calendar.current.date(byAdding: .month, value: -12, to: Date()) ?? .distantPast
        return model.healthHistory.filter { $0.date >= cutoff }
    }

    var body: some View {
        let points = entries
        CGCard {
            HStack(spacing: 8) {
                Image(systemName: "heart.text.square")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.pink)
                Text("Battery Health Trend").font(.body.weight(.semibold))
                Spacer(minLength: 8)
                Text(summary(points))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Chart(points, id: \.date) { entry in
                LineMark(x: .value("Day", entry.date, unit: .day),
                         y: .value("Health", entry.healthPercent))
                    .foregroundStyle(Color.pink)
                    .interpolationMethod(.monotone)
                AreaMark(x: .value("Day", entry.date, unit: .day),
                         yStart: .value("Base", yRange(points).lowerBound),
                         yEnd: .value("Health", entry.healthPercent))
                    .foregroundStyle(Color.pink.opacity(0.12))
                    .interpolationMethod(.monotone)
            }
            .chartYScale(domain: yRange(points))
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine()
                    AxisValueLabel { if let v = value.as(Double.self) { Text("\(Int(v))%") } }
                }
            }
            .frame(height: 110)
            .accessibilityLabel("Battery health over time")
            .accessibilityValue(summary(points))
            Text(cyclesNote(points))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A little headroom around the data; never a flat line.
    private func yRange(_ points: [HealthLogEntry]) -> ClosedRange<Double> {
        let values = points.map(\.healthPercent)
        let low = (values.min() ?? 90).rounded(.down) - 1
        let high = (values.max() ?? 100).rounded(.up) + 1
        return low...max(high, low + 4)
    }

    private func summary(_ points: [HealthLogEntry]) -> String {
        guard let first = points.first, let last = points.last else { return "" }
        let change = last.healthPercent - first.healthPercent
        let sign = change > 0.05 ? "+" : (change < -0.05 ? "−" : "±")
        return String(format: "%.1f%% now · %@%.1f since %@", last.healthPercent, sign, abs(change),
                      first.date.formatted(.dateTime.month(.abbreviated).year()))
    }

    private func cyclesNote(_ points: [HealthLogEntry]) -> String {
        guard let first = points.first, let last = points.last else { return "" }
        let days = max(last.date.timeIntervalSince(first.date) / 86_400, 1)
        let cycles = max(last.cycleCount - first.cycleCount, 0)
        let perMonth = Double(cycles) / days * 30.4
        let rate = days >= 14 ? String(format: " — about %.1f per month", perMonth) : ""
        return "\(cycles) charge cycles added over \(Int(days.rounded())) days\(rate). Recorded once a day by the helper."
    }
}
