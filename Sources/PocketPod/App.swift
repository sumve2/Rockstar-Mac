import AppKit
import Combine
import SwiftUI

@main
struct PocketPodMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?

    private var statusItem: NSStatusItem!
    private var panel: NSPanel!
    private let media = MediaBridge()
    private let settings = PodSettings()
    private lazy var voice = VoiceController(media: media)
    private var cancellables = Set<AnyCancellable>()

    private var sleepKeyMonitor: Any?
    private var wasMediaPlaying = false
    private let fullSize = NSSize(width: 248, height: 388)

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        voice.onListeningStateChanged = { [weak self] isStart in
            guard let self else { return }
            ClickSoundPlayer.shared.playVoiceCue(isStart: isStart, muted: self.settings.isSoundMuted)
        }
        voice.onStartFocusMode = { [weak self] in
            self?.settings.startFocusTimer()
            self?.media.showBanner("FOCUS 25:00", durationSeconds: 2.0)
        }
        voice.onStopFocusMode = { [weak self] in
            self?.settings.stopFocusTimer()
            self?.media.showBanner("FOCUS STOPPED", durationSeconds: 1.8)
        }
        settings.onFocusFinished = { [weak self] in
            self?.media.showBanner("FOCUS DONE!", durationSeconds: 3.5)
        }
        settings.onSleepToMenuBar = { [weak self] in
            self?.sleepToMenuBar()
        }

        setupPanel()
        setupStatusItem()
        installSleepKeyMonitor()
        installURLHandler()
        observeSettings()
        voice.warmUpAtLaunch()
        panel.orderFrontRegardless()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            handleIncomingURL(url)
        }
    }

    private func installURLHandler() {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    @objc private func handleGetURLEvent(_ event: NSAppleEventDescriptor, withReplyEvent replyEvent: NSAppleEventDescriptor) {
        guard let urlString = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: urlString) else {
            return
        }
        handleIncomingURL(url)
    }

    private func handleIncomingURL(_ url: URL) {
        guard url.scheme?.lowercased() == "rockstar" else { return }
        if url.host?.lowercased() == "wake" || url.path.lowercased() == "/wake" {
            wakeAndPresentFront()
            (VoiceController.shared ?? voice).startListening(autoStopAfter: 5.0)
        }
    }

    func sleepToMenuBar() {
        guard !settings.isSleepingInMenuBar else { return }
        settings.isSleepingInMenuBar = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1
                self.rebuildStatusMenu()
            }
        })
    }

    func wakeFromMenuBar() {
        guard settings.isSleepingInMenuBar || !panel.isVisible else { return }
        settings.isSleepingInMenuBar = false
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        ClickSoundPlayer.shared.playWakeClick(muted: settings.isSoundMuted)
        rebuildStatusMenu()
    }

    /// Unhides from menu bar and brings PocketPod to the front.
    func wakeAndPresentFront() {
        if settings.isSleepingInMenuBar || !panel.isVisible {
            wakeFromMenuBar()
        }
        panel.orderFrontRegardless()
    }

    private func installSleepKeyMonitor() {
        sleepKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let cmdOnly = event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command
            if cmdOnly && (event.keyCode == 4 || event.keyCode == 13) { // Cmd+H or Cmd+W
                Task { @MainActor in
                    self.sleepToMenuBar()
                }
                return nil
            }
            return event
        }
    }

    private func setupPanel() {
        let origin = initialPanelOrigin(for: fullSize)

        let floatingPanel = NSPanel(
            contentRect: NSRect(origin: origin, size: fullSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        floatingPanel.level = .floating
        floatingPanel.isFloatingPanel = true
        floatingPanel.isMovable = true
        floatingPanel.isMovableByWindowBackground = false
        floatingPanel.backgroundColor = .clear
        floatingPanel.isOpaque = false
        floatingPanel.hasShadow = true
        floatingPanel.hidesOnDeactivate = false
        floatingPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let rootView = IPodView(media: media, settings: settings, voice: voice)
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        hostingView.sizingOptions = []
        hostingView.frame = NSRect(origin: .zero, size: fullSize)
        floatingPanel.contentView = hostingView

        self.panel = floatingPanel
    }

    private func initialPanelOrigin(for size: NSSize) -> NSPoint {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            return NSPoint(x: 200, y: 200)
        }
        let visible = screen.visibleFrame
        let x = visible.maxX - size.width - 24
        let y = visible.maxY - size.height - 24
        return NSPoint(x: x, y: y)
    }

    // MARK: - Menu Bar

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            let symbol = NSImage(systemSymbolName: "ipod", accessibilityDescription: "Rockstar")
                ?? NSImage(systemSymbolName: "hifispeaker.fill", accessibilityDescription: "Rockstar")
            let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
            let configured = symbol?.withSymbolConfiguration(config)
            configured?.isTemplate = true
            button.image = configured
        }
        updateStatusItemDisplay()
        rebuildStatusMenu()
    }

    private func updateStatusItemDisplay() {
        guard let button = statusItem?.button else { return }
        let hasValidTrack = media.isPlaying
            && media.activePlayer != .none
            && !media.trackTitle.isEmpty
            && media.trackTitle != "No Media Playing"

        if settings.showTrackInMenuBar && hasValidTrack {
            let hasArtist = !media.artist.isEmpty && media.artist != "Open Spotify, Music, or YouTube"
            let raw = hasArtist ? "\(media.trackTitle) – \(media.artist)" : media.trackTitle
            let truncated = raw.count > 32 ? String(raw.prefix(31)) + "…" : raw
            statusItem.length = NSStatusItem.variableLength
            button.imagePosition = .imageLeading
            button.title = " " + truncated
        } else {
            statusItem.length = NSStatusItem.squareLength
            button.imagePosition = .imageOnly
            button.title = ""
        }
    }

    private func observeSettings() {
        settings.$colorway
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildStatusMenu()
            }
            .store(in: &cancellables)

        settings.$isSoundMuted
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildStatusMenu()
            }
            .store(in: &cancellables)

        media.$pinnedPlayer
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildStatusMenu()
            }
            .store(in: &cancellables)

        voice.$triggerMode
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildStatusMenu()
            }
            .store(in: &cancellables)

        voice.$customShortcutDisplay
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildStatusMenu()
            }
            .store(in: &cancellables)

        voice.$isRecordingShortcut
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildStatusMenu()
            }
            .store(in: &cancellables)

        settings.$autoWakeOnPlayback
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildStatusMenu()
            }
            .store(in: &cancellables)

        settings.$showTrackInMenuBar
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusItemDisplay()
                self?.rebuildStatusMenu()
            }
            .store(in: &cancellables)

        media.$isPlaying
            .receive(on: RunLoop.main)
            .sink { [weak self] playing in
                guard let self else { return }
                let transitionedToPlaying = !self.wasMediaPlaying && playing
                self.wasMediaPlaying = playing
                if transitionedToPlaying && self.settings.isSleepingInMenuBar && self.settings.autoWakeOnPlayback {
                    self.wakeFromMenuBar()
                }
                self.updateStatusItemDisplay()
            }
            .store(in: &cancellables)

        media.$trackTitle
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusItemDisplay()
            }
            .store(in: &cancellables)

        media.$artist
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusItemDisplay()
            }
            .store(in: &cancellables)

        media.$activePlayer
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusItemDisplay()
            }
            .store(in: &cancellables)

        // In Menu-Bar Ghost Mode (isSleepingInMenuBar), Fn voice commands run silently without waking the window.
    }

    private func rebuildStatusMenu() {
        let menu = NSMenu()

        let toggleItem = NSMenuItem(
            title: settings.isSleepingInMenuBar || !panel.isVisible ? "Show Rockstar" : "Hide Rockstar",
            action: #selector(togglePanel),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        let showTrackItem = NSMenuItem(
            title: "Show Track in Menu Bar",
            action: #selector(toggleShowTrackInMenuBar),
            keyEquivalent: ""
        )
        showTrackItem.target = self
        showTrackItem.state = settings.showTrackInMenuBar ? .on : .off
        menu.addItem(showTrackItem)

        let autoWakeItem = NSMenuItem(
            title: "Auto-Wake When Music Plays",
            action: #selector(toggleAutoWake),
            keyEquivalent: ""
        )
        autoWakeItem.target = self
        autoWakeItem.state = settings.autoWakeOnPlayback ? .on : .off
        menu.addItem(autoWakeItem)

        menu.addItem(.separator())

        // Chassis Finish submenu
        let colorwayMenu = NSMenu()
        for option in PodColorway.allCases {
            let item = NSMenuItem(
                title: option.rawValue,
                action: #selector(selectColorway(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = option.rawValue
            item.state = (settings.colorway == option) ? .on : .off
            colorwayMenu.addItem(item)
        }
        let colorwayParent = NSMenuItem(title: "Chassis Finish", action: nil, keyEquivalent: "")
        colorwayParent.submenu = colorwayMenu
        menu.addItem(colorwayParent)

        // Voice Trigger submenu
        let voiceMenu = NSMenu()
        for mode in VoiceTriggerMode.allCases {
            let title: String
            if mode == .custom {
                if voice.isRecordingShortcut {
                    title = "Listening for key... (Press Esc to cancel)"
                } else if voice.triggerMode == .custom {
                    title = voice.customShortcutDisplay
                } else {
                    title = mode.rawValue
                }
            } else {
                title = mode.rawValue
            }
            let item = NSMenuItem(
                title: title,
                action: #selector(selectVoiceShortcut(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (voice.triggerMode == mode) ? .on : .off
            voiceMenu.addItem(item)
        }
        let voiceParent = NSMenuItem(title: "Voice Trigger", action: nil, keyEquivalent: "")
        voiceParent.submenu = voiceMenu
        menu.addItem(voiceParent)

        let soundItem = NSMenuItem(
            title: "Click Wheel Sound",
            action: #selector(toggleMuteSound),
            keyEquivalent: ""
        )
        soundItem.target = self
        soundItem.state = settings.isSoundMuted ? .off : .on
        menu.addItem(soundItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Rockstar", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    // MARK: - Menu Actions

    @objc private func togglePanel() {
        if settings.isSleepingInMenuBar || !panel.isVisible {
            wakeFromMenuBar()
        } else {
            sleepToMenuBar()
        }
    }

    @objc private func toggleAutoWake() {
        settings.autoWakeOnPlayback.toggle()
    }

    @objc private func toggleShowTrackInMenuBar() {
        settings.showTrackInMenuBar.toggle()
    }

    @objc private func selectColorway(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let colorway = PodColorway(rawValue: raw) else { return }
        settings.colorway = colorway
    }

    @objc private func selectVoiceShortcut(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = VoiceTriggerMode(rawValue: raw) else { return }
        if mode == .custom {
            voice.beginInlineShortcutCapture()
        } else {
            voice.triggerMode = mode
        }
    }

    @objc private func toggleMuteSound() {
        settings.isSoundMuted.toggle()
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}
