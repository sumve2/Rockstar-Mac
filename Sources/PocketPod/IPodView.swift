import AppKit
import AVFoundation
import SwiftUI

/// Retro iPod LCD menu navigation states.
enum PodMenuScreen {
    case nowPlaying
    case rootMenu
    case ambientSubmenu
    case upNextQueue
    case coverFlow
}

/// 3-stage Now Playing LCD layout.
enum LCDStage {
    case classic
    case albumStage
    case lyricsStage

    func next() -> LCDStage {
        switch self {
        case .classic: return .albumStage
        case .albumStage: return .lyricsStage
        case .lyricsStage: return .classic
        }
    }
}

/// Authentic Apple-inspired classic iPod chassis finishes.
enum PodColorway: String, CaseIterable, Identifiable {
    case classicWhite = "Classic White"
    case anodizedSilver = "Anodized Silver"
    case u2BlackRed = "U2 Black & Red"
    case spaceBlack = "Space Black"
    case productRed = "Product(RED)"

    var id: String { rawValue }

    var bodyGradient: [Color] {
        switch self {
        case .classicWhite:
            return [Color(hex: 0xFAFAFC), Color(hex: 0xE6E7EC)]
        case .anodizedSilver:
            return [Color(hex: 0xE6E8EB), Color(hex: 0xC2C5CA)]
        case .u2BlackRed:
            return [Color(hex: 0x242426), Color(hex: 0x131315)]
        case .spaceBlack:
            return [Color(hex: 0x323438), Color(hex: 0x1C1D20)]
        case .productRed:
            return [Color(hex: 0xD4262E), Color(hex: 0x9E141B)]
        }
    }

    var bodyBorder: Color {
        switch self {
        case .classicWhite: return Color(hex: 0xD0D2D8)
        case .anodizedSilver: return Color(hex: 0xA8ACB3)
        case .u2BlackRed: return Color(hex: 0x3A3A3F)
        case .spaceBlack: return Color(hex: 0x45484E)
        case .productRed: return Color(hex: 0x7E1016)
        }
    }

    var wheelFill: Color {
        switch self {
        case .classicWhite: return Color(hex: 0xE5E7EB)
        case .anodizedSilver: return Color(hex: 0xF8F9FA)
        case .u2BlackRed: return Color(hex: 0xB81D24)
        case .spaceBlack: return Color(hex: 0x2A2C30)
        case .productRed: return Color(hex: 0xF8F9FA)
        }
    }

    var wheelBorder: Color {
        switch self {
        case .classicWhite: return Color(hex: 0xCDD0D6)
        case .anodizedSilver: return Color(hex: 0xB8BCC2)
        case .u2BlackRed: return Color(hex: 0x7A1015)
        case .spaceBlack: return Color(hex: 0x42454B)
        case .productRed: return Color(hex: 0x8F151C)
        }
    }

    var wheelLabelColor: Color {
        switch self {
        case .classicWhite: return Color(hex: 0x6E727A)
        case .anodizedSilver: return Color(hex: 0x6A6E75)
        case .u2BlackRed: return Color(hex: 0xF4EAEA)
        case .spaceBlack: return Color(hex: 0xD4D7DD)
        case .productRed: return Color(hex: 0x8C171E)
        }
    }

    var centerButtonGradient: [Color] {
        switch self {
        case .classicWhite:
            return [Color(hex: 0xFFFFFF), Color(hex: 0xE2E4EA)]
        case .anodizedSilver:
            return [Color(hex: 0xD5D8DD), Color(hex: 0xECEEF1)]
        case .u2BlackRed:
            return [Color(hex: 0x1E1E21), Color(hex: 0x2C2C30)]
        case .spaceBlack:
            return [Color(hex: 0x24262A), Color(hex: 0x35383E)]
        case .productRed:
            return [Color(hex: 0xC62028), Color(hex: 0xDF353D)]
        }
    }

    func next() -> PodColorway {
        let all = PodColorway.allCases
        guard let idx = all.firstIndex(of: self) else { return .anodizedSilver }
        return all[(idx + 1) % all.count]
    }
}

/// Computes angular velocity and decaying rotational inertia for Click Wheel thumb spins.
@MainActor
final class RotaryMomentumController: ObservableObject {
    private var lastAngle: Double?
    private var lastTimestamp: Date?
    private var startLocation: CGPoint?
    private var isSpinning: Bool = false
    private var angularVelocity: Double = 0
    private var accumulatedRadians: Double = 0
    private var inertiaTimer: Timer?
    private let radiansPerTick: Double = 0.28

    var isDragging: Bool { startLocation != nil }

    func dragChanged(
        location: CGPoint,
        startLocation initialPoint: CGPoint,
        center: CGPoint,
        onAngleDelta: ((Double) -> Void)? = nil,
        onTick: @escaping (Int) -> Void
    ) {
        inertiaTimer?.invalidate()
        inertiaTimer = nil

        if startLocation == nil {
            startLocation = initialPoint
            isSpinning = false
            lastAngle = nil
            lastTimestamp = nil
            accumulatedRadians = 0
            angularVelocity = 0
        }

        let travel = hypot(location.x - initialPoint.x, location.y - initialPoint.y)
        if !isSpinning {
            guard travel >= 8.0 else { return }
            isSpinning = true
        }

        let dx = Double(location.x - center.x)
        let dy = Double(location.y - center.y)
        let angle = atan2(dy, dx)
        let now = Date()

        if let prevAngle = lastAngle, let prevTime = lastTimestamp {
            var dTheta = angle - prevAngle
            if dTheta > .pi { dTheta -= 2 * .pi }
            if dTheta < -.pi { dTheta += 2 * .pi }

            let dt = max(0.004, now.timeIntervalSince(prevTime))
            angularVelocity = dTheta / dt
            accumulatedRadians += dTheta
            onAngleDelta?(dTheta)

            while abs(accumulatedRadians) >= radiansPerTick {
                let step = accumulatedRadians > 0 ? 1 : -1
                accumulatedRadians -= Double(step) * radiansPerTick
                onTick(step)
            }
        }

        lastAngle = angle
        lastTimestamp = now
    }

    func dragEnded(
        endLocation: CGPoint,
        onTap: (CGPoint) -> Void,
        onAngleDelta: ((Double) -> Void)? = nil,
        onEnded: (() -> Void)? = nil,
        onTick: @escaping (Int) -> Void
    ) {
        let capturedStart = startLocation ?? endLocation
        let wasSpin = isSpinning
        let travel = hypot(endLocation.x - capturedStart.x, endLocation.y - capturedStart.y)

        startLocation = nil
        isSpinning = false
        lastAngle = nil
        lastTimestamp = nil

        if !wasSpin && travel < 8.0 {
            angularVelocity = 0
            accumulatedRadians = 0
            onTap(capturedStart)
            return
        }

        if onAngleDelta != nil {
            angularVelocity = 0
            onEnded?()
            return
        }

        guard abs(angularVelocity) > 1.2 else {
            angularVelocity = 0
            onEnded?()
            return
        }

        inertiaTimer?.invalidate()
        let frameDt = 1.0 / 60.0
        inertiaTimer = Timer.scheduledTimer(withTimeInterval: frameDt, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self else {
                    timer.invalidate()
                    return
                }
                self.accumulatedRadians += self.angularVelocity * frameDt
                while abs(self.accumulatedRadians) >= self.radiansPerTick {
                    let step = self.accumulatedRadians > 0 ? 1 : -1
                    self.accumulatedRadians -= Double(step) * self.radiansPerTick
                    onTick(step)
                }

                self.angularVelocity *= 0.91
                if abs(self.angularVelocity) < 0.35 {
                    self.angularVelocity = 0
                    self.accumulatedRadians = 0
                    timer.invalidate()
                    self.inertiaTimer = nil
                }
            }
        }
    }
}

@MainActor
final class HoldButtonController: ObservableObject {
    @Published var isPressed = false
    private let holdDelayNanoseconds: UInt64
    private var holdTask: Task<Void, Never>?
    private var didTriggerHold = false

    init(holdDelayNanoseconds: UInt64 = 360_000_000) {
        self.holdDelayNanoseconds = holdDelayNanoseconds
    }

    func pressBegan(onHold: @escaping () -> Void) {
        guard !isPressed else { return }
        isPressed = true
        didTriggerHold = false
        holdTask?.cancel()
        let delay = holdDelayNanoseconds
        holdTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, let self else { return }
            self.didTriggerHold = true
            onHold()
        }
    }

    func pressEnded(onTap: () -> Void, onHoldRelease: (() -> Void)? = nil) {
        isPressed = false
        holdTask?.cancel()
        if didTriggerHold {
            onHoldRelease?()
        } else {
            onTap()
        }
    }
}

/// Synthesizes and plays crisp, low-latency classic iPod clicker and chime sounds.
@MainActor
final class ClickSoundPlayer {
    static let shared = ClickSoundPlayer()

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private var clickBuffer: AVAudioPCMBuffer?
    private var wakeClickBuffer: AVAudioPCMBuffer?
    private var startCueBuffer: AVAudioPCMBuffer?
    private var stopCueBuffer: AVAudioPCMBuffer?
    private var focusChimeBuffer: AVAudioPCMBuffer?

