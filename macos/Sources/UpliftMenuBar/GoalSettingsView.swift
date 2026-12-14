import SwiftUI
import UpliftTracking

/// The Custom Standing Goal window: turn each target on or off and set its value.
struct GoalSettingsView: View {
    let save: (StandingGoal) -> Void
    let cancel: () -> Void
    /// The goal the window opened with; a target the user leaves alone keeps its exact value.
    private let original: StandingGoal?

    @State private var useStanding: Bool
    @State private var standingMinutes: Int
    @State private var useShare: Bool
    @State private var sharePercent: Int
    @State private var useLimit: Bool
    @State private var limitMinutes: Int

    /// Starts from `current`, or from the 1:3 preset's values when no goal is set.
    init(current: StandingGoal?, save: @escaping (StandingGoal) -> Void, cancel: @escaping () -> Void) {
        self.save = save
        self.cancel = cancel
        original = current
        let start = current ?? StandingGoal.presets.first { $0.id == "waterloo" }?.goal ?? StandingGoal()
        _useStanding = State(initialValue: start.dailyStanding != nil)
        _standingMinutes = State(initialValue: Int(((start.dailyStanding ?? 7200) / 60).rounded()))
        _useShare = State(initialValue: start.standingShare != nil)
        _sharePercent = State(initialValue: Int(((start.standingShare ?? 0.25) * 100).rounded()))
        _useLimit = State(initialValue: start.sittingLimit != nil)
        _limitMinutes = State(initialValue: Int(((start.sittingLimit ?? 2700) / 60).rounded()))
    }

    private var goal: StandingGoal {
        let goal = StandingGoal(
            dailyStanding: useStanding ? Self.minutes(standingMinutes, keeping: original?.dailyStanding) : nil,
            standingShare: useShare ? Self.share(sharePercent, keeping: original?.standingShare) : nil,
            sittingLimit: useLimit ? Self.minutes(limitMinutes, keeping: original?.sittingLimit) : nil
        )
        // Saving unchanged targets keeps the preset the goal came from.
        guard let original, original.dailyStanding == goal.dailyStanding,
              original.standingShare == goal.standingShare, original.sittingLimit == goal.sittingLimit
        else { return goal }
        return original
    }

    /// `minutes` in seconds, or `exact` when the stepper still shows its rounded value.
    private static func minutes(_ minutes: Int, keeping exact: TimeInterval?) -> TimeInterval {
        if let exact, Int((exact / 60).rounded()) == minutes { return exact }
        return Double(minutes) * 60
    }

    /// `percent` as a fraction, or `exact` when the stepper still shows its rounded value.
    private static func share(_ percent: Int, keeping exact: Double?) -> Double {
        if let exact, Int((exact * 100).rounded()) == percent { return exact }
        return Double(percent) / 100
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    Toggle("Standing time each day", isOn: $useStanding)
                    Stepper(value: $standingMinutes, in: 5...720, step: 5) {
                        Text(UsageTotals.durationString(Double(standingMinutes) * 60))
                    }
                    .disabled(!useStanding)
                }
                Section {
                    Toggle("Standing share of tracked time", isOn: $useShare)
                    Stepper(value: $sharePercent, in: 1...100) { Text("\(sharePercent)%") }
                        .disabled(!useShare)
                }
                Section {
                    Toggle("Longest sitting stretch", isOn: $useLimit)
                    Stepper(value: $limitMinutes, in: 5...240, step: 5) { Text("\(limitMinutes) min") }
                        .disabled(!useLimit)
                } footer: {
                    Text("A day meets the goal when it reaches the standing time and share. Past the sitting stretch, Remind Me to Stand Up sends a notification.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save(goal) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!goal.isValid)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 380)
    }
}
