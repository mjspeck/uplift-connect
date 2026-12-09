import Charts
import SwiftUI
import UpliftTracking

/// Sitting/standing hours per day over a chosen date range.
struct HistoryView: View {
    enum Range: Hashable, CaseIterable {
        case week, month, quarter, year, custom

        var title: String {
            switch self {
            case .week: "7 days"
            case .month: "30 days"
            case .quarter: "90 days"
            case .year: "1 year"
            case .custom: "Custom"
            }
        }

        var days: Int? {
            switch self {
            case .week: 7
            case .month: 30
            case .quarter: 90
            case .year: 365
            case .custom: nil
            }
        }
    }

    /// Longer spans are drawn as weekly bars so they stay readable.
    private static let maxDailyBars = 92

    let load: (Date, Date) throws -> [DailyUsage]

    @State private var range: Range = .week
    @State private var customStart = Calendar.current.date(byAdding: .day, value: -13, to: .now) ?? .now
    @State private var customEnd = Date.now
    @State private var usage: [DailyUsage] = []
    @State private var error: String?

    private var interval: (start: Date, end: Date) {
        guard let days = range.days else {
            return (min(customStart, customEnd), max(customStart, customEnd))
        }
        return (Calendar.current.date(byAdding: .day, value: 1 - days, to: .now) ?? .now, .now)
    }

    private var weekly: Bool { usage.count > Self.maxDailyBars }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            controls
            if let error {
                ContentUnavailableView("Couldn't read the height log", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                chart
                summary
            }
        }
        .padding(20)
        .frame(minWidth: 620, minHeight: 420)
        // Keyed on the inputs, not `interval`: preset ranges end at `.now`, which changes every render.
        .task(id: ReloadKey(range: range, customStart: customStart, customEnd: customEnd)) { reload() }
    }

    private struct ReloadKey: Hashable {
        var range: Range
        var customStart: Date
        var customEnd: Date
    }

    private var controls: some View {
        HStack {
            Picker("Range", selection: $range) {
                ForEach(Range.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer()
            if range == .custom {
                DatePicker("From", selection: $customStart, in: ...Date.now, displayedComponents: .date)
                DatePicker("To", selection: $customEnd, in: ...Date.now, displayedComponents: .date)
            }
            Button("Refresh", systemImage: "arrow.clockwise", action: reload)
                .labelStyle(.iconOnly)
        }
    }

    private var chart: some View {
        Chart {
            ForEach(usage) { day in
                BarMark(
                    x: .value("Day", day.day, unit: weekly ? .weekOfYear : .day),
                    y: .value("Hours", day.totals.sitting / 3600)
                )
                .foregroundStyle(by: .value("Posture", "Sitting"))
                BarMark(
                    x: .value("Day", day.day, unit: weekly ? .weekOfYear : .day),
                    y: .value("Hours", day.totals.standing / 3600)
                )
                .foregroundStyle(by: .value("Posture", "Standing"))
            }
        }
        .chartForegroundStyleScale(["Sitting": Color.blue, "Standing": Color.green])
        .chartYAxisLabel(weekly ? "Hours per week" : "Hours per day")
        .chartLegend(position: .top, alignment: .leading)
        .frame(minHeight: 260)
    }

    private var summary: some View {
        let sitting = usage.reduce(0) { $0 + $1.totals.sitting }
        let standing = usage.reduce(0) { $0 + $1.totals.standing }
        let tracked = sitting + standing
        let trackedDays = usage.filter { $0.totals.sitting + $0.totals.standing > 0 }.count
        return HStack(spacing: 28) {
            stat("Sitting", UsageTotals.durationString(sitting))
            stat("Standing", UsageTotals.durationString(standing))
            stat("Standing share", tracked > 0 ? (standing / tracked).formatted(.percent.precision(.fractionLength(0))) : "–")
            stat("Avg standing / tracked day", trackedDays > 0 ? UsageTotals.durationString(standing / Double(trackedDays)) : "–")
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.monospacedDigit())
        }
    }

    private func reload() {
        do {
            usage = try load(interval.start, interval.end)
            error = nil
        } catch {
            self.error = "\(error)"
        }
    }
}