    private init() {
        setupAudio()
    }

    func playClick(muted: Bool) {
        guard !muted, let buffer = clickBuffer else { return }
        schedule(buffer)
    }

    func playWakeClick(muted: Bool) {
        guard !muted, let buffer = wakeClickBuffer else { return }
        schedule(buffer)
    }

    func playVoiceCue(isStart: Bool, muted: Bool) {
        guard !muted else { return }
        if let buffer = isStart ? startCueBuffer : stopCueBuffer {
            schedule(buffer)
        }
    }

    func playFocusChime(muted: Bool) {
        guard !muted, let buffer = focusChimeBuffer else { return }
        schedule(buffer)
    }

    private func schedule(_ buffer: AVAudioPCMBuffer) {
        if !engine.isRunning {
            try? engine.start()
        }
        playerNode.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
        if !playerNode.isPlaying {
            playerNode.play()
        }
    }

    private func setupAudio() {
        let sampleRate: Double = 44_100
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            return
        }

        let frameCount = AVAudioFrameCount(sampleRate * 0.012)
        if let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) {
            buffer.frameLength = frameCount
            if let samples = buffer.floatChannelData?[0] {
                for i in 0..<Int(frameCount) {
                    let t = Double(i) / sampleRate
                    let env = exp(-t * 680.0)
                    let tone = sin(2.0 * .pi * 3100.0 * t) * 0.65 + sin(2.0 * .pi * 1450.0 * t) * 0.35
                    let transient = i < 12 ? (1.0 - Double(i) / 12.0) * 0.45 : 0.0
                    samples[i] = Float((tone * env + transient) * 0.28)
                }
            }
            clickBuffer = buffer
        }

        startCueBuffer = makeBeepBuffer(format: format, sampleRate: sampleRate, freq: 1320.0, duration: 0.035)
        stopCueBuffer = makeBeepBuffer(format: format, sampleRate: sampleRate, freq: 880.0, duration: 0.035)
        focusChimeBuffer = makeFocusChimeBuffer(format: format, sampleRate: sampleRate)

        // Subtle 20ms soft mechanical wake click
        let wakeFrames = AVAudioFrameCount(sampleRate * 0.020)
        if let wBuf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: wakeFrames) {
            wBuf.frameLength = wakeFrames
            if let samples = wBuf.floatChannelData?[0] {
                for i in 0..<Int(wakeFrames) {
                    let t = Double(i) / sampleRate
                    let env = exp(-t * 240.0)
                    let tone = sin(2.0 * .pi * 1850.0 * t) * 0.6 + sin(2.0 * .pi * 920.0 * t) * 0.4
                    samples[i] = Float(tone * env * 0.18)
                }
            }
            wakeClickBuffer = wBuf
        }

        engine.attach(playerNode)
        engine.connect(playerNode, to: engine.mainMixerNode, format: format)
        engine.prepare()
        try? engine.start()
    }

    private func makeBeepBuffer(
        format: AVAudioFormat,
        sampleRate: Double,
        freq: Double,
        duration: Double
    ) -> AVAudioPCMBuffer? {
        let frameCount = AVAudioFrameCount(sampleRate * duration)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else { return nil }
        buffer.frameLength = frameCount
        if let samples = buffer.floatChannelData?[0] {
            for i in 0..<Int(frameCount) {
                let t = Double(i) / sampleRate
                let env = exp(-t * 95.0)
                let tone = sin(2.0 * .pi * freq * t)
                samples[i] = Float(tone * env * 0.22)
            }
        }
        return buffer
    }

    private func makeFocusChimeBuffer(format: AVAudioFormat, sampleRate: Double) -> AVAudioPCMBuffer? {
        let duration = 0.45
        let frameCount = AVAudioFrameCount(sampleRate * duration)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else { return nil }
        buffer.frameLength = frameCount
        if let samples = buffer.floatChannelData?[0] {
            let split = Int(sampleRate * 0.16)
            for i in 0..<Int(frameCount) {
                let t = Double(i) / sampleRate
                if i < split {
                    let env = exp(-t * 14.0)
                    samples[i] = Float(sin(2.0 * .pi * 1046.5 * t) * env * 0.25)
                } else {
                    let t2 = Double(i - split) / sampleRate
                    let env = exp(-t2 * 9.0)
                    samples[i] = Float(sin(2.0 * .pi * 1318.5 * t2) * env * 0.28)
                }
            }
        }
        return buffer
    }
}

/// Shared UI preferences, LCD state, docking state, and Focus Mode timer for PocketPod.
@MainActor
final class PodSettings: ObservableObject {
    @Published var colorway: PodColorway {
        didSet {
            UserDefaults.standard.set(colorway.rawValue, forKey: "pocketpod.colorway")
        }
    }
    @Published var isSoundMuted: Bool {
        didSet {
            UserDefaults.standard.set(isSoundMuted, forKey: "pocketpod.soundMuted")
        }
    }
    @Published var seekMode: Bool = false
    @Published var lcdStage: LCDStage = .classic

    @Published var menuScreen: PodMenuScreen = .nowPlaying
    @Published var selectedMenuIndex: Int = 0
    @Published var coverFlowIndex: Int = 0
    @Published var coverFlowOffset: CGFloat = 0
    var coverFlowDragStartOffset: CGFloat? = nil
    @Published var isScrubHovering: Bool = false
    @Published var isScrubDragging: Bool = false
    @Published var scrubDragProgress: Double? = nil
    @Published var showVolumeBar: Bool = false
    private var coverFlowSnapTask: Task<Void, Never>?
    private var volumeBarTask: Task<Void, Never>?

    func showVolumeBarTemporarily() {
        showVolumeBar = true
        volumeBarTask?.cancel()
        volumeBarTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                self.showVolumeBar = false
            }
        }
    }

    func stepCoverFlow(by delta: CGFloat, count: Int) {
        guard count > 0 else { return }
        let maxOffset = CGFloat(count - 1)
        let next = max(0, min(maxOffset, coverFlowOffset + delta))
        withAnimation(.easeOut(duration: 0.12)) {
            coverFlowOffset = next
        }
        coverFlowIndex = Int(round(next))
        coverFlowSnapTask?.cancel()
        coverFlowSnapTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled, let self else { return }
            self.snapCoverFlow(count: count)
        }
    }

    func snapCoverFlow(count: Int) {
        coverFlowSnapTask?.cancel()
        guard count > 0 else { return }
        let clamped = max(0, min(count - 1, Int(round(coverFlowOffset))))
        coverFlowIndex = clamped
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            coverFlowOffset = CGFloat(clamped)
        }
    }

    @Published var isFocusActive: Bool = false
    @Published var focusRemainingSeconds: Int = 25 * 60
    @Published var isSleepingInMenuBar: Bool = false
    @Published var isBacklightDimmed: Bool = false
    @Published var autoWakeOnPlayback: Bool {
        didSet {
            UserDefaults.standard.set(autoWakeOnPlayback, forKey: "autoWakeOnPlayback")
        }
    }
    @Published var showTrackInMenuBar: Bool {
        didSet {
            UserDefaults.standard.set(showTrackInMenuBar, forKey: "pocketpod.showTrackInMenuBar")
        }
    }

    var onFocusFinished: (() -> Void)?
    var onSleepToMenuBar: (() -> Void)?

    let leftHoldController = HoldButtonController()
    let rightHoldController = HoldButtonController()
    let centerHoldController = HoldButtonController(holdDelayNanoseconds: 250_000_000)
    let rotaryController = RotaryMomentumController()

    private var focusTimer: Timer?
    private var backlightTask: Task<Void, Never>?

    func updateBacklight(isPlaying: Bool) {
        backlightTask?.cancel()
        if isPlaying {
            if isBacklightDimmed { isBacklightDimmed = false }
        } else {
            backlightTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard !Task.isCancelled, let self else { return }
                self.isBacklightDimmed = true
            }
        }
    }

    func wakeBacklightTemporarily(isPlaying: Bool) {
        isBacklightDimmed = false
        updateBacklight(isPlaying: isPlaying)
    }

    init() {
        let saved = UserDefaults.standard.string(forKey: "pocketpod.colorway") ?? ""
        self.colorway = PodColorway(rawValue: saved) ?? .anodizedSilver
        self.isSoundMuted = UserDefaults.standard.bool(forKey: "pocketpod.soundMuted")
        if UserDefaults.standard.object(forKey: "autoWakeOnPlayback") == nil {
            self.autoWakeOnPlayback = true
        } else {
            self.autoWakeOnPlayback = UserDefaults.standard.bool(forKey: "autoWakeOnPlayback")
        }
        self.showTrackInMenuBar = UserDefaults.standard.bool(forKey: "pocketpod.showTrackInMenuBar")
    }

    var formattedFocusTime: String {
        let m = focusRemainingSeconds / 60
        let s = focusRemainingSeconds % 60
        return String(format: "%02d:%02d", m, s)
    }

    func startFocusTimer() {
        focusTimer?.invalidate()
        focusRemainingSeconds = 25 * 60
        isFocusActive = true
        focusTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isFocusActive else { return }
                if self.focusRemainingSeconds > 1 {
                    self.focusRemainingSeconds -= 1
                } else {
                    self.focusRemainingSeconds = 0
                    self.isFocusActive = false
                    self.focusTimer?.invalidate()
                    self.focusTimer = nil
                    ClickSoundPlayer.shared.playFocusChime(muted: self.isSoundMuted)
                    self.onFocusFinished?()
                }
            }
        }
    }

    func stopFocusTimer() {
        focusTimer?.invalidate()
        focusTimer = nil
        isFocusActive = false
        focusRemainingSeconds = 25 * 60
    }

    func toggleFocusTimer() {
        if isFocusActive {
            stopFocusTimer()
        } else {
            startFocusTimer()
        }
    }
}

