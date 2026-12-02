import AppIntents
import Foundation

/// Siri / Shortcuts intent to wake PocketPod and start a 5-second hands-free listening session.
@available(macOS 13.0, *)
struct WakeHarryIntent: AppIntent {
    static var title: LocalizedStringResource = "Wake Harry"
    static var description = IntentDescription("Brings Rockstar to the front and listens for a voice command.")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        AppDelegate.shared?.wakeAndPresentFront()
        VoiceController.shared?.startListening(autoStopAfter: 5.0)
        return .result()
    }
}

/// Siri / Shortcuts intent to play or search for music directly via PocketPod.
@available(macOS 13.0, *)
struct PlayMusicWithHarryIntent: AppIntent {
    static var title: LocalizedStringResource = "Play Music with Harry"
    static var description = IntentDescription("Plays a requested song or playlist using Rockstar.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Song or Command")
    var query: String

    @MainActor
    func perform() async throws -> some IntentResult {
        AppDelegate.shared?.wakeAndPresentFront()
        VoiceController.shared?.parseAndExecute("play \(query)")
        return .result()
    }
}

@available(macOS 13.0, *)
struct PocketPodShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: WakeHarryIntent(),
            phrases: [
                "Wake Harry in \(.applicationName)",
                "Hey Harry in \(.applicationName)"
            ],
            shortTitle: "Wake Harry",
            systemImageName: "mic.fill"
        )
        AppShortcut(
            intent: PlayMusicWithHarryIntent(),
            phrases: [
                "Play music with Harry in \(.applicationName)"
            ],
            shortTitle: "Play Music with Harry",
            systemImageName: "music.note"
        )
    }
}
