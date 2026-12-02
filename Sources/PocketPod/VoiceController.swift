import AppKit
import AVFoundation
import Carbon
import Foundation
import Speech

/// Human-first voice trigger modes.
enum VoiceTriggerMode: String, CaseIterable, Identifiable {
    case holdFn = "Hold Fn / 🌐 Key (default)"
    case holdF5 = "Hold F5 (Mac Mic Key)"
    case custom = "Set Custom Key..."

    var id: String { rawValue }

    var shortHint: String {
        switch self {
        case .holdFn: return "HOLD Fn/🌐"
        case .holdF5: return "HOLD F5"
        case .custom: return "HOLD KEY"
        }
    }
}

/// Handles configurable voice shortcuts, AEC mic capture, on-device speech recognition, and intent parsing.
@MainActor
final class VoiceController: ObservableObject {
    @Published var isListening: Bool = false
    @Published var audioLevel: Float = 0.0
    @Published var liveTranscript: String = ""
    @Published var errorMessage: String?
    @Published var isRecordingShortcut: Bool = false

    @Published var triggerMode: VoiceTriggerMode {
        didSet {
            UserDefaults.standard.set(triggerMode.rawValue, forKey: "voiceTriggerMode")
            configureCarbonHotKeyIfNeeded()
        }
    }

    @Published var customShortcutDisplay: String {
        didSet {
            UserDefaults.standard.set(customShortcutDisplay, forKey: "customShortcutDisplay")
        }
    }

    var customKeyCode: UInt32 {
        didSet {
            UserDefaults.standard.set(Int(customKeyCode), forKey: "customShortcutKeyCode")
            configureCarbonHotKeyIfNeeded()
        }
    }

    var customCarbonModifiers: UInt32 {
        didSet {
            UserDefaults.standard.set(Int(customCarbonModifiers), forKey: "customShortcutModifiers")
            configureCarbonHotKeyIfNeeded()
        }
    }

    var onListeningStateChanged: ((Bool) -> Void)?
    var onStartFocusMode: (() -> Void)?
    var onStopFocusMode: (() -> Void)?

    private let media: MediaBridge
    private let speechRecognizer: SFSpeechRecognizer?
    private var audioEngine: AVAudioEngine?

    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?

    // Inline 5-second shortcut capture monitors
    private var captureGlobalMonitor: Any?
    private var captureLocalMonitor: Any?
    private var captureTimeoutTask: Task<Void, Never>?

    private var didExecuteUtterance = false
    private var permissionsGranted = false
    private var stopWorkTask: Task<Void, Never>?
    private var isHandsFreeSession = false
    private var handsFreeTimeoutTask: Task<Void, Never>?
    private var handsFreeSettleTask: Task<Void, Never>?

    // Carbon HotKey
    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyHandlerRef: EventHandlerRef?
    private static weak var activeInstance: VoiceController?
    static weak var shared: VoiceController?
    private var handsFreeTimeoutSeconds: TimeInterval = 5.0

    private static let fnKeyCode: UInt16 = 63
    private static let escapeKeyCode: UInt16 = 53

    init(media: MediaBridge) {
        self.media = media
        let savedMode = UserDefaults.standard.string(forKey: "voiceTriggerMode") ?? ""
        self.triggerMode = VoiceTriggerMode(rawValue: savedMode) ?? .holdFn

        let savedCode = UserDefaults.standard.object(forKey: "customShortcutKeyCode") as? Int
        self.customKeyCode = UInt32(savedCode ?? kVK_Space)
        let savedMods = UserDefaults.standard.object(forKey: "customShortcutModifiers") as? Int
        self.customCarbonModifiers = UInt32(savedMods ?? optionKey)
        self.customShortcutDisplay = UserDefaults.standard.string(forKey: "customShortcutDisplay") ?? "Hold ⌥Space"

        self.speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-IN"))
            ?? SFSpeechRecognizer(locale: Locale.current)
            ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        Self.activeInstance = self
        Self.shared = self
        installMonitors()
        configureCarbonHotKeyIfNeeded()
        warmUpAtLaunch()
    }

    /// Pre-warms speech recognizer and requests Speech + Microphone permissions at launch while keeping audioEngine stopped.
    func warmUpAtLaunch() {
        Task { [weak self] in
            _ = await self?.ensurePermissions()
        }
    }