/// Main 220x360 Classic iPod floating interface + collapsed Slide Over edge pill tab.
struct IPodView: View {
    @ObservedObject var media: MediaBridge
    @ObservedObject var settings: PodSettings
    @ObservedObject var voice: VoiceController

    private let podWidth: CGFloat = 220
    private let podHeight: CGFloat = 360

    var body: some View {
        fullPodBody
            .padding(14)
    }

    private var fullPodBody: some View {
        ZStack {
            // Machined anodized chassis with vertical gradient, micro-grain noise, and 1.5pt specular chamfer
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: settings.colorway.bodyGradient,
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    AnodizedNoiseOverlay()
                        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                        .allowsHitTesting(false)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.28), .clear, .black.opacity(0.45)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.5
                        )
                )
                .animation(.easeInOut(duration: 0.35), value: settings.colorway)

            // Native AppKit window drag layer behind interactive LCD & Click Wheel (double-click collapses to menu bar)
            WindowDragArea(
                onDoubleClick: {
                    settings.onSleepToMenuBar?()
                },
                onDragEnded: {}
            )
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))

            VStack(spacing: 10) {
                // Top: Retro LCD Screen
                RetroLCDScreen(
                    media: media,
                    settings: settings,
                    voice: voice,
                    onSelectMenuRow: { index in
                        executeMenuRow(at: index)
                    }
                )
                .frame(width: 200, height: 130)
                .clipped()

                // Bottom: 200x200 Capacitive Click Wheel
                ClickWheelView(
                    colorway: settings.colorway,
                    seekMode: settings.seekMode,
                    leftController: settings.leftHoldController,
                    rightController: settings.rightHoldController,
                    centerController: settings.centerHoldController,
                    rotaryController: settings.rotaryController,
                    onMenu: {
                        performHaptic()
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            switch settings.menuScreen {
                            case .nowPlaying:
                                settings.menuScreen = .rootMenu
                                settings.selectedMenuIndex = 0
                            case .upNextQueue:
                                settings.menuScreen = .rootMenu
                                settings.selectedMenuIndex = 1
                            case .coverFlow:
                                settings.menuScreen = .rootMenu
                                settings.selectedMenuIndex = 2
                            case .ambientSubmenu:
                                settings.menuScreen = .rootMenu
                                settings.selectedMenuIndex = 6
                            case .rootMenu:
                                settings.menuScreen = .nowPlaying
                            }
                        }
                    },
                    onPlayPause: {
                        performHaptic()
                        media.togglePlayPause()
                    },
                    onLeftTap: {
                        performHaptic()
                        if settings.menuScreen == .upNextQueue {
                            settings.menuScreen = .rootMenu
                            settings.selectedMenuIndex = 1
                        } else if settings.menuScreen == .coverFlow {
                            let nextIdx = max(0, settings.coverFlowIndex - 1)
                            settings.coverFlowIndex = nextIdx
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                settings.coverFlowOffset = CGFloat(nextIdx)
                            }
                        } else if settings.menuScreen == .ambientSubmenu {
                            settings.menuScreen = .rootMenu
                            settings.selectedMenuIndex = 6
                        } else if settings.seekMode {
                            media.seek(by: -30)
                        } else {
                            media.previousTrack()
                        }
                    },
                    onLeftHold: {
                        performHaptic()
                        media.seek(by: -30)
                    },
                    onRightTap: {
                        performHaptic()
                        if settings.menuScreen == .coverFlow {
                            let maxIdx = max(0, media.coverFlowTracks.count - 1)
                            let nextIdx = min(maxIdx, settings.coverFlowIndex + 1)
                            settings.coverFlowIndex = nextIdx
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                settings.coverFlowOffset = CGFloat(nextIdx)
                            }
                        } else if settings.menuScreen != .nowPlaying {
                            executeMenuRow(at: settings.selectedMenuIndex)
                        } else if settings.seekMode {
                            media.seek(by: 30)
                        } else {
                            media.nextTrack()
                        }
                    },
                    onRightHold: {
                        performHaptic()
                        media.seek(by: 30)
                    },
                    onCenterTap: {
                        performHaptic()
                        if settings.menuScreen == .coverFlow {
                            let tracks = media.coverFlowTracks
                            if tracks.indices.contains(settings.coverFlowIndex) {
                                media.playQueueTrack(tracks[settings.coverFlowIndex])
                                settings.menuScreen = .nowPlaying
                                settings.lcdStage = .classic
                            }
                        } else if settings.menuScreen != .nowPlaying {
                            executeMenuRow(at: settings.selectedMenuIndex)
                        } else {
                            settings.seekMode.toggle()
                            media.showBanner(settings.seekMode ? "SCRUB MODE" : "VOLUME MODE", durationSeconds: 1.2)
                        }
                    },
                    onCenterHoldStart: {
                        performHaptic()
                        voice.startListening()
                    },
                    onCenterHoldEnd: {
                        voice.stopListeningAndExecute()
                    },
                    onWheelAngleDelta: settings.menuScreen == .coverFlow ? { dTheta in
                        let count = media.coverFlowTracks.count
                        guard count > 0 else { return }
                        let maxOffset = CGFloat(count - 1)
                        let next = max(0, min(maxOffset, settings.coverFlowOffset + CGFloat(dTheta / 0.45)))
                        settings.coverFlowOffset = next
                        settings.coverFlowIndex = Int(round(next))
                    } : nil,
                    onWheelDragEnd: settings.menuScreen == .coverFlow ? {
                        settings.snapCoverFlow(count: media.coverFlowTracks.count)
                    } : nil,
                    onScrollStep: { step, isOptionPressed in
                        performHaptic()
                        if settings.menuScreen == .coverFlow {
                            if settings.rotaryController.isDragging == false {
                                let count = media.coverFlowTracks.count
                                if count > 0 {
                                    let delta: CGFloat = step > 0 ? 0.38 : -0.38
                                    settings.stepCoverFlow(by: delta, count: count)
                                }
                            }
                        } else if settings.menuScreen != .nowPlaying {
                            let count = currentMenuItemCount()
                            if count > 0 {
                                let delta = step > 0 ? -1 : 1
                                settings.selectedMenuIndex = (settings.selectedMenuIndex + delta + count) % count
                            }
                        } else if settings.menuScreen == .nowPlaying && settings.lcdStage == .lyricsStage {
                            media.adjustLyricsSyncOffset(by: step > 0 ? 0.5 : -0.5)
                        } else if settings.seekMode || isOptionPressed {
                            media.seek(by: Double(step) * 3.0)
                        } else {
                            media.adjustVolume(by: step * 3)
                            settings.showVolumeBarTemporarily()
                        }
                    }
                )
                .frame(width: 200, height: 200)
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 10)
        }
        .frame(width: podWidth, height: podHeight)
        .contextMenu {
            Menu("Colorway") {
                ForEach(PodColorway.allCases) { option in
                    Button {
                        settings.colorway = option
                    } label: {
                        if settings.colorway == option {
                            Label(option.rawValue, systemImage: "checkmark")
                        } else {
                            Text(option.rawValue)
                        }
                    }
                }
            }

            Menu("Media Source") {
                Button {
                    media.pinnedPlayer = nil
                    media.refreshState()
                } label: {
                    if media.pinnedPlayer == nil {
                        Label("Auto-Detect", systemImage: "checkmark")
                    } else {
                        Text("Auto-Detect")
                    }
                }

                ForEach([MediaPlayer.spotify, .music, .youtube]) { source in
                    Button {
                        media.pinnedPlayer = source
                        media.refreshState()
                    } label: {
                        if media.pinnedPlayer == source {
                            Label(source.rawValue.capitalized, systemImage: "checkmark")
                        } else {
                            Text(source.rawValue.capitalized)
                        }
                    }
                }
            }

            Divider()

            Button("Rewind 30s") { media.seek(by: -30) }
            Button("Forward 30s") { media.seek(by: 30) }
            Button(settings.isFocusActive ? "Stop Focus Timer" : "Start Focus Mode (25m)") {
                settings.toggleFocusTimer()
            }

            Divider()

            Button {
                settings.isSoundMuted.toggle()
            } label: {
                if settings.isSoundMuted {
                    Label("Mute Click Sound", systemImage: "checkmark")
                } else {
                    Text("Mute Click Sound")
                }
            }

            Divider()

            Button("Quit Rockstar") {
                NSApplication.shared.terminate(nil)
            }
        }
    }

    private func currentMenuItemCount() -> Int {
        switch settings.menuScreen {
        case .nowPlaying, .coverFlow: return 0
        case .rootMenu: return 8
        case .ambientSubmenu: return 4
        case .upNextQueue: return max(1, media.upNextQueue.count)
        }
    }

    private func resolvedTargetAppForMenu() -> MediaPlayer {
        if media.activePlayer != .none {
            return media.activePlayer
        }
        let spotifyRunning = NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == "com.spotify.client"
        }
        return spotifyRunning ? .spotify : .youtube
    }

    private func executeMenuRow(at index: Int) {
        let targetApp = resolvedTargetAppForMenu()
        switch settings.menuScreen {
        case .nowPlaying, .coverFlow:
            break
        case .rootMenu:
            switch index {
            case 0:
                settings.menuScreen = .nowPlaying
                settings.lcdStage = .classic
            case 1:
                settings.menuScreen = .upNextQueue
                settings.selectedMenuIndex = 0
            case 2:
                settings.menuScreen = .coverFlow
                settings.coverFlowIndex = 0
                settings.coverFlowOffset = 0
            case 3:
                settings.menuScreen = .nowPlaying
                settings.lcdStage = .lyricsStage
            case 4:
                media.playLikedSongs(on: targetApp, preferYTMusic: media.isYouTubeMusicTabActive)
                settings.menuScreen = .nowPlaying
            case 5:
                settings.toggleFocusTimer()
                media.showBanner(settings.isFocusActive ? "FOCUS 25:00" : "FOCUS STOPPED")
            case 6:
                settings.menuScreen = .ambientSubmenu
                settings.selectedMenuIndex = 0
            case 7:
                settings.colorway = settings.colorway.next()
            default:
                break
            }
        case .upNextQueue:
            let queue = media.upNextQueue
            if queue.indices.contains(index) {
                media.playQueueTrack(queue[index])
                settings.menuScreen = .nowPlaying
                settings.lcdStage = .classic
            } else {
                settings.menuScreen = .rootMenu
                settings.selectedMenuIndex = 1
            }
        case .ambientSubmenu:
            switch index {
            case 0:
                media.searchAndPlay(query: "Brown Noise", on: targetApp, preferYTMusic: media.isYouTubeMusicTabActive)
                settings.menuScreen = .nowPlaying
            case 1:
                media.searchAndPlay(query: "Rain Sounds", on: targetApp, preferYTMusic: media.isYouTubeMusicTabActive)
                settings.menuScreen = .nowPlaying
            case 2:
                media.searchAndPlay(query: "Lo-Fi Focus", on: targetApp, preferYTMusic: media.isYouTubeMusicTabActive)
                settings.menuScreen = .nowPlaying
            case 3:
                settings.menuScreen = .rootMenu
                settings.selectedMenuIndex = 6
            default:
                break
            }
        }
    }

    private func performHaptic() {
        settings.wakeBacklightTemporarily(isPlaying: media.isPlaying)
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        ClickSoundPlayer.shared.playClick(muted: settings.isSoundMuted)
    }
}

