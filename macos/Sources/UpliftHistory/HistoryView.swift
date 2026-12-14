import Charts
import SwiftUI
import UpliftTracking

/// Sitting/standing time over a chosen range: hour by hour for today, per day (or per week for
/// long spans) otherwise; or, as a timeline, when each day you sat and stood.
public struct HistoryView: View {
    enum Range: Hashable, CaseIterable {
        case today, week, month, quarter, year, custom

        var title: String {
            switch self {
            case .today: "Today"
            case .week: "7 days"
            case .month: "30 days"
            case .quarter: "90 days"
            case .year: "1 year"
            case .custom: "Custom"
            }
        }

        var days: Int? {
            switch self {
            case .today: 1
            case .week: 7
            case .month: 30
            case .quarter: 90
            case .year: 365
            case .custom: nil
            }
        }
    }

    /// What the chart shows: time per hour, day, or week, or when each day you sat and stood.
    enum Style: String, CaseIterable {
        case totals, timeline

        var title: String { self == .totals ? "Totals" : "Timeline" }
    }

    /// How the chart groups time: hours for today, days for ranges, weeks for long spans.
    private enum Grouping {
        case hour, day, week

        var unit: Calendar.Component {
            switch self {
            case .hour: .hour
            case .day: .day
            case .week: .weekOfYear
            }
        }

        /// Seconds per chart unit: hours are charted in minutes, days and weeks in hours.
        var scale: Double { self == .hour ? 60 : 3600 }

        var axisLabel: String {
            switch self {
            case .hour: "Minutes per hour"
            case .day: "Hours per day"
            case .week: "Hours per week"
            }
        }
    }

    /// Longer spans are drawn as weekly bars so they stay readable.
    private static let maxDailyBars = 92
    /// Longer ranges are drawn as totals: a row per day would be too thin to read.
    private static let maxTimelineDays = 31
    /// Timeline spans are drawn at least this many seconds long, so a few seconds at a height still show.
    private static let minimumSpanSeconds: TimeInterval = 180

    let loadDays: (Date, Date) throws -> [UsageBucket]
    let loadHours: (Date) throws -> [UsageBucket]
    let loadTimeline: (Date, Date) throws -> [TimelineDay]
    let loadGoal: () throws -> StandingGoal?

    /// `loadDays` returns per-day buckets for a date range; `loadHours` returns per-hour
    /// buckets for one day; `loadTimeline` returns each day's spans for a date range;
    /// `loadGoal` returns the standing goal, if one is set.
    public init(
        loadDays: @escaping (Date, Date) throws -> [UsageBucket],
        loadHours: @escaping (Date) throws -> [UsageBucket],
        loadTimeline: @escaping (Date, Date) throws -> [TimelineDay],
        loadGoal: @escaping () throws -> StandingGoal?
    ) {
        self.loadDays = loadDays
        self.loadHours = loadHours
        self.loadTimeline = loadTimeline
        self.loadGoal = loadGoal
    }

    @State private var range: Range = .week
    @State private var customStart = Calendar.current.date(byAdding: .day, value: -13, to: .now) ?? .now
    @State private var customEnd = Date.now
    @State private var usage: [UsageBucket] = []
    @State private var timeline: [TimelineDay] = []
    @State private var goal: StandingGoal?
    @State private var hover: Hover?
    @State private var error: String?
    @AppStorage("historyStyle") private var style: Style = .totals

    private var interval: (start: Date, end: Date) {
        guard let days = range.days else {
            return (min(customStart, customEnd), max(customStart, customEnd))
        }
        return (Calendar.current.date(byAdding: .day, value: 1 - days, to: .now) ?? .now, .now)
    }

