import AppIntents

/// The Pause button on the Live Activity: works from the Lock Screen without unlocking or opening the app.
///
/// Compiled into the iPhone app, where the system runs it, and the widget extension, which only draws the
/// button. There's no Resume button on purpose: a stray touch on the Lock Screen must never start the belt.
struct PauseBeltIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Pause Walking Pad"
    static let isDiscoverable = false

    /// Set by the iPhone app: pauses the workout, here or on the Mac.
    @MainActor static var pause: (() async -> Void)?

    func perform() async throws -> some IntentResult {
        await Self.pause?()
        return .result()
    }
}