/// Tileable 64x64 bead-blasted anodized micro-grain overlay.
private struct AnodizedNoiseOverlay: View {
    private static let noiseImage: NSImage? = {
        let size = 64
        var pixels = [UInt8](repeating: 0, count: size * size)
        var seed: UInt32 = 0x5A17_9C3D
        for i in 0..<pixels.count {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            pixels[i] = UInt8((seed >> 24) & 0xFF)
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let cgImage = CGImage(
                width: size,
                height: size,
                bitsPerComponent: 8,
                bitsPerPixel: 8,
                bytesPerRow: size,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGBitmapInfo(rawValue: 0),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: size, height: size))
    }()

    var body: some View {
        if let img = Self.noiseImage {
            Image(nsImage: img)
                .resizable(resizingMode: .tile)
                .opacity(0.035)
        }
    }
}

// MARK: - Retro LCD Screen

private struct RetroLCDScreen: View {
    @ObservedObject var media: MediaBridge
    @ObservedObject var settings: PodSettings
    @ObservedObject var voice: VoiceController
    let onSelectMenuRow: (Int) -> Void

    private var lcdBg: Color {
        settings.isBacklightDimmed ? Color(hex: 0xA4B0AA) : Color(hex: 0xC8D4CE)
    }
    private let lcdInk = Color(hex: 0x1A2421)

    var body: some View {
        ZStack {
            // Outer dark bezel
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(hex: 0x181A1C))

            // Recessed LCD panel with dynamic backlight
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(lcdBg)
                .animation(.easeInOut(duration: 0.6), value: settings.isBacklightDimmed)
                .padding(5)

            // Inner LCD screen content clipped strictly to the inner LCD frame
            Group {
                if voice.isListening {
                    listeningView
                        .padding(6)
                } else if settings.menuScreen == .coverFlow {
                    coverFlowView
                } else if settings.menuScreen != .nowPlaying {
                    menuListView
                        .padding(5)
                } else {
                    switch settings.lcdStage {
                    case .classic:
                        playbackView
                            .padding(6)
                    case .albumStage:
                        expandedArtworkView
                    case .lyricsStage:
                        lyricsStageView
                    }
                }
            }
            .frame(width: 190, height: 120)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .padding(5)

            // Two-finger horizontal swipe on LCD toggles 3D Cover Flow
            HorizontalSwipeCatcher {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                    if settings.menuScreen == .coverFlow {
                        settings.menuScreen = .nowPlaying
                    } else if settings.menuScreen == .nowPlaying {
                        settings.coverFlowIndex = 0
                        settings.coverFlowOffset = 0
                        settings.menuScreen = .coverFlow
                    }
                }
            }
            .padding(5)

            // Recessed glass physical overlays: 1.5pt dark top/left shadow, 0.5pt bottom catchlight, 0.04 diagonal sheen
            ZStack {
                DiagonalGlossShape()
                    .fill(
                        LinearGradient(
                            colors: [.white, .clear],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .opacity(0.04)

                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [.black.opacity(0.55), .clear, .white.opacity(0.22)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.5
                    )

                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [.clear, .white.opacity(0.22)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.5
                    )
            }
            .padding(5)
            .allowsHitTesting(false)
        }
        .onChange(of: media.isPlaying) { playing in
            settings.updateBacklight(isPlaying: playing)
        }
        .onAppear {
            settings.updateBacklight(isPlaying: media.isPlaying)
        }
    }

    private var expandedArtworkView: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                if let image = media.albumArt {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                } else {
                    ZStack {
                        lcdBg
                        VinylFallbackBadge(isPlaying: media.isPlaying, inkColor: lcdInk, bgColor: lcdBg)
                            .scaleEffect(1.6)
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }

                // Dark bottom gradient scrim
                LinearGradient(
                    colors: [.clear, .black.opacity(0.86)],
                    startPoint: .top,
                    endPoint: .bottom
                )

                // Top minimal transient source icon + bottom track overlay
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        if media.activePlayer != .none {
                            Image(systemName: sourceGlyphName)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.white.opacity(0.92))
                                .opacity(media.showSourceBadge ? 1 : 0)
                                .animation(.easeOut(duration: 0.35), value: media.showSourceBadge)
                        }