    deinit {
        if let globalFlagsMonitor { NSEvent.removeMonitor(globalFlagsMonitor) }
        if let localFlagsMonitor { NSEvent.removeMonitor(localFlagsMonitor) }
        if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        if let captureGlobalMonitor { NSEvent.removeMonitor(captureGlobalMonitor) }
        if let captureLocalMonitor { NSEvent.removeMonitor(captureLocalMonitor) }
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let hotKeyHandlerRef { RemoveEventHandler(hotKeyHandlerRef) }
    }

    func toggleListening() {
        if isListening {
            stopListeningAndExecute()
        } else {
            startListening()
        }
    }

    // MARK: - 5-Second Inline Custom Shortcut Capture

    func beginInlineShortcutCapture() {
        cancelInlineShortcutCapture()
        isRecordingShortcut = true
        media.showBanner("PRESS ANY KEY...")

        captureGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor in
                self?.handleCapturedKeyEvent(event)
            }
        }
        captureLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor in
                self?.handleCapturedKeyEvent(event)
            }
            return nil
        }

        captureTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled, let self, self.isRecordingShortcut else { return }
            self.cancelInlineShortcutCapture()
            self.media.showBanner("CAPTURE TIMEOUT")
        }
    }

    private func handleCapturedKeyEvent(_ event: NSEvent) {
        guard isRecordingShortcut else { return }
        if event.keyCode == Self.escapeKeyCode {
            cancelInlineShortcutCapture()
            media.showBanner("CANCELLED")
            return
        }

        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let display = Self.formatShortcutLabel(
            keyCode: event.keyCode,
            modifiers: mods,
            characters: event.charactersIgnoringModifiers
        )

        cancelInlineShortcutCapture()
        customKeyCode = UInt32(event.keyCode)
        customCarbonModifiers = Self.carbonModifiers(from: mods)
        customShortcutDisplay = display
        triggerMode = .custom
        media.showBanner(display.uppercased())
    }

    private func cancelInlineShortcutCapture() {
        isRecordingShortcut = false
        captureTimeoutTask?.cancel()
        captureTimeoutTask = nil
        if let captureGlobalMonitor {
            NSEvent.removeMonitor(captureGlobalMonitor)
            self.captureGlobalMonitor = nil
        }
        if let captureLocalMonitor {
            NSEvent.removeMonitor(captureLocalMonitor)
            self.captureLocalMonitor = nil
        }
    }

    private static func formatShortcutLabel(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        characters: String?
    ) -> String {
        var prefix = ""
        if modifiers.contains(.control) { prefix += "⌃" }
        if modifiers.contains(.option) { prefix += "⌥" }
        if modifiers.contains(.shift) { prefix += "⇧" }
        if modifiers.contains(.command) { prefix += "⌘" }

        let keyName: String
        switch keyCode {
        case 49: keyName = "Space"
        case 36: keyName = "Return"
        case 48: keyName = "Tab"
        case 96: keyName = "F5"
        case 97: keyName = "F6"
        case 98: keyName = "F7"
        case 100: keyName = "F8"
        case 101: keyName = "F9"
        case 109: keyName = "F10"
        case 103: keyName = "F11"
        case 111: keyName = "F12"
        default:
            let ch = (characters ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            keyName = ch.isEmpty ? "Key\(keyCode)" : ch
        }
        return "Hold \(prefix)\(keyName)"
    }

    // MARK: - Key & Carbon HotKey Monitoring

    private func installMonitors() {
        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            Task { @MainActor in
                self?.handleFlagsChanged(event)
            }
        }
        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            Task { @MainActor in
                self?.handleFlagsChanged(event)
            }
            return event
        }

        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor in
                self?.handleKeyDown(event)
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor in
                self?.handleKeyDown(event)
            }
            return event
        }
    }

    private func configureCarbonHotKeyIfNeeded() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let hotKeyHandlerRef {
            RemoveEventHandler(hotKeyHandlerRef)
            self.hotKeyHandlerRef = nil
        }

        let targetKeyCode: UInt32
        let targetMods: UInt32

        switch triggerMode {
        case .holdFn:
            return
        case .holdF5:
            targetKeyCode = UInt32(kVK_F5)
            targetMods = 0
        case .custom:
            targetKeyCode = customKeyCode
            targetMods = customCarbonModifiers
        }

        var eventSpecs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]

        let callback: EventHandlerUPP = { _, eventRef, _ in
            guard let eventRef else { return noErr }
            let kind = GetEventKind(eventRef)
            Task { @MainActor in
                guard let instance = VoiceController.activeInstance, !instance.isRecordingShortcut else {
                    return
                }
                if kind == UInt32(kEventHotKeyPressed) {
                    instance.startListening()
                } else if kind == UInt32(kEventHotKeyReleased) {
                    instance.stopListeningAndExecute()
                }
            }
            return noErr
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            2,
            &eventSpecs,
            nil,
            &hotKeyHandlerRef
        )

        let hotKeyID = EventHotKeyID(signature: 0x504F4456, id: 1) // 'PODV'
        RegisterEventHotKey(
            targetKeyCode,
            targetMods,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }

    private func handleKeyDown(_ event: NSEvent) {
        guard !isRecordingShortcut else { return }
        if event.keyCode == Self.escapeKeyCode && isListening {
            stopListeningAndExecute()
        }
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        guard !isRecordingShortcut, triggerMode == .holdFn else { return }

        let fnHeld = event.modifierFlags.contains(.function)
        if event.keyCode == Self.fnKeyCode {
            if fnHeld && !isListening {
                startListening()
            } else if !fnHeld && isListening {
                stopListeningAndExecute()
            }
        } else if isListening && !fnHeld {
            stopListeningAndExecute()
        }
    }

    private static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var carbon: UInt32 = 0
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        return carbon
    }

    // MARK: - Speech Capture + Auto-Ducking + Hardware AEC

    func startListening(autoStopAfter: TimeInterval? = nil) {
        guard !isListening else { return }
        if let autoStopAfter {
            isHandsFreeSession = true
            handsFreeTimeoutSeconds = autoStopAfter
        } else if !isHandsFreeSession {
            handsFreeTimeoutSeconds = 5.0
        }
        stopWorkTask?.cancel()
        didExecuteUtterance = false
        liveTranscript = ""
        errorMessage = nil
        audioLevel = 0

        // Duck music volume immediately when voice listening starts
        media.duckVolume()

        if permissionsGranted {
            beginAudioSession()
            return
        }

        Task { [weak self] in
            guard let self else { return }
            let permError = await self.ensurePermissions()
            if let permError {
                self.errorMessage = permError
                self.media.showBanner(permError)
                self.media.restoreVolume()
                return
            }
            self.beginAudioSession()
        }
    }

    func stopListeningAndExecute() {
        guard isListening else { return }
        isListening = false
        audioLevel = 0

        teardownAudioEngine()
        recognitionRequest?.endAudio()

        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        onListeningStateChanged?(false)

        stopWorkTask?.cancel()
        stopWorkTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard let self else { return }
            self.finalizeRecognition()
            self.media.restoreVolume()
        }
    }

    private func teardownAudioEngine() {
        if let engine = audioEngine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            engine.reset()
        }
        audioEngine = nil
    }

    private func beginAudioSession() {
        guard let speechRecognizer, speechRecognizer.isAvailable else {
            let msg = "SPEECH ERR: Unavailable"
            errorMessage = msg
            media.showBanner(msg)
            media.restoreVolume()
            return
        }

        recognitionTask?.cancel()
        recognitionTask = nil
        teardownAudioEngine()

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .confirmation
        request.contextualStrings = [
            "rewind", "go back", "skip", "next", "pause", "play",
            "louder", "quieter", "mute", "spotify", "youtube",
            "apple music", "30 seconds", "15 seconds"
        ]
        if speechRecognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        self.recognitionRequest = request

        // Re-initialize a fresh AVAudioEngine for each session (no voice-processing cap)
        let engine = AVAudioEngine()
        self.audioEngine = engine

        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0 && inputFormat.channelCount > 0 else {
            let msg = "MIC ERR: Invalid audio format"
            errorMessage = msg
            media.showBanner(msg)
            teardownAudioEngine()
            media.restoreVolume()
            return
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            request.append(buffer)
            let level = Self.computeRMSLevel(from: buffer)
            Task { @MainActor [weak self] in
                self?.audioLevel = level
            }
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            let msg = "MIC ERR: \(error.localizedDescription)"
            errorMessage = msg
            media.showBanner(msg)
            teardownAudioEngine()
            media.restoreVolume()
            return
        }

        isListening = true
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        onListeningStateChanged?(true)

        if isHandsFreeSession {
            handsFreeTimeoutTask?.cancel()
            let timeoutNanos = UInt64(max(1.0, handsFreeTimeoutSeconds) * 1_000_000_000)
            handsFreeTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNanos)
                guard !Task.isCancelled, let self, self.isListening else { return }
                self.stopListeningAndExecute()
            }
        }

        recognitionTask = speechRecognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    self.liveTranscript = text

                    if self.isHandsFreeSession && self.isListening && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.handsFreeSettleTask?.cancel()
                        if result.isFinal {
                            self.stopListeningAndExecute()
                        } else {
                            self.handsFreeSettleTask = Task { [weak self] in
                                try? await Task.sleep(nanoseconds: 850_000_000)
                                guard !Task.isCancelled, let self, self.isListening else { return }
                                self.stopListeningAndExecute()
                            }
                        }
                    } else if result.isFinal && !self.isListening {
                        self.finalizeRecognition()
                    }
                } else if let error {
                    if self.isListening {
                        self.errorMessage = "SPEECH ERR: \(error.localizedDescription)"
                    } else {
                        self.finalizeRecognition()
                    }
                }
            }
        }
    }

    private func finalizeRecognition() {
        guard !didExecuteUtterance else { return }
        didExecuteUtterance = true

        let transcript = liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil

        if !transcript.isEmpty {
            parseAndExecute(transcript)
        }
    }

    private func ensurePermissions() async -> String? {
        let micGranted: Bool
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            micGranted = true
        case .notDetermined:
            micGranted = await AVCaptureDevice.requestAccess(for: .audio)
        default:
            micGranted = false
        }
        guard micGranted else { return "NO MIC ACCESS" }

        let speechStatus = SFSpeechRecognizer.authorizationStatus()
        if speechStatus == .authorized {
            permissionsGranted = true
            return nil
        }
        if speechStatus == .notDetermined {
            let granted = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
            if granted {
                permissionsGranted = true
                return nil
            }
            return "NO SPEECH ACCESS"
        }
        return "NO SPEECH ACCESS"
    }

    private nonisolated static func computeRMSLevel(from buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData?[0] else { return 0 }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }

        var sum: Float = 0
        for i in 0..<count {
            let sample = channelData[i]
            sum += sample * sample
        }
        let rms = sqrt(sum / Float(count))
        return min(1.0, max(0.0, rms * 14.0))
    }

    // MARK: - Natural Human Phrase Intent Parser

    func parseAndExecute(_ rawTranscript: String) {
        let text = rawTranscript
            .lowercased()
            .replacingOccurrences(of: "[^a-z0-9\\s]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !text.isEmpty else { return }

        let target = extractTargetPlayer(from: text)

        if matches(text, pattern: #"\b(what did they say|repeat that|say that again|missed that)\b"#) {
            media.seek(by: -15, target: target)
            return
        }

        if matches(text, pattern: #"\b(restart|from the top|start over|beginning)\b"#) {
            media.seekToStart(target: target)
            return
        }

        if matches(text, pattern: #"\b(go back|rewind|skip back|jump back)\b"#) {
            let seconds = extractSeconds(from: text) ?? 30
            media.seek(by: -Double(seconds), target: target)
            return
        }

        if matches(text, pattern: #"\b(fast forward|skip ahead|go forward|forward|jump forward|ahead)\b"#) {
            let seconds = extractSeconds(from: text) ?? 30
            media.seek(by: Double(seconds), target: target)
            return
        }

        // Focus Mode / Pomodoro timer commands
        if matches(text, pattern: #"\b(stop focus|stop timer|cancel focus|cancel timer)\b"#) {
            onStopFocusMode?()
            return
        }
        if matches(text, pattern: #"\b(start focus mode|focus mode|25 minute timer|start timer|pomodoro)\b"#) {
            onStartFocusMode?()
            return
        }

        // Liked songs / Favorites / Loved songs
        if matches(text, pattern: #"\b(my liked songs|liked songs|favorites|favourites|loved songs)\b"#) {
            let (resolvedApp, preferYTMusic) = resolveAppForSearchOrPlaylist(from: text)
            media.playLikedSongs(on: resolvedApp, preferYTMusic: preferYTMusic)
            return
        }

        // Natural search: "play <query> [on <app>]" or "search [for] <query> [on <app>]"
        if let search = extractSearchQuery(rawTranscript: rawTranscript, normalized: text) {
            media.searchAndPlay(query: search.query, on: search.app, preferYTMusic: search.preferYTMusic)
            return
        }

        if matches(text, pattern: #"\b(pause|stop)\b"#) {
            media.setPlayback(playing: false, target: target)
            return
        }

        if matches(text, pattern: #"\b(play|resume|unpause|start)\b"#) {
            media.setPlayback(playing: true, target: target)
            return
        }

        if matches(text, pattern: #"\b(next|skip)\b"#) {
            media.nextTrack(target: target)
            return
        }

        if matches(text, pattern: #"\b(previous|prev|last song|last track)\b"#) {
            media.previousTrack(target: target)
            return
        }

        if let exactVolume = extractExactVolume(from: text) {
            media.setVolume(exactVolume, target: target)
            return
        }
        if matches(text, pattern: #"\b(mute|silence)\b"#) {
            media.setVolume(0, target: target)
            return
        }
        if matches(text, pattern: #"\b(max volume|full volume)\b"#) {
            media.setVolume(100, target: target)
            return
        }
        if matches(text, pattern: #"\b(louder|turn it up|volume up|turn volume up|increase volume)\b"#) {
            media.adjustVolume(by: 20, target: target)
            return
        }
        if matches(text, pattern: #"\b(quieter|softer|turn it down|volume down|turn volume down|lower volume|decrease volume)\b"#) {
            media.adjustVolume(by: -20, target: target)
            return
        }

        media.showBanner("?? \(rawTranscript.prefix(16).uppercased())")
    }

    private func resolveAppForSearchOrPlaylist(from normalizedText: String) -> (app: MediaPlayer, preferYTMusic: Bool) {
        if normalizedText.contains("spotify") {
            return (.spotify, false)
        }
        if normalizedText.contains("youtube music") || normalizedText.contains("yt music") {
            return (.youtube, true)
        }
        if normalizedText.contains("youtube") || normalizedText.contains("yt") || normalizedText.contains("safari") {
            return (.youtube, false)
        }
        if normalizedText.contains("apple music") || normalizedText.contains("on music") || normalizedText.contains("in music") {
            return (.music, false)
        }

        // Default to currently active player, preserving YT Music if active
        if media.activePlayer == .youtube {
            return (.youtube, media.isYouTubeMusicTabActive)
        }
        if media.activePlayer != .none {
            return (media.activePlayer, false)
        }
        if media.isYouTubeMusicTabActive {
            return (.youtube, true)
        }
        let spotifyRunning = NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == "com.spotify.client"
        }
        if spotifyRunning {
            return (.spotify, false)
        }
        return (.youtube, true)
    }

    private func extractSearchQuery(
        rawTranscript: String,
        normalized: String
    ) -> (query: String, app: MediaPlayer, preferYTMusic: Bool)? {
        let simpleResumeCommands: Set<String> = [
            "play", "play music", "play spotify", "play youtube", "play youtube music", "play apple music"
        ]
        if simpleResumeCommands.contains(normalized) {
            return nil
        }

        guard normalized.hasPrefix("play ") || normalized.hasPrefix("search ") else {
            return nil
        }

        var working = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip leading "play " or "search for " / "search "
        working = working.replacingOccurrences(
            of: #"^(?i)(?:play|search(?:\s+for)?)\s+"#,
            with: "",
            options: .regularExpression
        )

        let (app, preferYTMusic) = resolveAppForSearchOrPlaylist(from: normalized)

        // Strip trailing " on <app>" / " in <app>"
        working = working.replacingOccurrences(
            of: #"(?i)\s+(?:on|in)\s+(?:spotify|youtube\s+music|yt\s+music|youtube|yt|safari|apple\s+music|music)\s*$"#,
            with: "",
            options: .regularExpression
        )

        let cleanQuery = working.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanQuery.isEmpty else { return nil }
        return (cleanQuery, app, preferYTMusic)
    }

    private func extractTargetPlayer(from text: String) -> MediaPlayer? {
        if text.contains("spotify") { return .spotify }
        if text.contains("youtube") || text.contains("safari") { return .youtube }
        if text.contains("apple music") || text.contains("music") { return .music }
        return nil
    }

    private func extractExactVolume(from text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: #"\b(?:set )?volume(?: to)? (\d{1,3})\b"#),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text),
              let value = Int(text[range]) else {
            return nil
        }
        return max(0, min(100, value))
    }

    private func extractSeconds(from text: String) -> Int? {
        if let regex = try? NSRegularExpression(pattern: #"\b(\d+)\b"#),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let range = Range(match.range(at: 1), in: text),
           let value = Int(text[range]) {
            return text.contains("minute") ? value * 60 : value
        }

        let wordNumbers: [(String, Int)] = [
            ("five", 5),
            ("ten", 10),
            ("fifteen", 15),
            ("twenty", 20),
            ("thirty", 30),
            ("forty", 40),
            ("forty five", 45),
            ("fifty", 50),
            ("sixty", 60),
            ("a minute", 60),
            ("one minute", 60)
        ]
        for (word, val) in wordNumbers where text.contains(word) {
            return val
        }
        return nil
    }

    private func matches(_ text: String, pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
}
