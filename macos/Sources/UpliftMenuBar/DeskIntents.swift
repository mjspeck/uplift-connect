import AppIntents
import UpliftProtocol

// Shortcuts finds these types through Contents/Resources/Metadata.appintents, which build-app.sh
// generates; an app built any other way (`swift run`) has no intents. macOS doesn't support App
// Shortcuts, so Siri reaches the action only through a shortcut the user builds and names.

/// The keypad's four memory presets.
enum DeskPreset: Int, AppEnum {
    case preset1 = 1, preset2, preset3, preset4

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Preset"
    static let caseDisplayRepresentations: [DeskPreset: DisplayRepresentation] = [
        .preset1: DisplayRepresentation(title: "Preset 1", synonyms: ["Preset One"]),
        .preset2: DisplayRepresentation(title: "Preset 2", synonyms: ["Preset Two"]),
        .preset3: DisplayRepresentation(title: "Preset 3", synonyms: ["Preset Three"]),
        .preset4: DisplayRepresentation(title: "Preset 4", synonyms: ["Preset Four"]),
    ]

    var opcode: Opcode {
        switch self {
        case .preset1: .preset1
        case .preset2: .preset2
        case .preset3: .preset3
        case .preset4: .preset4
        }
    }
}

/// Moves the desk to a preset, like the menu's Preset items. Shortcuts launches the app when it isn't
/// running; the intent waits for the connection and fails with the reason if the command can't be sent.
/// If the system cancels the intent before the controller's last check ahead of the write, the preset
/// is withdrawn and the desk doesn't move; a later cancellation is too late, and the preset is sent.
struct MoveDeskToPresetIntent: AppIntent {
    static let title: LocalizedStringResource = "Move Desk to Preset"
    static let description = IntentDescription("Moves the desk to one of the keypad's memory presets.")

    @Parameter(title: "Preset", requestValueDialog: "Which preset?")
    var preset: DeskPreset

    @Dependency private var controller: DeskController

    static var parameterSummary: some ParameterSummary {
        Summary("Move desk to \(\.$preset)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await controller.performAndWait(preset.opcode)
        return .result(dialog: "Moving the desk to preset \(preset.rawValue).")
    }
}