                        if settings.isFocusActive {
                            Text("⏱\(settings.formattedFocusTime)")
                                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                .foregroundColor(.white.opacity(0.95))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.black.opacity(0.45))
                                .clipShape(Capsule())
                        }

                        Spacer(minLength: 0)

                        Button {
                            voice.toggleListening()
                        } label: {
                            Image(systemName: "mic.fill")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(.white.opacity(0.85))
                        }
                        .buttonStyle(.plain)
                        .help("Hold \(voice.triggerMode.shortHint) or click Mic for voice command")
                    }
                    .padding(.top, 7)
                    .padding(.horizontal, 8)

                    Spacer(minLength: 0)

                    VStack(alignment: .leading, spacing: 2.5) {
                        Text(media.trackTitle)
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(.white)
                            .lineLimit(1)

                        Text(media.artist)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.white.opacity(0.85))
                            .lineLimit(1)

                        // Thin progress line
                        GeometryReader { barGeo in
                            let pct = media.duration > 0 ? min(1, max(0, media.interpolatedPosition / media.duration)) : 0
                            ZStack(alignment: .leading) {
                                Rectangle()
                                    .fill(Color.white.opacity(0.28))
                                Rectangle()
                                    .fill(Color.white)
                                    .frame(width: barGeo.size.width * pct)
                            }
                        }
                        .frame(height: 2)
                        .padding(.top, 2)
                    }
                    .padding(8)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                settings.lcdStage = .lyricsStage
            }
        }
        .help("Tap for Lyrics Stage")
    }

    private var lyricsStageView: some View {
        GeometryReader { geo in
            ZStack {
                if let image = media.albumArt {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .opacity(0.28)
                } else {
                    Color(hex: 0x121716)
                }

                Color.black.opacity(0.62)

                VStack(spacing: 0) {
                    HStack(spacing: 6) {
                        Text("LYRICS")
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .foregroundColor(.white)

                        Text(media.trackTitle)
                            .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                            .foregroundColor(.white.opacity(0.75))
                            .lineLimit(1)

                        Spacer(minLength: 0)

                        if media.lyricsSyncOffset != 0 {
                            let sign = media.lyricsSyncOffset > 0 ? "+" : ""
                            Text(String(format: "SYNC %@%.1fs", sign, media.lyricsSyncOffset))
                                .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                                .monospacedDigit()
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.white.opacity(0.18))
                                .foregroundColor(.white)
                                .cornerRadius(3)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 7)

                    if media.lyricsLines.isEmpty {
                        Spacer(minLength: 4)
                        Text("No Synced Lyrics")
                            .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                            .foregroundColor(.white.opacity(0.55))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 10)
                        Spacer(minLength: 4)
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView(.vertical, showsIndicators: false) {
                                VStack(spacing: 6) {
                                    Color.clear.frame(height: 24)
                                    ForEach(Array(media.lyricsLines.enumerated()), id: \.offset) { idx, line in
                                        let isActive = (idx == media.currentLyricIndex)
                                        Text(line.isEmpty ? "♪" : line)
                                            .font(.system(size: isActive ? 11.5 : 9.5, weight: isActive ? .bold : .medium, design: .monospaced))
                                            .foregroundColor(isActive ? .white : .white.opacity(0.42))
                                            .multilineTextAlignment(.center)
                                            .lineLimit(3)
                                            .padding(.horizontal, 10)
                                            .id(idx)
                                    }
                                    Color.clear.frame(height: 24)
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .onChange(of: media.currentLyricIndex) { newIdx in
                                guard let newIdx else { return }
                                withAnimation(.easeInOut(duration: 0.22)) {
                                    proxy.scrollTo(newIdx, anchor: .center)
                                }
                            }
                            .onAppear {
                                if let idx = media.currentLyricIndex {
                                    proxy.scrollTo(idx, anchor: .center)
                                }
                            }
                        }
                    }

                    GeometryReader { barGeo in
                        let pct = media.duration > 0 ? min(1, max(0, media.interpolatedPosition / media.duration)) : 0
                        ZStack(alignment: .leading) {
                            Rectangle()
                                .fill(Color.white.opacity(0.22))
                            Rectangle()
                                .fill(Color.white)
                                .frame(width: barGeo.size.width * pct)
                        }
                    }
                    .frame(height: 2)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 7)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                settings.lcdStage = .classic
            }
        }
        .help("Tap to return to Classic iPod View")
    }

    private var sourceGlyphName: String {
        switch media.activePlayer {
        case .spotify:
            return "dot.radiowaves.left.and.right"
        case .music:
            return "music.note"
        case .youtube:
            return media.isYouTubeMusicTabActive ? "play.circle.fill" : "play.rectangle.fill"
        case .none:
            return "music.quarternote.3"
        }
    }

    private var menuListView: some View {
        let items: [(title: String, subtitle: String?)]
        let headerTitle: String
        switch settings.menuScreen {
        case .rootMenu:
            headerTitle = "ROCKSTAR"
            let queueCount = media.upNextQueue.count
            items = [
                ("Now Playing", nil),
                (queueCount > 0 ? "Up Next (\(queueCount))" : "Up Next", nil),
                ("Cover Flow", nil),
                ("Lyrics", nil),
                ("Liked Songs", nil),
                (settings.isFocusActive ? "Stop Focus (\(settings.formattedFocusTime))" : "Focus Mode (25m)", nil),
                ("Ambient Soundscapes ›", nil),
                ("Finish: \(shortColorwayName)", nil)
            ]
        case .upNextQueue:
            headerTitle = "UP NEXT"
            if media.upNextQueue.isEmpty {
                items = [("No Upcoming Tracks", "Play Spotify, Music, or YTM")]
            } else {
                items = media.upNextQueue.map { ($0.title, $0.artist.isEmpty ? nil : $0.artist) }
            }
        case .ambientSubmenu:
            headerTitle = "AMBIENT"
            items = [
                ("Brown Noise", nil),
                ("Rain Sounds", nil),
                ("Lo-Fi Focus", nil),
                ("‹ Back", nil)
            ]
        case .nowPlaying, .coverFlow:
            headerTitle = ""
            items = []
        }

        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(headerTitle)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundColor(lcdInk)
                Spacer()
                if settings.isFocusActive {
                    Text("⏱ \(settings.formattedFocusTime)")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundColor(lcdInk)
                }
            }

            Rectangle()
                .fill(lcdInk.opacity(0.3))
                .frame(height: 1)

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(items.enumerated()), id: \.offset) { idx, row in
                            let isSelected = settings.selectedMenuIndex == idx
                            let queueTrack: QueueTrack? = (settings.menuScreen == .upNextQueue && media.upNextQueue.indices.contains(idx))
                                ? media.upNextQueue[idx]
                                : nil
                            HStack(spacing: 5) {
                                if let qTrack = queueTrack {
                                    AlbumArtView(
                                        title: qTrack.title,
                                        artist: qTrack.artist,
                                        urlString: qTrack.artworkURL,
                                        player: qTrack.source,
                                        inkColor: isSelected ? lcdBg : lcdInk,
                                        cornerRadius: 2.5,
                                        placeholderIconSize: 9
                                    )
                                    .frame(width: 18, height: 18)
                                }
                                VStack(alignment: .leading, spacing: 0.5) {
                                    Text(row.title)
                                        .font(.system(size: 9.5, weight: isSelected ? .bold : .medium, design: .monospaced))
                                        .lineLimit(1)
                                    if let sub = row.subtitle {
                                        Text(sub)
                                            .font(.system(size: 7.5, weight: .regular, design: .monospaced))
                                            .opacity(0.72)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 4)
                            .padding(.vertical, row.subtitle == nil ? 2.5 : 2)
                            .background(isSelected ? lcdInk : Color.clear)
                            .foregroundColor(isSelected ? lcdBg : lcdInk)
                            .cornerRadius(2)
                            .id(idx)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                settings.selectedMenuIndex = idx
                                onSelectMenuRow(idx)
                            }
                        }
                    }
                }
                .onChange(of: settings.selectedMenuIndex) { targetIdx in
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(targetIdx, anchor: .center)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var coverFlowView: some View {
        let tracks = media.coverFlowTracks
        let safeIdx = tracks.isEmpty ? 0 : max(0, min(tracks.count - 1, Int(round(settings.coverFlowOffset))))

        return VStack(spacing: 4) {
            HStack {
                Text("COVER FLOW")
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundColor(lcdInk.opacity(0.8))
                Spacer()
                if !tracks.isEmpty {
                    Text("\(safeIdx + 1)/\(tracks.count)")
                        .font(.system(size: 7.5, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundColor(lcdInk.opacity(0.65))
                }
            }

            if tracks.isEmpty {
                Spacer()
                VStack(spacing: 4) {
                    Image(systemName: "square.stack.3d.down.right")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(lcdInk.opacity(0.45))
                    Text("No Artwork Yet")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundColor(lcdInk.opacity(0.75))
                }
                Spacer()
            } else {
                GeometryReader { _ in
                    ZStack {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { idx, track in
                            let d = CGFloat(idx) - settings.coverFlowOffset
                            if abs(d) <= 3.2 {
                                let clampedD = max(-1.0, min(1.0, d))
                                let angle = Double(-clampedD * 48.0)
                                let xShift = d * 48.0
                                let scale = max(0.62, 1.0 - abs(d) * 0.18)
                                let zIdx = 10.0 - abs(Double(d))
                                let cardOpacity = max(0.0, 1.0 - max(0.0, abs(Double(d)) - 0.6) * 0.25)

                                CoverFlowCard(
                                    track: track,
                                    activeArtwork: track.title == media.trackTitle ? media.albumArt : nil,
                                    inkColor: lcdInk,
                                    bgColor: lcdBg
                                )
                                .scaleEffect(scale)
                                .rotation3DEffect(
                                    .degrees(angle),
                                    axis: (x: 0, y: 1, z: 0),
                                    perspective: 0.55
                                )
                                .offset(x: xShift)
                                .zIndex(zIdx)
                                .opacity(cardOpacity)
                                .onTapGesture {
                                    if idx == safeIdx {
                                        media.playQueueTrack(track)
                                        settings.menuScreen = .nowPlaying
                                        settings.lcdStage = .classic
                                    } else {
                                        settings.coverFlowIndex = idx
                                        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                            settings.coverFlowOffset = CGFloat(idx)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 6)
                            .onChanged { value in
                                if settings.coverFlowDragStartOffset == nil {
                                    settings.coverFlowDragStartOffset = CGFloat(settings.coverFlowIndex)
                                }
                                let start = settings.coverFlowDragStartOffset ?? CGFloat(settings.coverFlowIndex)
                                let maxOffset = CGFloat(max(0, tracks.count - 1))
                                settings.coverFlowOffset = max(0, min(maxOffset, start - (value.translation.width / 90.0)))
                            }
                            .onEnded { _ in
                                settings.coverFlowDragStartOffset = nil
                                settings.snapCoverFlow(count: tracks.count)
                            }
                    )
                }
                .frame(height: 68)

                let current = tracks[safeIdx]
                VStack(spacing: 1) {
                    Text(cleanCoverFlowTitle(current.title))
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(lcdInk)
                        .lineLimit(1)
                    Text(current.artist.isEmpty ? "Unknown Artist" : current.artist)
                        .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                        .foregroundColor(lcdInk.opacity(0.75))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
    }

    private func cleanCoverFlowTitle(_ raw: String) -> String {
        if let range = raw.range(of: " | ") {
            let trimmed = String(raw[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return raw
    }

    private var shortColorwayName: String {
        switch settings.colorway {
        case .classicWhite: return "White"
        case .anodizedSilver: return "Silver"
        case .u2BlackRed: return "U2 Red"
        case .spaceBlack: return "Space Black"
        case .productRed: return "RED"
        }
    }

    private var listeningView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text("VOICE")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(lcdInk)
                    .foregroundColor(lcdBg)
                    .cornerRadius(2)

                Text("REC ●")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(lcdInk)

                Spacer()

                Button {
                    voice.toggleListening()
                } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 8))
                        Text(voice.triggerMode.shortHint)
                            .font(.system(size: 8, weight: .semibold, design: .monospaced))
                    }
                    .foregroundColor(lcdInk.opacity(0.85))
                }
                .buttonStyle(.plain)
                .help("Click Mic or release key to execute")
            }

            Rectangle()
                .fill(lcdInk.opacity(0.25))
                .frame(height: 1)

            Text(voice.errorMessage ?? "LISTENING...")
                .font(.system(size: voice.errorMessage != nil ? 10 : 12, weight: .bold, design: .monospaced))
                .foregroundColor(lcdInk)
                .lineLimit(2)

            SegmentedAudioMeter(level: voice.audioLevel, inkColor: lcdInk)
                .frame(height: 22)

            Spacer(minLength: 0)

            Text(voice.liveTranscript.isEmpty ? "Speak a command..." : "\"\(voice.liveTranscript)\"")
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundColor(lcdInk.opacity(0.85))
                .lineLimit(2)
        }
    }

    private var playbackView: some View {
        VStack(alignment: .leading, spacing: 5) {
            // Top Status Bar (zero permanent app text pill; transient glyph only on change)
            HStack(spacing: 4) {
                if media.activePlayer != .none {
                    Image(systemName: sourceGlyphName)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(lcdInk)
                        .opacity(media.showSourceBadge ? 1 : 0)
                        .animation(.easeOut(duration: 0.35), value: media.showSourceBadge)
                }

                if settings.isFocusActive {
                    Text("⏱\(settings.formattedFocusTime)")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundColor(lcdInk)
                }

                Spacer()

                Button {
                    voice.toggleListening()
                } label: {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(lcdInk.opacity(0.85))
                }
                .buttonStyle(.plain)
                .help("Hold \(voice.triggerMode.shortHint) or click Mic for voice command")

                Text(media.isPlaying ? "▶" : "❚❚")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(lcdInk)

                Text("\(media.volume)%")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundColor(lcdInk.opacity(0.85))
            }

            Rectangle()
                .fill(lcdInk.opacity(0.25))
                .frame(height: 1)

            // Album Art (Tap to Expand) + Track Info
            HStack(alignment: .center, spacing: 8) {
                AlbumArtFrame(
                    image: media.albumArt,
                    isPlaying: media.isPlaying,
                    inkColor: lcdInk,
                    bgColor: lcdBg
                )
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                        settings.lcdStage = .albumStage
                    }
                }
                .help("Tap to expand album artwork")

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(media.trackTitle)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(lcdInk)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    Text(media.artist)
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundColor(lcdInk.opacity(0.75))
                        .lineLimit(media.activePlayer == .none ? 2 : 1)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Spacer(minLength: 0)

            // Transient Banner
            if let banner = media.statusBanner {
                HStack {
                    Spacer()
                    Text(banner)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(lcdInk)
                        .foregroundColor(lcdBg)
                        .cornerRadius(3)
                    Spacer()
                }
                .padding(.bottom, 1)
            }

            if settings.showVolumeBar {
                // Sleek 1.5s iPod LCD Volume Bar
                VStack(spacing: 4) {
                    GeometryReader { geo in
                        let width = max(1, geo.size.width)
                        let pct = min(1.0, max(0.0, Double(media.volume) / 100.0))
                        ZStack(alignment: .leading) {
                            Capsule(style: .continuous)
                                .fill(lcdInk.opacity(0.16))
                                .frame(height: 6)
                                .overlay(
                                    Capsule(style: .continuous)
                                        .stroke(Color.black.opacity(0.18), lineWidth: 0.5)
                                )
                            Capsule(style: .continuous)
                                .fill(lcdInk)
                                .frame(width: max(6, width * pct), height: 6)
                                .animation(.easeOut(duration: 0.1), value: media.volume)
                        }
                        .frame(height: 12)
                    }
                    .frame(height: 12)

                    HStack {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.system(size: 8.5, weight: .bold))
                        Text("VOLUME")
                        Spacer()
                        Text("\(media.volume)%")
                    }
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundColor(lcdInk.opacity(0.88))
                }
            } else {
                // Clean Interactive Progress Scrubber
                InteractiveProgressScrubber(
                    settings: settings,
                    position: media.interpolatedPosition,
                    duration: media.duration,
                    inkColor: lcdInk,
                    bgColor: lcdBg,
                    onSeek: { newSeconds in
                        media.seek(to: newSeconds)
                    }
                )
            }
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

private struct AlbumArtFrame: View {
    let image: NSImage?
    let isPlaying: Bool
    let inkColor: Color
    let bgColor: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(inkColor.opacity(0.12))

            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            } else {
                VinylFallbackBadge(isPlaying: isPlaying, inkColor: inkColor, bgColor: bgColor)
            }

            DiagonalGlossShape()
                .fill(
                    LinearGradient(
                        colors: [.white.opacity(0.36), .white.opacity(0.04)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .allowsHitTesting(false)

            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(inkColor.opacity(0.45), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.26), radius: 2.5, x: 0, y: 1.5)
    }
}

private struct DiagonalGlossShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY * 0.72))
        path.closeSubpath()
        return path
    }
}

private struct VinylFallbackBadge: View {
    let isPlaying: Bool
    let inkColor: Color
    let bgColor: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isPlaying)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let angle = isPlaying ? Angle.degrees((t.truncatingRemainder(dividingBy: 3.0)) / 3.0 * 360.0) : .zero

            ZStack {
                ZStack {
                    Circle()
                        .fill(inkColor.opacity(0.85))
                        .frame(width: 36, height: 36)

                    Circle()
                        .strokeBorder(bgColor.opacity(0.25), lineWidth: 1)
                        .frame(width: 26, height: 26)

                    Rectangle()
                        .fill(bgColor.opacity(0.7))
                        .frame(width: 2, height: 8)
                        .offset(y: -11)

                    Circle()
                        .fill(bgColor)
                        .frame(width: 10, height: 10)

                    Circle()
                        .fill(inkColor)
                        .frame(width: 3, height: 3)
                }
                .rotationEffect(angle)

                HStack(alignment: .bottom, spacing: 1.5) {
                    ForEach(0..<3, id: \.self) { idx in
                        let phase = t * 6.0 + Double(idx) * 1.4
                        let barH: CGFloat = isPlaying ? CGFloat(4.0 + 4.5 * abs(sin(phase))) : 3.5
                        Rectangle()
                            .fill(inkColor)
                            .frame(width: 2, height: barH)
                    }
                }
                .padding(2)
                .background(bgColor.opacity(0.85))
                .cornerRadius(1.5)
                .offset(x: 13, y: 13)
            }
        }
    }
}