    /// Calendar days in the range, today included.
    private var dayCount: Int {
        if let days = range.days { return days }
        let calendar = Calendar.current
        let (start, end) = interval
        return (calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: end)).day ?? 0) + 1
    }

    private var showsTimeline: Bool { style == .timeline && dayCount <= Self.maxTimelineDays }

    private var grouping: Grouping {
        if range == .today { return .hour }
        return usage.count > Self.maxDailyBars ? .week : .day
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            controls
            if let error {
                ContentUnavailableView("Couldn't read the height log", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                if showsTimeline {
                    timelineChart
                } else {
                    chart
                    if style == .timeline {
                        Text("The timeline shows up to \(Self.maxTimelineDays) days, so this range shows totals.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                summary
            }
        }
        .padding(20)
        // Top-aligned: a timeline of a few rows is shorter than the window.
        .frame(minWidth: 620, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity, alignment: .top)
        // Keyed on the inputs, not `interval`: preset ranges end at `.now`, which changes every render.
        .task(id: ReloadKey(range: range, customStart: customStart, customEnd: customEnd, style: style)) { reload() }
    }

    private struct ReloadKey: Hashable {
        var range: Range
        var customStart: Date
        var customEnd: Date
        var style: Style
    }

    private var controls: some View {
        VStack(alignment: .leading) {
            HStack {
                Picker("Range", selection: $range) {
                    ForEach(Range.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Picker("View", selection: $style) {
                    ForEach(Style.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise", action: reload)
                    .labelStyle(.iconOnly)
            }
            if range == .custom {
                HStack {
                    DatePicker("From", selection: $customStart, in: ...Date.now, displayedComponents: .date)
                    DatePicker("To", selection: $customEnd, in: ...Date.now, displayedComponents: .date)
                }
                .fixedSize()
            }
        }
    }

    private var chart: some View {
        let grouping = grouping
        // Days are judged against the goal; hours and weeks aren't.
        let dailyGoal = grouping == .day ? goal : nil
        return Chart {
            ForEach(usage) { bucket in
                // Standing at the bottom, so it reads against the goal line.
                BarMark(
                    x: .value("Time", bucket.start, unit: grouping.unit),
                    y: .value("Amount", bucket.totals.standing / grouping.scale)
                )
                .foregroundStyle(by: .value("Posture", "Standing"))
                BarMark(
                    x: .value("Time", bucket.start, unit: grouping.unit),
                    y: .value("Amount", bucket.totals.sitting / grouping.scale)
                )
                .foregroundStyle(by: .value("Posture", "Sitting"))
                .annotation(position: .top, spacing: 2) {
                    if dailyGoal?.isMet(by: bucket.totals) == true {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                            .accessibilityLabel("Met the goal")
                    }
                }
            }
            if let target = dailyGoal?.dailyStanding {
                RuleMark(y: .value("Goal", target / grouping.scale))
                    .foregroundStyle(.green)
                    .lineStyle(Self.goalLineStyle)
            }
        }
        .chartForegroundStyleScale(["Sitting": Color.blue, "Standing": Color.green])
        .chartYAxisLabel(grouping.axisLabel)
        .chartLegend(position: .top, alignment: .leading) { legend(goal: dailyGoal) }
        .frame(minHeight: 260)
    }

    private static let goalLineStyle = StrokeStyle(lineWidth: 1, dash: [5, 3])

    /// Sitting and Standing, plus the goal line and the met mark when the chart shows them.
    private func legend(goal: StandingGoal?) -> some View {
        HStack(spacing: 16) {
            legendItem("Sitting") { Circle().fill(.blue).frame(width: 8, height: 8) }
            legendItem("Standing") { Circle().fill(.green).frame(width: 8, height: 8) }
            if let target = goal?.dailyStanding {
                legendItem("Goal: \(UsageTotals.durationString(target)) standing") {
                    Path { $0.addLines([CGPoint(x: 0, y: 1), CGPoint(x: 16, y: 1)]) }
                        .stroke(.green, style: Self.goalLineStyle)
                        .frame(width: 16, height: 2)
                }
            }
            if goal?.judgesDays == true {
                legendItem("Met the goal") {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
        }
        .font(.callout)
        // A Color, not the hierarchical `.secondary`, which the chart tints with its accent.
        .foregroundStyle(Color.secondary)
    }

    private func legendItem(_ title: String, @ViewBuilder symbol: () -> some View) -> some View {
        HStack(spacing: 5) {
            symbol()
            Text(title)
        }
    }

    private var summary: some View {
        let sitting = usage.reduce(0) { $0 + $1.totals.sitting }
        let standing = usage.reduce(0) { $0 + $1.totals.standing }
        let tracked = sitting + standing
        // Hourly buckets all belong to one day.
        let trackedDays = grouping == .hour
            ? (tracked > 0 ? 1 : 0)
            : usage.filter { $0.totals.sitting + $0.totals.standing > 0 }.count
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 28) {
                stat("Sitting", UsageTotals.durationString(sitting))
                stat("Standing", UsageTotals.durationString(standing))
                stat("Total Time at Desk", UsageTotals.durationString(tracked))
                stat("Standing share", tracked > 0 ? (standing / tracked).formatted(.percent.precision(.fractionLength(0))) : "–")
                stat("Avg standing / tracked day", trackedDays > 0 ? UsageTotals.durationString(standing / Double(trackedDays)) : "–")
            }
            if let goal {
                // A sitting limit alone drives the reminder and doesn't judge days.
                stat("Goal: \(goal.name)", goal.judgesDays ? goalProgress(goal) : "Not judged")
                    .help(goal.summary)
            }
        }
    }

    /// `Met` or `Behind` for today; `4 of 6 days` met for a range, leaving out today while it
    /// hasn't met the goal yet. Judged from the data the chart shows, so it agrees with the ✓ marks.
    private func goalProgress(_ goal: StandingGoal) -> String {
        let today = Calendar.current.startOfDay(for: .now)
        let days: [(start: Date, totals: UsageTotals)] =
            if showsTimeline {
                timeline.map { ($0.start, $0.totals()) }
            } else if grouping == .hour {
                [(today, UsageTotals(
                    sitting: usage.reduce(0) { $0 + $1.totals.sitting },
                    standing: usage.reduce(0) { $0 + $1.totals.standing }
                ))]
            } else {
                usage.map { ($0.start, $0.totals) }
            }
        if range == .today {
            return switch days.first.flatMap({ goal.isMet(by: $0.totals) }) {
            case true?: "Met"
            case false?: "Behind"
            case nil: "–"
            }
        }
        let judged = days.compactMap { day -> Bool? in
            let met = goal.isMet(by: day.totals)
            return met == false && day.start == today ? nil : met
        }
        return judged.isEmpty ? "–" : "\(judged.filter { $0 }.count) of \(judged.count) days"
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.monospacedDigit())
        }
    }

    private func reload() {
        do {
            usage = range == .today ? try loadHours(.now) : try loadDays(interval.start, interval.end)
            timeline = showsTimeline ? try loadTimeline(interval.start, interval.end) : []
            goal = try loadGoal()
            hover = nil
            error = nil
        } catch {
            self.error = "\(error)"
        }
    }

    // MARK: Timeline

    /// A day of the timeline with its axis label (unique within a year).
    private struct TimelineRow: Identifiable {
        var label: String
        var day: TimelineDay
        var id: Date { day.id }
    }

    /// The span under the pointer.
    private struct Hover {
        var label: String
        var span: TimelineSpan
        var location: CGPoint
    }

    /// Hours with a gridline and label on the timeline's axis.
    private static let hourTicks: [Double] = Array(stride(from: 0.0, through: 24.0, by: 3.0))

    private var timelineChart: some View {
        let rows: [TimelineRow] = timeline.map { day in
            let label = day.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
            return TimelineRow(label: goal?.isMet(by: day.totals()) == true ? "\(label) ✓" : label, day: day)
        }
        let labels: [String] = rows.map(\.label)
        let rowCount = CGFloat(rows.count)
        return Chart {
            ForEach(rows) { row in
                ForEach(row.day.spans) { span in
                    Self.mark(for: span, label: row.label)
                }
            }
        }
        .chartForegroundStyleScale(["Sitting": Color.blue, "Standing": Color.green])
        .chartXScale(domain: 0.0...24.0)
        .chartXAxis { Self.hourAxis }
        .chartYScale(domain: labels)
        .chartYAxis { Self.dayAxis(labels: labels) }
        .chartLegend(position: .top, alignment: .leading)
        .chartOverlay { proxy in hoverLayer(proxy: proxy, rows: rows) }
        // Today's single row stays a bar rather than a block filling the window.
        .frame(minHeight: min(260, rowCount * 24 + 60), maxHeight: rowCount * 48 + 60)
    }

    private static func mark(for span: TimelineSpan, label: String) -> some ChartContent {
        let start: Double = span.clockStart / 3600
        let end: Double = drawnClockEnd(of: span) / 3600
        return RectangleMark(
            xStart: .value("From", start),
            xEnd: .value("To", end),
            y: .value("Day", label),
            height: .ratio(0.7)
        )
        .foregroundStyle(by: .value("Posture", posture(of: span)))
    }

    private static var hourAxis: some AxisContent {
        AxisMarks(values: hourTicks) { value in
            AxisGridLine()
            AxisTick()
            AxisValueLabel(String(format: "%02d", Int(value.as(Double.self) ?? 0)))
        }
    }

    /// About 16 labels at most, so a month's rows stay legible.
    private static func dayAxis(labels: [String]) -> some AxisContent {
        let step = max(1, (labels.count + 15) / 16)
        let shown: [String] = stride(from: 0, to: labels.count, by: step).map { labels[$0] }
        return AxisMarks(preset: .extended, position: .leading, values: shown) { _ in
            AxisValueLabel()
        }
    }

    /// Tracks the span under the pointer and shows its start, end, duration, and height.
    private func hoverLayer(proxy: ChartProxy, rows: [TimelineRow]) -> some View {
        GeometryReader { geometry in
            let plot = proxy.plotFrame.map { geometry[$0] } ?? .zero
            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    guard case .active(let location) = phase,
                          let hour = proxy.value(atX: location.x - plot.minX, as: Double.self),
                          let label = proxy.value(atY: location.y - plot.minY, as: String.self),
                          let row = rows.first(where: { $0.label == label }),
                          // The last match: a repeated hour draws its second pass on top.
                          let span = row.day.spans.last(where: {
                              $0.clockStart <= hour * 3600 && hour * 3600 < Self.drawnClockEnd(of: $0)
                          })
                    else {
                        hover = nil
                        return
                    }
                    hover = Hover(label: label, span: span, location: location)
                }
            if let hover {
                Text(Self.describe(hover.span, on: hover.label))
                    .font(.callout.monospacedDigit())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                    .fixedSize()
                    // Kept inside the chart; the text is about 300 points wide.
                    .position(
                        x: min(max(hover.location.x, 160), max(160, geometry.size.width - 160)),
                        y: max(hover.location.y - 22, 12)
                    )
                    .allowsHitTesting(false)
            }
        }
    }

    /// Where a span's mark ends: at least `minimumSpanSeconds` after its start, so a span of a
    /// few seconds still shows, but not past midnight.
    private static func drawnClockEnd(of span: TimelineSpan) -> TimeInterval {
        min(max(span.clockEnd, span.clockStart + minimumSpanSeconds), 24 * 3600)
    }

    private static func posture(of span: TimelineSpan) -> String {
        span.heightIn >= UsageTotals.standingThreshold ? "Standing" : "Sitting"
    }

    /// e.g. `Tue, Dec 8 · 9:12 AM – 10:40 AM · 1h 28m · 41.4″ standing`
    private static func describe(_ span: TimelineSpan, on label: String) -> String {
        let times = "\(span.start.formatted(date: .omitted, time: .shortened)) – \(span.end.formatted(date: .omitted, time: .shortened))"
        let duration = UsageTotals.durationString(span.end.timeIntervalSince(span.start))
        let height = String(format: "%.1f″", span.heightIn)
        return "\(label) · \(times) · \(duration) · \(height) \(posture(of: span).lowercased())"
    }
}