private struct SegmentedAudioMeter: View {
    let level: Float
    let inkColor: Color
    private let barCount = 14

    var body: some View {
        let activeBars = Int((Double(level) * Double(barCount)).rounded())
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<barCount, id: \.self) { index in
                let heightRatio = 0.35 + (Double(index) / Double(barCount)) * 0.65
                Rectangle()
                    .fill(index < activeBars ? inkColor : inkColor.opacity(0.18))
                    .frame(maxWidth: .infinity)
                    .frame(height: 20 * heightRatio)
            }
        }
        .padding(2)
        .overlay(
            Rectangle()
                .stroke(inkColor.opacity(0.45), lineWidth: 1)
        )
    }
}

private struct InteractiveProgressScrubber: View {
    @ObservedObject var settings: PodSettings
    let position: Double
    let duration: Double
    let inkColor: Color
    let bgColor: Color
    let onSeek: (Double) -> Void

    private var activeProgress: Double {
        if let dragProgress = settings.scrubDragProgress { return dragProgress }
        guard duration > 0 else { return 0 }
        return min(1, max(0, position / duration))
    }

    private var displayedElapsed: Double {
        if let dragProgress = settings.scrubDragProgress, duration > 0 {
            return dragProgress * duration
        }
        return max(0, position)
    }

    private var displayedRemaining: Double {
        guard duration > 0 else { return 0 }
        return max(0, duration - displayedElapsed)
    }

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let trackHeight: CGFloat = (settings.isScrubHovering || settings.isScrubDragging) ? 6 : 4
                let fillWidth = max(0, min(width, width * activeProgress))
                let thumbSize: CGFloat = 8
                let thumbX = max(thumbSize / 2, min(width - thumbSize / 2, fillWidth))

                ZStack(alignment: .leading) {
                    // Recessed groove
                    Capsule(style: .continuous)
                        .fill(inkColor.opacity(0.16))
                        .frame(height: trackHeight)
                        .overlay(
                            Capsule(style: .continuous)
                                .stroke(Color.black.opacity(0.18), lineWidth: 0.5)
                        )

                    // Smooth progress fill
                    Capsule(style: .continuous)
                        .fill(inkColor)
                        .frame(width: max(trackHeight, fillWidth), height: trackHeight)
                        .animation(settings.isScrubDragging ? nil : .linear(duration: 0.12), value: activeProgress)

                    // Micro-scrub thumb on hover/drag or Scrub Mode diamond
                    if settings.seekMode {
                        Rectangle()
                            .fill(inkColor)
                            .frame(width: 7, height: 7)
                            .rotationEffect(.degrees(45))
                            .overlay(
                                Rectangle()
                                    .stroke(bgColor, lineWidth: 0.8)
                                    .rotationEffect(.degrees(45))
                            )
                            .offset(x: thumbX - 3.5)
                    } else if settings.isScrubHovering || settings.isScrubDragging {
                        Circle()
                            .fill(inkColor)
                            .frame(width: thumbSize, height: thumbSize)
                            .overlay(
                                Circle()
                                    .stroke(bgColor, lineWidth: 1)
                            )
                            .offset(x: thumbX - thumbSize / 2)
                    }

                    // Live floating timestamp preview while dragging
                    if settings.isScrubDragging && duration > 0 {
                        Text(formatTime(displayedElapsed))
                            .font(.system(size: 8, weight: .bold, design: .monospaced))
                            .monospacedDigit()
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(inkColor)
                            .foregroundColor(bgColor)
                            .cornerRadius(3)
                            .position(x: max(16, min(width - 16, thumbX)), y: -9)
                    }
                }
                .frame(height: 12)
                .contentShape(Rectangle())
                .onHover { hovering in
                    withAnimation(.easeInOut(duration: 0.14)) {
                        settings.isScrubHovering = hovering
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard duration > 0 else { return }
                            settings.isScrubDragging = true
                            let pct = min(1, max(0, value.location.x / width))
                            settings.scrubDragProgress = pct
                        }
                        .onEnded { value in
                            guard duration > 0 else {
                                settings.isScrubDragging = false
                                settings.scrubDragProgress = nil
                                return
                            }
                            let pct = min(1, max(0, value.location.x / width))
                            let targetSeconds = pct * duration
                            settings.isScrubDragging = false
                            settings.scrubDragProgress = nil
                            onSeek(targetSeconds)
                        }
                )
            }
            .frame(height: 12)

            HStack {
                Text(formatTime(displayedElapsed))
                Spacer()
                Text(duration > 0 ? "-\(formatTime(displayedRemaining))" : "0:00")
            }
            .font(.system(size: 9, weight: .medium, design: .monospaced))
            .monospacedDigit()
            .foregroundColor(inkColor.opacity(0.85))
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

// MARK: - Click Wheel

private struct ClickWheelView: View {
    let colorway: PodColorway
    let seekMode: Bool
    @ObservedObject var leftController: HoldButtonController
    @ObservedObject var rightController: HoldButtonController
    @ObservedObject var centerController: HoldButtonController
    let rotaryController: RotaryMomentumController
    let onMenu: () -> Void
    let onPlayPause: () -> Void
    let onLeftTap: () -> Void
    let onLeftHold: () -> Void
    let onRightTap: () -> Void
    let onRightHold: () -> Void
    let onCenterTap: () -> Void
    let onCenterHoldStart: () -> Void
    let onCenterHoldEnd: () -> Void
    var onWheelAngleDelta: ((Double) -> Void)? = nil
    var onWheelDragEnd: (() -> Void)? = nil
    let onScrollStep: (Int, Bool) -> Void

    var body: some View {
        ZStack {
            Circle()
                .fill(colorway.wheelFill)
                .overlay(
                    Circle()
                        .strokeBorder(colorway.wheelBorder, lineWidth: 1.5)
                )
                .shadow(color: .black.opacity(0.12), radius: 3, x: 0, y: 1)

            // Unified capacitive ring gesture: <8pt tap -> cardinal button, >=8pt -> polar rotary spin
            Circle()
                .fill(Color.clear)
                .contentShape(Circle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            rotaryController.dragChanged(
                                location: value.location,
                                startLocation: value.startLocation,
                                center: CGPoint(x: 100, y: 100),
                                onAngleDelta: onWheelAngleDelta,
                                onTick: { step in
                                    onScrollStep(step, NSEvent.modifierFlags.contains(.option))
                                }
                            )
                        }
                        .onEnded { value in
                            rotaryController.dragEnded(
                                endLocation: value.location,
                                onTap: { tapPt in
                                    handleCardinalTap(at: tapPt)
                                },
                                onAngleDelta: onWheelAngleDelta,
                                onEnded: onWheelDragEnd,
                                onTick: { step in
                                    onScrollStep(step, NSEvent.modifierFlags.contains(.option))
                                }
                            )
                        }
                )

            ScrollWheelCatcher(onStep: onScrollStep)
                .clipShape(Circle())

            // Non-interactive cardinal labels (taps handled by unified DragGesture so drags never get swallowed)
            Text("MENU")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .tracking(0.6)
                .foregroundColor(colorway.wheelLabelColor)
                .offset(y: -72)
                .allowsHitTesting(false)

            Text("▶❚❚")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .tracking(0.6)
                .foregroundColor(colorway.wheelLabelColor)
                .offset(y: 72)
                .allowsHitTesting(false)

            Text(seekMode ? "-3s" : "|◀")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .tracking(0.4)
                .foregroundColor(colorway.wheelLabelColor)
                .offset(x: -72)
                .allowsHitTesting(false)

            Text(seekMode ? "+3s" : "▶|")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .tracking(0.4)
                .foregroundColor(colorway.wheelLabelColor)
                .offset(x: 72)
                .allowsHitTesting(false)

            // 74x74 Center Select Button
            Circle()
                .fill(
                    LinearGradient(
                        colors: colorway.centerButtonGradient,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            centerController.isPressed ? Color.black.opacity(0.35) : colorway.wheelBorder.opacity(0.8),
                            lineWidth: centerController.isPressed ? 1.5 : 1
                        )
                )
                .overlay(
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.black.opacity(centerController.isPressed ? 0.16 : 0), .clear],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                )
                .frame(width: 74, height: 74)
                .scaleEffect(centerController.isPressed ? 0.965 : 1.0)
                .animation(.easeOut(duration: 0.08), value: centerController.isPressed)
                .contentShape(Circle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            centerController.pressBegan(onHold: onCenterHoldStart)
                        }
                        .onEnded { _ in
                            centerController.pressEnded(onTap: onCenterTap, onHoldRelease: onCenterHoldEnd)
                        }
                )
                .help("Tap: Select / Toggle Scrub Mode | Hold (0.25s): Voice Command")
        }
    }

    private func handleCardinalTap(at pt: CGPoint) {
        let dx = pt.x - 100
        let dy = pt.y - 100
        if abs(dy) >= abs(dx) {
            if dy < 0 {
                onMenu()
            } else {
                onPlayPause()
            }
        } else {
            if dx < 0 {
                onLeftTap()
            } else {
                onRightTap()
            }
        }
    }
}

private struct WheelSegmentButton: View {
    let label: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .tracking(0.6)
                .foregroundColor(color)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(TactileWheelButtonStyle())
    }
}

private struct TactileWheelButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.55 : 1.0)
            .scaleEffect(configuration.isPressed ? 0.965 : 1.0)
            .shadow(
                color: .black.opacity(configuration.isPressed ? 0.25 : 0),
                radius: 1.5,
                x: configuration.isPressed ? 0 : 0,
                y: configuration.isPressed ? 1 : 0
            )
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

private struct HoldableWheelButton: View {
    let label: String
    let color: Color
    @ObservedObject var controller: HoldButtonController
    let onTap: () -> Void
    let onHold: () -> Void

    var body: some View {
        Text(label)
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .foregroundColor(color.opacity(controller.isPressed ? 0.55 : 1.0))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .scaleEffect(controller.isPressed ? 0.965 : 1.0)
            .shadow(
                color: .black.opacity(controller.isPressed ? 0.25 : 0),
                radius: 1.5,
                x: 0,
                y: controller.isPressed ? 1 : 0
            )
            .animation(.easeOut(duration: 0.08), value: controller.isPressed)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        controller.pressBegan(onHold: onHold)
                    }
                    .onEnded { _ in
                        controller.pressEnded(onTap: onTap)
                    }
            )
    }
}

private struct CoverFlowCard: View {
    let track: QueueTrack
    let activeArtwork: NSImage?
    let inkColor: Color
    let bgColor: Color

    var body: some View {
        VStack(spacing: 0) {
            artworkSquare
                .frame(width: 66, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(inkColor.opacity(0.45), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.28), radius: 3, x: 0, y: 2)

            // Subtle bottom mirror reflection
            artworkSquare
                .frame(width: 66, height: 66)
                .scaleEffect(y: -1)
                .frame(width: 66, height: 10, alignment: .top)
                .clipped()
                .mask(
                    LinearGradient(
                        colors: [.white.opacity(0.18), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        }
    }

    @ViewBuilder
    private var artworkSquare: some View {
        AlbumArtView(
            title: track.title,
            artist: track.artist,
            urlString: track.artworkURL,
            player: track.source,
            overrideImage: activeArtwork,
            inkColor: inkColor,
            cornerRadius: 0,
            placeholderIconSize: 18
        )
        .frame(width: 66, height: 66)
        .clipped()
    }
}

/// Unified album artwork view backed by the centralized NSCache-persisted ArtworkLoader.
private struct AlbumArtView: View {
    let title: String
    let artist: String
    let urlString: String?
    var player: MediaPlayer = .none
    var overrideImage: NSImage? = nil
    let inkColor: Color
    var cornerRadius: CGFloat = 4
    var placeholderIconSize: CGFloat = 16

    @ObservedObject private var loader = ArtworkLoader.shared

    private var cacheKey: String {
        ArtworkLoader.cacheKey(title: title, artist: artist, urlString: urlString)
    }

    var body: some View {
        let resolvedImage = overrideImage ?? loader.image(forKey: cacheKey)
        ZStack {
            Rectangle().fill(inkColor.opacity(0.14))
            if let img = resolvedImage {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: placeholderIconSize, weight: .semibold))
                    .foregroundColor(inkColor.opacity(0.5))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onAppear {
            if resolvedImage == nil {
                Task {
                    _ = await loader.loadArtwork(
                        urlString: urlString,
                        title: title,
                        artist: artist,
                        player: player
                    )
                }
            }
        }
        .onChange(of: cacheKey) { newKey in
            if overrideImage == nil && loader.image(forKey: newKey) == nil {
                Task {
                    _ = await loader.loadArtwork(
                        urlString: urlString,
                        title: title,
                        artist: artist,
                        player: player
                    )
                }
            }
        }
    }
}

/// Captures two-finger horizontal swipe events on the LCD to toggle 3D Cover Flow.
private struct HorizontalSwipeCatcher: NSViewRepresentable {
    let onSwipe: () -> Void

    func makeNSView(context: Context) -> SwipeCatcherNSView {
        let view = SwipeCatcherNSView()
        view.onSwipe = onSwipe
        return view
    }

    func updateNSView(_ nsView: SwipeCatcherNSView, context: Context) {
        nsView.onSwipe = onSwipe
    }

    final class SwipeCatcherNSView: NSView {
        var onSwipe: (() -> Void)?
        private var accumulatedX: CGFloat = 0
        private var didTriggerForGesture = false
        private var scrollMonitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? {
            return nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil && scrollMonitor == nil {
                scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                    self?.handleScrollEvent(event)
                    return event
                }
            } else if window == nil, let monitor = scrollMonitor {
                NSEvent.removeMonitor(monitor)
                scrollMonitor = nil
            }
        }

        deinit {
            if let monitor = scrollMonitor {
                NSEvent.removeMonitor(monitor)
            }
        }

        private func handleScrollEvent(_ event: NSEvent) {
            guard let win = window, event.window === win else { return }
            let localPt = convert(event.locationInWindow, from: nil)
            guard bounds.contains(localPt) else { return }

            if event.phase == .began {
                accumulatedX = 0
                didTriggerForGesture = false
            }
            if event.phase == .ended || event.phase == .cancelled {
                accumulatedX = 0
                didTriggerForGesture = false
                return
            }
            guard !didTriggerForGesture else { return }

            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY
            guard abs(dx) > abs(dy) else { return }

            accumulatedX += dx
            let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 36.0 : 2.5
            if abs(accumulatedX) >= threshold {
                didTriggerForGesture = true
                accumulatedX = 0
                onSwipe?()
            }
        }
    }
}

/// AppKit drag layer placed on the outer iPod chassis behind interactive controls so NSWindow moves smoothly.
private struct WindowDragArea: NSViewRepresentable {
    let onDoubleClick: () -> Void
    let onDragEnded: () -> Void

    func makeNSView(context: Context) -> DragAreaNSView {
        let view = DragAreaNSView()
        view.onDoubleClick = onDoubleClick
        view.onDragEnded = onDragEnded
        return view
    }

    func updateNSView(_ nsView: DragAreaNSView, context: Context) {
        nsView.onDoubleClick = onDoubleClick
        nsView.onDragEnded = onDragEnded
    }

    final class DragAreaNSView: NSView {
        var onDoubleClick: (() -> Void)?
        var onDragEnded: (() -> Void)?
        private var initialWindowOrigin: NSPoint?
        private var initialMouseLocation: NSPoint?
        private var didDrag = false

        override var mouseDownCanMoveWindow: Bool { false }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let pt = convert(point, from: superview)
            // Never intercept clicks/drags inside the 200x200 Click Wheel or the 200x130 LCD screen
            if hypot(pt.x - 110, pt.y - 110) <= 100 {
                return nil
            }
            if CGRect(x: 10, y: 220, width: 200, height: 130).contains(pt) {
                return nil
            }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                initialWindowOrigin = nil
                initialMouseLocation = nil
                didDrag = false
                onDoubleClick?()
                return
            }
            initialWindowOrigin = window?.frame.origin
            initialMouseLocation = NSEvent.mouseLocation
            didDrag = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let win = window,
                  let startOrigin = initialWindowOrigin,
                  let startMouse = initialMouseLocation else { return }
            let cur = NSEvent.mouseLocation
            let dx = cur.x - startMouse.x
            let dy = cur.y - startMouse.y
            if abs(dx) > 1 || abs(dy) > 1 {
                didDrag = true
            }
            win.setFrameOrigin(NSPoint(x: startOrigin.x + dx, y: startOrigin.y + dy))
        }

        override func mouseUp(with event: NSEvent) {
            let wasDrag = didDrag
            initialWindowOrigin = nil
            initialMouseLocation = nil
            didDrag = false
            if wasDrag {
                onDragEnded?()
            }
        }
    }
}

/// Captures two-finger scroll wheel events on the Click Wheel for volume / menu / scrub ticks.
private struct ScrollWheelCatcher: NSViewRepresentable {
    let onStep: (Int, Bool) -> Void

    func makeNSView(context: Context) -> ScrollCatcherNSView {
        let view = ScrollCatcherNSView()
        view.onStep = onStep
        return view
    }

    func updateNSView(_ nsView: ScrollCatcherNSView, context: Context) {
        nsView.onStep = onStep
    }

    final class ScrollCatcherNSView: NSView {
        var onStep: ((Int, Bool) -> Void)?
        private var accumulatedDelta: CGFloat = 0
        private var scrollMonitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? {
            return nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil && scrollMonitor == nil {
                scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                    self?.handleScrollWheel(event)
                    return event
                }
            } else if window == nil, let monitor = scrollMonitor {
                NSEvent.removeMonitor(monitor)
                scrollMonitor = nil
            }
        }

        deinit {
            if let monitor = scrollMonitor {
                NSEvent.removeMonitor(monitor)
            }
        }

        private func handleScrollWheel(_ event: NSEvent) {
            guard let win = window, event.window === win else { return }
            let loc = convert(event.locationInWindow, from: nil)
            guard bounds.contains(loc), hypot(loc.x - bounds.midX, loc.y - bounds.midY) <= min(bounds.width, bounds.height) / 2 else {
                return
            }

            if event.phase == .began {
                accumulatedDelta = 0
            }

            let rx = loc.x - bounds.midX
            let ry = loc.y - bounds.midY
            let radius = hypot(rx, ry)

            let dx = event.scrollingDeltaX
            let dy = -event.scrollingDeltaY

            let delta: CGFloat
            if radius > 16 {
                let tx = ry / radius
                let ty = -rx / radius
                let tangential = dx * tx + dy * ty
                if abs(tangential) > 0.05 {
                    delta = tangential
                } else {
                    delta = abs(event.scrollingDeltaY) >= abs(dx) ? event.scrollingDeltaY : dx
                }
            } else {
                delta = abs(event.scrollingDeltaY) >= abs(dx) ? event.scrollingDeltaY : dx
            }

            accumulatedDelta += delta
            let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 12.0 : 1.2

            while abs(accumulatedDelta) >= threshold {
                let step = accumulatedDelta > 0 ? 1 : -1
                accumulatedDelta -= CGFloat(step) * threshold
                let isOption = event.modifierFlags.contains(.option)
                onStep?(step, isOption)
            }
        }
    }
}

// MARK: - Color Hex Helper

private extension Color {
    init(hex: UInt32) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}
