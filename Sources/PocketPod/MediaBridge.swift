import AppKit
import ApplicationServices
import Foundation

/// Supported media playback sources controlled by PocketPod.
enum MediaPlayer: String, CaseIterable, Identifiable {
    case spotify = "SPOTIFY"
    case music = "MUSIC"
    case youtube = "YOUTUBE"
    case none = "ROCKSTAR"

    var id: String { rawValue }
}

/// Centralized, deduplicated, in-memory cached artwork loader for Now Playing, Up Next, and Cover Flow.
@MainActor
final class ArtworkLoader: ObservableObject {
    static let shared = ArtworkLoader()

    private let cache = NSCache<NSString, NSImage>()
    private var inFlight: [String: Task<NSImage?, Never>] = [:]
    private var resolvedURLs: [String: String] = [:]

    private init() {
        cache.countLimit = 120
    }

    static func cacheKey(title: String, artist: String, urlString: String? = nil) -> String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let a = artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !t.isEmpty && t != "no media playing" {
            return "\(t)|\(a)"
        }
        return urlString ?? ""
    }

    static func normalizeArtworkURL(_ raw: String?, videoId: String? = nil) -> String? {
        if let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if normalized.hasPrefix("http") {
                normalized = normalized.replacingOccurrences(
                    of: #"=w\d+-h\d+[^\s&]*"#,
                    with: "=w544-h544-l90-rj",
                    options: .regularExpression
                )
                return normalized
            }
        }
        if let videoId, !videoId.isEmpty {
            return "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg"
        }
        return nil
    }

    func image(forKey key: String) -> NSImage? {
        guard !key.isEmpty else { return nil }
        return cache.object(forKey: key as NSString)
    }

    func image(for track: QueueTrack) -> NSImage? {
        let key = Self.cacheKey(title: track.title, artist: track.artist, urlString: track.artworkURL)
        return image(forKey: key)
    }

    @discardableResult
    func loadArtwork(
        urlString: String?,
        title: String,
        artist: String,
        videoId: String? = nil,
        player: MediaPlayer = .none
    ) async -> NSImage? {
        let key = Self.cacheKey(title: title, artist: artist, urlString: urlString)
        guard !key.isEmpty else { return nil }
        if let existing = cache.object(forKey: key as NSString) {
            return existing
        }
        if let existingTask = inFlight[key] {
            return await existingTask.value
        }

        let normalizedURL = Self.normalizeArtworkURL(urlString ?? resolvedURLs[key], videoId: videoId)
        let task = Task<NSImage?, Never> { [weak self] in
            let loaded: (image: NSImage, resolvedURL: String?)? = await Task.detached(priority: .utility) {
                if let normalizedURL, let url = URL(string: normalizedURL),
                   let data = try? Data(contentsOf: url),
                   let img = NSImage(data: data) {
                    return (img, normalizedURL)
                }
                if player == .music, let appleImg = MediaBridge.fetchAppleMusicArtwork() {
                    return (appleImg, nil)
                }
                if let itunesURLString = await MediaBridge.fetchITunesArtworkURL(title: title, artist: artist),
                   let itunesURL = URL(string: itunesURLString),
                   let data = try? Data(contentsOf: itunesURL),
                   let img = NSImage(data: data) {
                    return (img, itunesURLString)
                }
                return nil
            }.value

            guard let self else { return loaded?.image }
            self.inFlight.removeValue(forKey: key)
            if let loaded {
                self.cache.setObject(loaded.image, forKey: key as NSString)
                if let resolved = loaded.resolvedURL {
                    self.resolvedURLs[key] = resolved
                }
                self.objectWillChange.send()
                return loaded.image
            }
            return nil
        }

        inFlight[key] = task
        return await task.value
    }

    func prefetch(tracks: [QueueTrack]) {
        for track in tracks {
            let key = Self.cacheKey(title: track.title, artist: track.artist, urlString: track.artworkURL)
            guard !key.isEmpty, cache.object(forKey: key as NSString) == nil, inFlight[key] == nil else {
                continue
            }
            Task { [weak self] in
                _ = await self?.loadArtwork(
                    urlString: track.artworkURL,
                    title: track.title,
                    artist: track.artist,
                    player: track.source
                )
            }
        }
    }
}

/// Upcoming or recent track item for Up Next queue and 3D Cover Flow.
struct QueueTrack: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let artist: String
    var artworkURL: String?
    let index: Int
    let source: MediaPlayer
}

/// Snapshot of the currently active media track and player state.
struct MediaSnapshot {
    var player: MediaPlayer
    var isPlaying: Bool
    var title: String
    var artist: String
    var position: Double
    var duration: Double
    var volume: Int
    var artworkURLString: String?
    var trackCacheKey: String
    var queue: [QueueTrack] = []
}

/// Bridges PocketPod UI actions to Spotify, Apple Music, and Google Chrome YouTube tabs via osascript.
@MainActor
final class MediaBridge: ObservableObject {
    @Published var activePlayer: MediaPlayer = .none
    @Published var isPlaying: Bool = false
    @Published var trackTitle: String = "No Media Playing"
    @Published var artist: String = "Open Spotify, Music, or YouTube"
    @Published var position: Double = 0
    @Published var interpolatedPosition: Double = 0
    @Published var duration: Double = 0
    @Published var volume: Int = 50
    @Published var statusBanner: String?
    @Published var pinnedPlayer: MediaPlayer? = nil
    @Published var albumArt: NSImage? = nil
    @Published var isYouTubeMusicTabActive: Bool = false
    @Published var currentLyricLine: String? = nil
    @Published var lyricsLines: [String] = []
    @Published var currentLyricIndex: Int? = nil
    @Published var lyricsSyncOffset: Double = 0.0
    @Published var showSourceBadge: Bool = false
    @Published var upNextQueue: [QueueTrack] = []
    @Published var recentTracks: [QueueTrack] = []

    /// Combined deduplicated tracks for 3D Cover Flow (current/upNext + recent session history).
    var coverFlowTracks: [QueueTrack] {
        var combined: [QueueTrack] = []
        var seen = Set<String>()
        func appendUnique(_ track: QueueTrack) {
            let key = "\(track.title.lowercased())|\(track.artist.lowercased())"
            guard !track.title.isEmpty,
                  track.title != "No Media Playing",
                  track.title != "YouTube Music",
                  track.title != "YouTube",
                  !seen.contains(key) else { return }
            seen.insert(key)
            combined.append(track)
        }
        for t in upNextQueue { appendUnique(t) }
        for t in recentTracks { appendUnique(t) }
        return combined
    }

    private var pollTimer: Timer?
    private var interpolationTimer: Timer?
    private var sourceBadgeTask: Task<Void, Never>?
    private var bannerClearTask: Task<Void, Never>?
    private var activeYouTubeBrowser: BrowserTarget?
    private var isPolling = false
    private var currentArtworkKey: String = ""
    private var artworkCache: [String: NSImage] = [:]
    private var preDuckVolume: Double? = nil
    private var preDuckTarget: MediaPlayer? = nil
    private var syncedLyrics: [(time: Double, text: String)] = []
    private var currentLyricsKey: String = ""
    private struct LyricsPayload {
        let synced: [(time: Double, text: String)]
        let plainLines: [String]
    }
    private var lyricsCache: [String: LyricsPayload] = [:]
    private var lastValidYouTubeTitle: String = ""
    private var lastValidYouTubeArtist: String = ""
    private var queueArtworkCache: [String: String] = [:]
    private var pendingQueueArtworkKeys: Set<String> = []

    private nonisolated static let sep = "|||"
    private nonisolated static let musicArtPath = "/tmp/rockstar_music_art.img"

    private enum BrowserTarget: String, CaseIterable {
        case chrome = "Google Chrome"
        case safari = "Safari"

        var isSafari: Bool { self == .safari }
    }

    init() {
        requestAutomationPermissions()
        startPolling()
    }

    deinit {
        pollTimer?.invalidate()
        interpolationTimer?.invalidate()
    }

    /// Prompts macOS for Automation permission on running target apps instead of failing silently.
    private func requestAutomationPermissions() {
        let targets = [
            "com.spotify.client",
            "com.apple.Music",
            "com.google.Chrome"
        ]
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))

        Task.detached(priority: .utility) {
            for bundleID in targets where running.contains(bundleID) {
                let targetDesc = NSAppleEventDescriptor(bundleIdentifier: bundleID)
                _ = AEDeterminePermissionToAutomateTarget(
                    targetDesc.aeDesc,
                    typeWildCard,
                    typeWildCard,
                    true
                )
            }
        }
    }

    func startPolling() {
        pollTimer?.invalidate()
        refreshState()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshState()
            }
        }
        startInterpolationTimer()
    }

    private func startInterpolationTimer() {
        interpolationTimer?.invalidate()
        interpolationTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isPlaying else { return }
                let next = self.interpolatedPosition + 0.15
                self.interpolatedPosition = self.duration > 0 ? min(self.duration, next) : next
                self.updateCurrentLyric(for: self.interpolatedPosition)
            }
        }
    }

    func adjustLyricsSyncOffset(by delta: Double) {
        let raw = lyricsSyncOffset + delta
        let rounded = (raw * 2.0).rounded() / 2.0
        lyricsSyncOffset = max(-15.0, min(15.0, rounded))
        updateCurrentLyric(for: interpolatedPosition)
    }

    func refreshState() {
        guard !isPolling else { return }
        isPolling = true

        let preferred = pinnedPlayer
        let currentActive = activePlayer

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Self.fetchBestSnapshot(
                    preferred: preferred,
                    previousPlayer: currentActive
                )
            }.value
            guard let self else { return }
            self.isPolling = false
            self.apply(result.snapshot, browser: result.browser)
        }
    }

    // MARK: - Playback Controls

    func togglePlayPause() {
        let target = resolvedTargetPlayer()
        let optimisticPlaying = !isPlaying
        if target != .none {
            isPlaying = optimisticPlaying
            showBanner(optimisticPlaying ? "▶ PLAY" : "❚❚ PAUSE")
        } else {
            showBanner("PLAY/PAUSE")
        }

        let browser = resolvedBrowser(for: target)
        Task { [weak self] in
            if optimisticPlaying {
                await Task.detached(priority: .userInitiated) {
                    Self.pauseAllExcept(target, activeBrowser: browser)
                }.value
            }
            let err = await Task.detached(priority: .userInitiated) {
                Self.executePlayPause(for: target, browser: browser)
            }.value
            if let err, self?.activePlayer == MediaPlayer.none { self?.artist = err }
            try? await Task.sleep(nanoseconds: 180_000_000)
            self?.refreshState()
        }
    }

    func nextTrack(target explicitTarget: MediaPlayer? = nil) {
        let target = resolvedTargetPlayer(explicitTarget)
        showBanner("▶| NEXT")

        let browser = resolvedBrowser(for: target)
        Task { [weak self] in
            let err = await Task.detached(priority: .userInitiated) {
                Self.executeNext(for: target, browser: browser)
            }.value
            if let err, self?.activePlayer == MediaPlayer.none { self?.artist = err }
            try? await Task.sleep(nanoseconds: 250_000_000)
            self?.refreshState()
        }
    }

    func previousTrack(target explicitTarget: MediaPlayer? = nil) {
        let target = resolvedTargetPlayer(explicitTarget)
        showBanner("|◀ PREV")

        let browser = resolvedBrowser(for: target)
        Task { [weak self] in
            let err = await Task.detached(priority: .userInitiated) {
                Self.executePrevious(for: target, browser: browser)
            }.value
            if let err, self?.activePlayer == MediaPlayer.none { self?.artist = err }
            try? await Task.sleep(nanoseconds: 250_000_000)
            self?.refreshState()
        }
    }

    func seek(by delta: Double, target explicitTarget: MediaPlayer? = nil) {
        let target = resolvedTargetPlayer(explicitTarget)
        if target != .none {
            let clamped = max(0, min(duration > 0 ? duration : position + max(0, delta), position + delta))
            position = clamped
            interpolatedPosition = clamped
            updateCurrentLyric(for: clamped)
        }
        let sign = delta >= 0 ? ">>" : "<<"
        showBanner("\(sign) \(Int(abs(delta)))s")

        let browser = resolvedBrowser(for: target)
        Task { [weak self] in
            let err = await Task.detached(priority: .userInitiated) {
                Self.executeSeek(for: target, delta: delta, browser: browser)
            }.value
            if let err, self?.activePlayer == MediaPlayer.none { self?.artist = err }
            try? await Task.sleep(nanoseconds: 180_000_000)
            self?.refreshState()
        }
    }

    func seek(to seconds: Double, target explicitTarget: MediaPlayer? = nil) {
        let target = resolvedTargetPlayer(explicitTarget)
        let clamped = max(0, duration > 0 ? min(duration, seconds) : seconds)
        if target != .none {
            position = clamped
            interpolatedPosition = clamped
            updateCurrentLyric(for: clamped)
        }

        let browser = resolvedBrowser(for: target)
        Task { [weak self] in
            let err = await Task.detached(priority: .userInitiated) {
                Self.executeSeekTo(for: target, seconds: clamped, browser: browser)
            }.value
            if let err, self?.activePlayer == MediaPlayer.none { self?.artist = err }
            try? await Task.sleep(nanoseconds: 180_000_000)
            self?.refreshState()
        }
    }

    func playQueueTrack(_ track: QueueTrack) {
        if track.source == .youtube && isYouTubeMusicTabActive && track.index >= 0 {
            let browser = resolvedBrowser(for: .youtube)
            let idx = track.index
            showBanner("PLAYING QUEUE")
            Task { [weak self] in
                await Task.detached(priority: .userInitiated) {
                    let js = """
                    (function(){
                      var items = document.querySelectorAll('ytmusic-player-queue-item');
                      var item = items[\(idx)];
                      if(!item) return;
                      var btn = item.querySelector('ytmusic-play-button-renderer, #play-button, button');
                      if(btn) { btn.click(); } else { item.click(); }
                    })()
                    """
                    if let browser { _ = Self.runBrowserJS(js, browser: browser) }
                }.value
                try? await Task.sleep(nanoseconds: 350_000_000)
                self?.refreshState()
            }
        } else {
            let target: MediaPlayer = track.source != .none ? track.source : (activePlayer != .none ? activePlayer : .spotify)
            let query = track.artist.isEmpty ? track.title : "\(track.title) \(track.artist)"
            searchAndPlay(query: query, on: target, preferYTMusic: isYouTubeMusicTabActive)
        }
    }

    func seekToStart(target explicitTarget: MediaPlayer? = nil) {
        let target = resolvedTargetPlayer(explicitTarget)
        if target != .none {
            position = 0
            interpolatedPosition = 0
            updateCurrentLyric(for: 0)
        }
        showBanner("|◀ RESTART")

        let browser = resolvedBrowser(for: target)
        Task { [weak self] in
            let err = await Task.detached(priority: .userInitiated) {
                Self.executeSeekToStart(for: target, browser: browser)
            }.value
            if let err, self?.activePlayer == MediaPlayer.none { self?.artist = err }
            try? await Task.sleep(nanoseconds: 180_000_000)
            self?.refreshState()
        }
    }

    func setPlayback(playing: Bool, target explicitTarget: MediaPlayer? = nil) {
        let target = resolvedTargetPlayer(explicitTarget)
        if explicitTarget == nil || explicitTarget == activePlayer {
            isPlaying = playing
        }
        showBanner(playing ? "▶ PLAY" : "❚❚ PAUSE")

        let browser = resolvedBrowser(for: target)
        Task { [weak self] in
            if playing {
                await Task.detached(priority: .userInitiated) {
                    Self.pauseAllExcept(target, activeBrowser: browser)
                }.value
            }
            let err = await Task.detached(priority: .userInitiated) {
                Self.executeSetPlayback(for: target, playing: playing, browser: browser)
            }.value
            if let err, self?.activePlayer == MediaPlayer.none { self?.artist = err }
            try? await Task.sleep(nanoseconds: 180_000_000)
            self?.refreshState()
        }
    }

    func adjustVolume(by delta: Int, target explicitTarget: MediaPlayer? = nil) {
        let target = resolvedTargetPlayer(explicitTarget)
        let baseVolume = preDuckVolume ?? Double(volume)
        let nextVol = max(0, min(100, Int(baseVolume.rounded()) + delta))
        setVolume(nextVol, target: target)
    }

    func setVolume(_ newVolume: Int, target explicitTarget: MediaPlayer? = nil) {
        let target = resolvedTargetPlayer(explicitTarget)
        guard target != .none else { return }

        // User/voice explicitly changed volume; clear preDuckVolume so restoreVolume() won't overwrite it
        preDuckVolume = nil
        preDuckTarget = nil

        let clamped = max(0, min(100, newVolume))
        volume = clamped
        showBanner("VOL \(clamped)%")

        let browser = resolvedBrowser(for: target)
        Task.detached(priority: .userInitiated) {
            _ = Self.executeSetVolume(for: target, volume: clamped, browser: browser)
        }
    }

    /// Saves the active player's volume (0...100) only if not already ducked, and drops it to 15 (or 0.15 on YouTube).
    func duckVolume() {
        guard preDuckVolume == nil else { return }
        let target = resolvedTargetPlayer()
        guard target != .none else { return }

        preDuckVolume = Double(volume)
        preDuckTarget = target
        volume = 15

        let browser = resolvedBrowser(for: target)
        Task { [weak self] in
            let liveVol = await Task.detached(priority: .userInitiated) {
                Self.executeDuckVolume(for: target, browser: browser)
            }.value
            if let self, let liveVol, self.preDuckVolume != nil {
                self.preDuckVolume = liveVol
            }
        }
    }

    /// Restores the volume saved before duckVolume() was called, then clears preDuckVolume.
    func restoreVolume() {
        guard let saved = preDuckVolume else { return }
        let target = preDuckTarget ?? resolvedTargetPlayer()
        preDuckVolume = nil
        preDuckTarget = nil
        guard target != .none else { return }

        let restoredInt = max(0, min(100, Int(saved.rounded())))
        volume = restoredInt
        let browser = resolvedBrowser(for: target)
        Task.detached(priority: .userInitiated) {
            Self.executeRestoreVolume(for: target, savedVolume: saved, browser: browser)
        }
    }

    func showBanner(_ text: String, durationSeconds: Double = 1.2) {
        statusBanner = text
        bannerClearTask?.cancel()
        bannerClearTask = Task { [weak self] in
            let nanos = UInt64(max(0.4, durationSeconds) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            self?.statusBanner = nil
        }
    }

    // MARK: - Search & Liked Songs

    func playLikedSongs(on targetApp: MediaPlayer, preferYTMusic: Bool = false) {
        let badge: String
        switch targetApp {
        case .spotify: badge = "SPOTIFY"
        case .music: badge = "MUSIC"
        case .youtube: badge = preferYTMusic ? "YTM" : "YT"
        case .none: badge = "YTM"
        }
        showBanner("LIKED SONGS [\(badge)]", durationSeconds: 2.8)

        let browserForSearch = resolvedBrowserForSearch()

        Task { [weak self] in
            await Task.detached(priority: .userInitiated) {
                Self.pauseAllExcept(targetApp, activeBrowser: nil)

                switch targetApp {
                case .spotify:
                    let script = """
                    tell application "Spotify"
                        try
                            play track "spotify:collection:tracks"
                        on error
                            play
                        end try
                    end tell
                    """
                    _ = Self.runOsascript(script)

                case .music:
                    let script = """
                    tell application "Music"
                        try
                            play playlist "Favorite Songs"
                            return "ok"
                        end try
                        try
                            play playlist "Loved"
                            return "ok"
                        end try
                        try
                            play (first track of library playlist 1 whose favorited is true)
                            return "ok"
                        end try
                    end tell
                    return ""
                    """
                    _ = Self.runOsascript(script)

                case .youtube, .none:
                    Self.openAndAutoPlayBrowserYouTube(
                        urlString: "https://music.youtube.com/playlist?list=LM",
                        browser: browserForSearch,
                        isYTMusic: true,
                        isLikedPlaylist: true
                    )
                }
            }.value
            try? await Task.sleep(nanoseconds: 400_000_000)
            self?.refreshState()
        }
    }

    func searchAndPlay(query: String, on targetApp: MediaPlayer, preferYTMusic: Bool = false) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let badge: String
        switch targetApp {
        case .spotify: badge = "SPOTIFY"
        case .music: badge = "MUSIC"
        case .youtube: badge = preferYTMusic ? "YTM" : "YT"
        case .none: badge = "YTM"
        }
        let shortQuery = String(trimmed.prefix(12)).uppercased()
        if targetApp == .spotify {
            showBanner("LOOKUP: \(shortQuery)", durationSeconds: 4.5)
        } else {
            showBanner("SEARCH: \(shortQuery) [\(badge)]", durationSeconds: 2.8)
        }

        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
        let browserForSearch = resolvedBrowserForSearch()

        Task { [weak self] in
            await Task.detached(priority: .userInitiated) {
                Self.pauseAllExcept(targetApp, activeBrowser: nil)

                switch targetApp {
                case .spotify:
                    if let trackURI = await Self.resolveSpotifyTrackURI(encodedQuery: encoded) {
                        await MainActor.run {
                            self?.showBanner("PLAYING URI", durationSeconds: 2.0)
                        }
                        let res = Self.runOsascript(#"tell application "Spotify" to play track "\#(trackURI)""#)
                        if let err = res.error {
                            await MainActor.run {
                                self?.showBanner("ERR: \(err.prefix(16))", durationSeconds: 2.8)
                            }
                        }
                    } else {
                        await MainActor.run {
                            self?.showBanner("TRACK NOT FOUND", durationSeconds: 2.5)
                        }
                    }

                case .music:
                    let escaped = trimmed
                        .replacingOccurrences(of: "\\", with: "\\\\")
                        .replacingOccurrences(of: "\"", with: "\\\"")
                    let script = """
                    tell application "Music"
                        try
                            play (first track of library playlist 1 whose name contains "\(escaped)" or artist contains "\(escaped)")
                            return "ok"
                        on error
                            return "not_found"
                        end try
                    end tell
                    """
                    let res = Self.runOsascript(script)
                    if res.output != "ok" {
                        await MainActor.run {
                            self?.showBanner("NOT IN LIBRARY", durationSeconds: 2.5)
                        }
                    }

                case .youtube, .none:
                    if let videoId = await Self.resolveYouTubeVideoId(query: trimmed, preferYTMusic: preferYTMusic) {
                        let watchURL = preferYTMusic
                            ? "https://music.youtube.com/watch?v=\(videoId)"
                            : "https://www.youtube.com/watch?v=\(videoId)"
                        Self.openAndAutoPlayBrowserYouTube(
                            urlString: watchURL,
                            browser: browserForSearch,
                            isYTMusic: preferYTMusic,
                            isLikedPlaylist: false,
                            directWatchPlay: true,
                            spokenQuery: query
                        )
                    } else {
                        let targetURL = preferYTMusic
                            ? "https://music.youtube.com/search?q=\(encoded)"
                            : "https://www.youtube.com/results?search_query=\(encoded)"
                        Self.openAndAutoPlayBrowserYouTube(
                            urlString: targetURL,
                            browser: browserForSearch,
                            isYTMusic: preferYTMusic,
                            isLikedPlaylist: false,
                            directWatchPlay: false,
                            spokenQuery: query
                        )
                    }
                }
            }.value
            try? await Task.sleep(nanoseconds: 400_000_000)
            self?.refreshState()
        }
    }

    // MARK: - State Application & Artwork

    private func apply(_ snapshot: MediaSnapshot, browser: BrowserTarget?) {
        var resolved = snapshot
        if resolved.player == .youtube {
            let trimmed = resolved.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == "YouTube Music" || trimmed == "YouTube" {
                if !lastValidYouTubeTitle.isEmpty {
                    resolved.title = lastValidYouTubeTitle
                    if !lastValidYouTubeArtist.isEmpty {
                        resolved.artist = lastValidYouTubeArtist
                    }
                    resolved.trackCacheKey = "youtube|ytm|\(resolved.title)|\(resolved.artist)"
                }
            } else {
                lastValidYouTubeTitle = resolved.title
                lastValidYouTubeArtist = resolved.artist
            }
        }

        let prevPlayer = activePlayer
        let prevTitle = trackTitle

        activePlayer = resolved.player
        isPlaying = resolved.isPlaying
        trackTitle = resolved.title
        artist = resolved.artist
        position = resolved.position
        interpolatedPosition = resolved.position
        duration = resolved.duration
        volume = resolved.volume
        if resolved.player == .youtube {
            isYouTubeMusicTabActive = resolved.trackCacheKey.hasPrefix("youtube|ytm|")
        } else {
            isYouTubeMusicTabActive = false
        }
        if let browser {
            activeYouTubeBrowser = browser
        }

        if resolved.player != .none && (resolved.player != prevPlayer || resolved.title != prevTitle) {
            triggerTransientSourceBadge()
        } else if resolved.player == .none {
            showSourceBadge = false
        }

        updateArtworkIfNeeded(for: resolved)
        updateLyricsIfNeeded(for: resolved)
        updateCurrentLyric(for: interpolatedPosition)
        updateQueueAndRecents(for: resolved)
    }

    private func updateQueueAndRecents(for snapshot: MediaSnapshot) {
        let validTitle = !snapshot.title.isEmpty
            && snapshot.title != "No Media Playing"
            && snapshot.title != "YouTube Music"
            && snapshot.title != "YouTube"
        if snapshot.player != .none && validTitle {
            let currentItem = QueueTrack(
                id: "recent|\(snapshot.title.lowercased())|\(snapshot.artist.lowercased())",
                title: snapshot.title,
                artist: snapshot.artist,
                artworkURL: snapshot.artworkURLString,
                index: -1,
                source: snapshot.player
            )
            var updated = recentTracks.filter {
                !($0.title.caseInsensitiveCompare(currentItem.title) == .orderedSame
                  && $0.artist.caseInsensitiveCompare(currentItem.artist) == .orderedSame)
            }
            updated.insert(currentItem, at: 0)
            if updated.count > 12 { updated = Array(updated.prefix(12)) }
            if updated != recentTracks {
                recentTracks = updated
            }
        }

        if snapshot.player == .youtube && !snapshot.queue.isEmpty {
            if upNextQueue != snapshot.queue {
                upNextQueue = snapshot.queue
            }
        } else if snapshot.player == .spotify || snapshot.player == .music {
            let historyQueue = recentTracks.enumerated().map { idx, item in
                QueueTrack(
                    id: item.id,
                    title: item.title,
                    artist: item.artist,
                    artworkURL: item.artworkURL,
                    index: idx,
                    source: snapshot.player
                )
            }
            if upNextQueue != historyQueue {
                upNextQueue = historyQueue
            }
        } else if snapshot.player == .none && !upNextQueue.isEmpty {
            upNextQueue = []
        }
        resolveMissingQueueArtworkIfNeeded()
        ArtworkLoader.shared.prefetch(tracks: upNextQueue)
    }

    private func resolveMissingQueueArtworkIfNeeded() {
        let candidates = upNextQueue + recentTracks
        for track in candidates {
            if let existing = track.artworkURL, existing.hasPrefix("http") {
                continue
            }
            let key = "\(track.title.lowercased())|\(track.artist.lowercased())"
            if let cached = queueArtworkCache[key] {
                applyCachedArtwork(cached, forKey: key)
                continue
            }
            guard !pendingQueueArtworkKeys.contains(key),
                  !track.title.isEmpty,
                  track.title != "No Media Playing" else { continue }
            pendingQueueArtworkKeys.insert(key)

            let title = track.title
            let artist = track.artist
            Task { [weak self] in
                let artURL = await Self.fetchITunesArtworkURL(title: title, artist: artist)
                guard let self else { return }
                self.pendingQueueArtworkKeys.remove(key)
                if let artURL {
                    self.queueArtworkCache[key] = artURL
                    self.applyCachedArtwork(artURL, forKey: key)
                }
            }
        }
    }

    private func applyCachedArtwork(_ artURL: String, forKey key: String) {
        for i in upNextQueue.indices {
            let itemKey = "\(upNextQueue[i].title.lowercased())|\(upNextQueue[i].artist.lowercased())"
            if itemKey == key && upNextQueue[i].artworkURL != artURL {
                upNextQueue[i].artworkURL = artURL
            }
        }
        for i in recentTracks.indices {
            let itemKey = "\(recentTracks[i].title.lowercased())|\(recentTracks[i].artist.lowercased())"
            if itemKey == key && recentTracks[i].artworkURL != artURL {
                recentTracks[i].artworkURL = artURL
            }
        }
    }

    fileprivate nonisolated static func fetchITunesArtworkURL(title: String, artist: String) async -> String? {
        let cleanTitle = title.components(separatedBy: " | ").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? title
        let term = artist.isEmpty ? cleanTitle : "\(artist) \(cleanTitle)"
        guard let encoded = term.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://itunes.apple.com/search?term=\(encoded)&entity=song&limit=1") else {
            return nil
        }
        var req = URLRequest(url: url, timeoutInterval: 4.0)
        req.setValue("Rockstar/1.0", forHTTPHeaderField: "User-Agent")

        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]],
              let art100 = results.first?["artworkUrl100"] as? String,
              !art100.isEmpty else {
            return nil
        }
        return art100.replacingOccurrences(of: "100x100bb.jpg", with: "300x300bb.jpg")
    }

    private func triggerTransientSourceBadge() {
        showSourceBadge = true
        sourceBadgeTask?.cancel()
        sourceBadgeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.showSourceBadge = false
        }
    }

    private func updateLyricsIfNeeded(for snapshot: MediaSnapshot) {
        guard snapshot.player != .none,
              !snapshot.title.isEmpty,
              snapshot.title != "No Media Playing",
              snapshot.title != "Automation Error" else {
            currentLyricsKey = ""
            syncedLyrics = []
            lyricsLines = []
            currentLyricIndex = nil
            currentLyricLine = nil
            lyricsSyncOffset = 0.0
            return
        }

        let key = "\(snapshot.title)|\(snapshot.artist)"
        guard key != currentLyricsKey else { return }
        currentLyricsKey = key
        lyricsSyncOffset = 0.0

        if let cached = lyricsCache[key] {
            syncedLyrics = cached.synced
            lyricsLines = cached.synced.isEmpty ? cached.plainLines : cached.synced.map(\.text)
            if cached.synced.isEmpty {
                currentLyricIndex = nil
                currentLyricLine = cached.plainLines.first
            } else {
                updateCurrentLyric(for: snapshot.position)
            }
            return
        }

        syncedLyrics = []
        lyricsLines = []
        currentLyricIndex = nil
        currentLyricLine = nil
        let title = snapshot.title
        let artist = snapshot.artist
        let trackDuration = snapshot.duration

        Task { [weak self] in
            let payload = await Self.fetchLRCLIBLyrics(
                trackName: title,
                artistName: artist,
                duration: trackDuration
            )
            guard let self, self.currentLyricsKey == key else { return }
            self.lyricsCache[key] = payload
            self.syncedLyrics = payload.synced
            self.lyricsLines = payload.synced.isEmpty ? payload.plainLines : payload.synced.map(\.text)
            if payload.synced.isEmpty {
                self.currentLyricIndex = nil
                self.currentLyricLine = payload.plainLines.first
            } else {
                self.updateCurrentLyric(for: self.interpolatedPosition)
            }
        }
    }

    private func updateCurrentLyric(for currentPos: Double) {
        guard !syncedLyrics.isEmpty else {
            if !lyricsLines.isEmpty {
                if currentLyricIndex != nil { currentLyricIndex = nil }
                if currentLyricLine != lyricsLines.first { currentLyricLine = lyricsLines.first }
                return
            }
            if currentLyricLine != nil { currentLyricLine = nil }
            if currentLyricIndex != nil { currentLyricIndex = nil }
            return
        }
        // Predictive +0.65s lead offset + user sync trim
        let lookupTime = currentPos + lyricsSyncOffset + 0.65
        var activeIdx: Int?
        var activeText: String?
        for (idx, entry) in syncedLyrics.enumerated() {
            if entry.time <= lookupTime {
                activeIdx = idx
                activeText = entry.text
            } else {
                break
            }
        }
        if currentLyricIndex != activeIdx {
            currentLyricIndex = activeIdx
        }
        if currentLyricLine != activeText {
            currentLyricLine = activeText
        }
    }

    private nonisolated static func cleanTrackTitleForLyrics(_ raw: String) -> String {
        var clean = raw
        // Strip piped suffixes (| ...)
        if let pipeRange = clean.range(of: " | ") {
            clean = String(clean[..<pipeRange.lowerBound])
        }
        // Strip YouTube Music auto-channel "- Topic"
        clean = clean.replacingOccurrences(of: #"(?i)\s*-\s*Topic$"#, with: "", options: .regularExpression)
        // Strip (From "...") and anything inside (...) or [...]
        clean = clean.replacingOccurrences(of: #"\s*\([^\)]*\)"#, with: "", options: .regularExpression)
        clean = clean.replacingOccurrences(of: #"\s*\[[^\]]*\]"#, with: "", options: .regularExpression)
        // Strip feat. / ft. trailing credits
        clean = clean.replacingOccurrences(of: #"(?i)\s+(?:feat\.?|ft\.?)\s+.*$"#, with: "", options: .regularExpression)
        // Strip trailing remaster / live / acoustic / edit / from tags
        clean = clean.replacingOccurrences(
            of: #"(?i)\s*-\s*(?:remaster(?:ed)?|live|acoustic|radio edit|explicit|clean|official|from\s+).*$"#,
            with: "",
            options: .regularExpression
        )
        return clean.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func extractPrimaryArtist(_ raw: String) -> String {
        let cleaned = cleanTrackTitleForLyrics(raw)
        let separators = [",", "&", " feat.", " ft.", " featuring ", " x ", " X "]
        var first = cleaned
        for sep in separators {
            if let range = first.range(of: sep, options: .caseInsensitive) {
                let candidate = String(first[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty {
                    first = candidate
                }
            }
        }
        return first
    }

    private nonisolated static func fetchLRCLIBLyrics(
        trackName: String,
        artistName: String,
        duration: Double
    ) async -> LyricsPayload {
        let cleanTrack = cleanTrackTitleForLyrics(trackName)
        let primaryArtist = extractPrimaryArtist(artistName)
        guard !cleanTrack.isEmpty else { return LyricsPayload(synced: [], plainLines: []) }

        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=?:/")
        guard let encTrack = cleanTrack.addingPercentEncoding(withAllowedCharacters: allowed),
              let encArtist = primaryArtist.addingPercentEncoding(withAllowedCharacters: allowed) else {
            return LyricsPayload(synced: [], plainLines: [])
        }

        // Stage 1: /api/get?track_name=<cleanTitle>&artist_name=<primaryArtist>&duration=<sec>
        var getURLString = "https://lrclib.net/api/get?track_name=\(encTrack)&artist_name=\(encArtist)"
        if duration > 0 {
            getURLString += "&duration=\(Int(round(duration)))"
        }
        if let getURL = URL(string: getURLString),
           let payload = await queryLRCLIBGetEndpoint(url: getURL) {
            return payload
        }

        // Stage 2: /api/search?track_name=<cleanTitle>&artist_name=<primaryArtist>
        if let searchURL = URL(string: "https://lrclib.net/api/search?track_name=\(encTrack)&artist_name=\(encArtist)"),
           let payload = await queryLRCLIBSearchEndpoint(url: searchURL, targetDuration: duration) {
            return payload
        }

        // Stage 3: /api/search?q=<cleanTitle> (title-only fallback when YTM lists film/label instead of singer)
        if let titleOnlyURL = URL(string: "https://lrclib.net/api/search?q=\(encTrack)"),
           let payload = await queryLRCLIBSearchEndpoint(url: titleOnlyURL, targetDuration: duration) {
            return payload
        }

        return LyricsPayload(synced: [], plainLines: [])
    }

    private nonisolated static func queryLRCLIBGetEndpoint(url: URL) async -> LyricsPayload? {
        var req = URLRequest(url: url, timeoutInterval: 4.5)
        req.setValue("Rockstar/1.0", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let item = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        if let synced = item["syncedLyrics"] as? String,
           !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let parsed = parseLRC(synced)
            if !parsed.isEmpty {
                return LyricsPayload(synced: parsed, plainLines: [])
            }
        }
        if let plain = item["plainLyrics"] as? String {
            let lines = plain.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !lines.isEmpty {
                return LyricsPayload(synced: [], plainLines: lines)
            }
        }
        return nil
    }

    private nonisolated static func queryLRCLIBSearchEndpoint(url: URL, targetDuration: Double) async -> LyricsPayload? {
        var req = URLRequest(url: url, timeoutInterval: 4.5)
        req.setValue("Rockstar/1.0", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let results = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }

        let syncedItems = results.compactMap { item -> (synced: String, duration: Double?)? in
            guard let synced = item["syncedLyrics"] as? String,
                  !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return (synced, item["duration"] as? Double)
        }

        if !syncedItems.isEmpty {
            if targetDuration > 0,
               let best = syncedItems
                .compactMap({ entry -> (synced: String, diff: Double)? in
                    guard let dur = entry.duration else { return nil }
                    let diff = abs(dur - targetDuration)
                    return diff <= 4.0 ? (entry.synced, diff) : nil
                })
                .min(by: { $0.diff < $1.diff }) {
                return LyricsPayload(synced: parseLRC(best.synced), plainLines: [])
            }
            if let firstSynced = syncedItems.first?.synced {
                return LyricsPayload(synced: parseLRC(firstSynced), plainLines: [])
            }
        }

        // Fall back to plainLyrics displayed as clean scrollable lyrics if no synced LRC exists
        for item in results {
            if let plain = item["plainLyrics"] as? String {
                let lines = plain.components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if !lines.isEmpty {
                    return LyricsPayload(synced: [], plainLines: lines)
                }
            }
        }
        return nil
    }

    private nonisolated static func parseLRC(_ lrc: String) -> [(time: Double, text: String)] {
        var result: [(time: Double, text: String)] = []
        let pattern = #"\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?\]\s*(.*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        for rawLine in lrc.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let nsRange = NSRange(line.startIndex..., in: line)
            guard let match = regex.firstMatch(in: line, range: nsRange),
                  let minRange = Range(match.range(at: 1), in: line),
                  let secRange = Range(match.range(at: 2), in: line),
                  let textRange = Range(match.range(at: 4), in: line),
                  let mins = Double(line[minRange]),
                  let secs = Double(line[secRange]) else {
                continue
            }

            var frac = 0.0
            if match.range(at: 3).location != NSNotFound,
               let fracRange = Range(match.range(at: 3), in: line) {
                let fracStr = String(line[fracRange])
                if let val = Double(fracStr) {
                    frac = fracStr.count == 3 ? val / 1000.0 : val / 100.0
                }
            }

            let text = String(line[textRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            result.append((time: mins * 60.0 + secs + frac, text: text))
        }

        return result.sorted { $0.time < $1.time }
    }

    private func updateArtworkIfNeeded(for snapshot: MediaSnapshot) {
        guard snapshot.player != .none else {
            currentArtworkKey = ""
            albumArt = nil
            return
        }

        let key = ArtworkLoader.cacheKey(
            title: snapshot.title,
            artist: snapshot.artist,
            urlString: snapshot.artworkURLString
        )
        guard key != currentArtworkKey else { return }
        currentArtworkKey = key

        if let cached = ArtworkLoader.shared.image(forKey: key) {
            albumArt = cached
            return
        }

        albumArt = nil
        let urlString = snapshot.artworkURLString
        let title = snapshot.title
        let artist = snapshot.artist
        let player = snapshot.player

        Task { [weak self] in
            let image = await ArtworkLoader.shared.loadArtwork(
                urlString: urlString,
                title: title,
                artist: artist,
                player: player
            )
            guard let self, self.currentArtworkKey == key else { return }
            if let image {
                self.albumArt = image
            }
        }
    }

    private func resolvedTargetPlayer(_ explicitTarget: MediaPlayer? = nil) -> MediaPlayer {
        if let explicitTarget, explicitTarget != .none {
            return explicitTarget
        }
        if let pinnedPlayer, pinnedPlayer != .none {
            return pinnedPlayer
        }
        return activePlayer
    }

    private func resolvedBrowser(for target: MediaPlayer) -> BrowserTarget? {
        guard target == .youtube else { return nil }
        return activeYouTubeBrowser ?? resolvedBrowserForSearch()
    }

    private func resolvedBrowserForSearch() -> BrowserTarget {
        if let activeYouTubeBrowser {
            return activeYouTubeBrowser
        }
        let running = NSWorkspace.shared.runningApplications
        let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let chromeRunning = running.contains { $0.bundleIdentifier == "com.google.Chrome" }
        let safariRunning = running.contains { $0.bundleIdentifier == "com.apple.Safari" }

        if frontBundle == "com.apple.Safari" || (safariRunning && !chromeRunning) {
            return .safari
        }
        return .chrome
    }

    private nonisolated static func pauseAllExcept(_ target: MediaPlayer, activeBrowser: BrowserTarget?) {
        if target != .spotify {
            _ = runOsascript(#"if application "Spotify" is running then tell application "Spotify" to pause"#)
        }
        if target != .music {
            _ = runOsascript(#"if application "Music" is running then tell application "Music" to pause"#)
        }

        let pauseJS = "document.querySelectorAll('video, audio').forEach(function(m){ try{ m.pause(); }catch(e){} });"
        let escapedPauseJS = pauseJS
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")

        if !(target == .youtube && activeBrowser == .chrome) {
            let chromeScript = """
            if application "Google Chrome" is running then
                tell application "Google Chrome"
                    repeat with w in windows
                        repeat with t in tabs of w
                            set u to URL of t
                            if u contains "youtube.com" or u contains "music.youtube.com" then
                                try
                                    execute t javascript "\(escapedPauseJS)"
                                end try
                            end if
                        end repeat
                    end repeat
                end tell
            end if
            """
            _ = runOsascript(chromeScript)
        }

        if !(target == .youtube && activeBrowser == .safari) {
            let safariScript = """
            if application "Safari" is running then
                tell application "Safari"
                    repeat with w in windows
                        repeat with t in tabs of w
                            set u to URL of t
                            if u contains "youtube.com" or u contains "music.youtube.com" then
                                try
                                    do JavaScript "\(escapedPauseJS)" in t
                                end try
                            end if
                        end repeat
                    end repeat
                end tell
            end if
            """
            _ = runOsascript(safariScript)
        }
    }

    // MARK: - Isolated Player Polling & Strict Priority

    private nonisolated static func fetchBestSnapshot(
        preferred: MediaPlayer?,
        previousPlayer: MediaPlayer
    ) -> (snapshot: MediaSnapshot, browser: BrowserTarget?) {
        var candidates: [(MediaSnapshot, BrowserTarget?)] = []
        var errors: [String] = []

        // 1. Spotify (independent)
        let spotifyRes = querySpotify()
        if let snap = spotifyRes.snapshot {
            candidates.append((snap, nil))
        } else if let err = spotifyRes.error {
            errors.append("Spotify: \(err)")
        }

        // 2. Apple Music (independent)
        let musicRes = queryMusic()
        if let snap = musicRes.snapshot {
            candidates.append((snap, nil))
        } else if let err = musicRes.error {
            errors.append("Music: \(err)")
        }

        // 3. Google Chrome YouTube / YT Music (independent)
        let ytRes = queryBrowserYouTube()
        if let yt = ytRes.result {
            candidates.append((yt.0, yt.1))
        } else if let err = ytRes.error {
            errors.append("Chrome: \(err)")
        }

        if let preferred, preferred != .none,
           let match = candidates.first(where: { $0.0.player == preferred }) {
            return match
        }

        // Selection Order:
        // 1. Any actively playing (isPlaying == true) Spotify or Apple Music track.
        let playingCandidates = candidates.filter { $0.0.isPlaying }
        if let nativePlaying = playingCandidates.first(where: { $0.0.player == .spotify || $0.0.player == .music }) {
            return nativePlaying
        }
        // 2. Any actively playing (isPlaying == true) YouTube / YT Music tab.
        if let ytPlaying = playingCandidates.first(where: { $0.0.player == .youtube }) {
            return ytPlaying
        }

        // 3. Nothing is playing: show paused Spotify or Apple Music first,
        //    only falling back to paused YouTube if both are closed or stopped.
        let nativePaused = candidates.filter { $0.0.player == .spotify || $0.0.player == .music }
        if let prevNative = nativePaused.first(where: { $0.0.player == previousPlayer }) {
            return prevNative
        }
        if let firstNative = nativePaused.first {
            return firstNative
        }
        if let pausedYouTube = candidates.first(where: { $0.0.player == .youtube }) {
            return pausedYouTube
        }

        // Show the actual stderr reason when an Automation/AppleScript error occurred
        let actualError = errors.first
        return (
            MediaSnapshot(
                player: .none,
                isPlaying: false,
                title: actualError != nil ? "Automation Error" : "No Media Playing",
                artist: actualError ?? "Open Spotify, Music, or YouTube",
                position: 0,
                duration: 0,
                volume: 50,
                artworkURLString: nil,
                trackCacheKey: "none"
            ),
            nil
        )
    }

    // MARK: - Spotify (osascript)

    private nonisolated static func querySpotify() -> (snapshot: MediaSnapshot?, error: String?) {
        let script = """
        if application "Spotify" is running then
            tell application "Spotify"
                if player state is not stopped then
                    try
                        set info to (player state as string) & "\(sep)" & (name of current track) & "\(sep)" & (artist of current track) & "\(sep)" & (album of current track) & "\(sep)" & (player position as string) & "\(sep)" & (duration of current track as string) & "\(sep)" & (artwork url of current track) & "\(sep)" & (sound volume as string)
                        return info
                    on error
                        return "stopped"
                    end try
                else
                    return "stopped"
                end if
            end tell
        else
            return "not_running"
        end if
        """
        let res = runOsascript(script)
        if let err = res.error { return (nil, err) }
        guard let output = res.output, output != "not_running", output != "stopped" else {
            return (nil, nil)
        }

        let parts = output.components(separatedBy: sep)
        guard parts.count >= 7 else { return (nil, nil) }

        let state = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let title = parts[1].isEmpty ? "Unknown Track" : parts[1]
        let artist = parts[2].isEmpty ? "Spotify" : parts[2]
        let album = parts[3].trimmingCharacters(in: .whitespacesAndNewlines)
        let pos = Double(parts[4].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        // Spotify returns duration in milliseconds
        let durMs = Double(parts[5].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let dur = durMs / 1000.0
        let artURL = parts[6].trimmingCharacters(in: .whitespacesAndNewlines)
        let vol = parts.count >= 8 ? (Int(parts[7].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 50) : 50

        let snap = MediaSnapshot(
            player: .spotify,
            isPlaying: state == "playing",
            title: title,
            artist: artist,
            position: pos,
            duration: dur,
            volume: vol,
            artworkURLString: artURL.isEmpty ? nil : artURL,
            trackCacheKey: "spotify|\(title)|\(artist)|\(album)|\(artURL)"
        )
        return (snap, nil)
    }

    // MARK: - Apple Music (osascript)

    private nonisolated static func queryMusic() -> (snapshot: MediaSnapshot?, error: String?) {
        let script = """
        if application "Music" is running then
            tell application "Music"
                if player state is not stopped then
                    try
                        set info to (player state as string) & "\(sep)" & (name of current track) & "\(sep)" & (artist of current track) & "\(sep)" & (album of current track) & "\(sep)" & (player position as string) & "\(sep)" & (duration of current track as string) & "\(sep)" & (sound volume as string)
                        return info
                    on error
                        return "stopped"
                    end try
                else
                    return "stopped"
                end if
            end tell
        else
            return "not_running"
        end if
        """
        let res = runOsascript(script)
        if let err = res.error { return (nil, err) }
        guard let output = res.output, output != "not_running", output != "stopped" else {
            return (nil, nil)
        }

        let parts = output.components(separatedBy: sep)
        guard parts.count >= 6 else { return (nil, nil) }

        let state = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let title = parts[1].isEmpty ? "Unknown Track" : parts[1]
        let artist = parts[2].isEmpty ? "Apple Music" : parts[2]
        let album = parts[3].trimmingCharacters(in: .whitespacesAndNewlines)
        let pos = Double(parts[4].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let dur = Double(parts[5].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let vol = parts.count >= 7 ? (Int(parts[6].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 50) : 50

        let snap = MediaSnapshot(
            player: .music,
            isPlaying: state == "playing",
            title: title,
            artist: artist,
            position: pos,
            duration: dur,
            volume: vol,
            artworkURLString: nil,
            trackCacheKey: "music|\(title)|\(artist)|\(album)"
        )
        return (snap, nil)
    }

    fileprivate nonisolated static func fetchAppleMusicArtwork() -> NSImage? {
        let script = """
        if application "Music" is running then
            tell application "Music"
                if player state is not stopped then
                    try
                        if (count of artworks of current track) > 0 then
                            set imgData to raw data of artwork 1 of current track
                            set f to open for access (POSIX file "\(musicArtPath)") with write permission
                            try
                                set eof f to 0
                                write imgData to f
                                close access f
                                return "ok"
                            on error
                                try
                                    close access f
                                end try
                            end try
                        end if
                    end try
                end if
            end tell
        end if
        return ""
        """
        guard runOsascript(script).output == "ok" else { return nil }
        return NSImage(contentsOfFile: musicArtPath)
    }

    // MARK: - Google Chrome & Safari YouTube / YT Music (osascript)

    private nonisolated static func queryBrowserYouTube() -> (result: (MediaSnapshot, BrowserTarget)?, error: String?) {
        let js = """
        (function(){
          var v = document.querySelector('video');
          if(!v) return '';
          var isYTM = location.hostname === 'music.youtube.com';
          var t = '';
          var artist = '';
          var img = '';
          try {
            var ms = navigator.mediaSession && navigator.mediaSession.metadata;
            if(ms){
              if(ms.title) t = String(ms.title).trim();
              if(ms.artist) artist = String(ms.artist).trim();
              if(ms.artwork && ms.artwork.length > 0){
                for(var a = ms.artwork.length - 1; a >= 0; a--){
                  var src = ms.artwork[a] && ms.artwork[a].src ? String(ms.artwork[a].src) : '';
                  if(src.indexOf('http') === 0){ img = src; break; }
                }
              }
            }
          } catch(e) {}
          if(isYTM){
            if(!t){
              var titleEl = document.querySelector('ytmusic-player-bar .title');
              t = titleEl && titleEl.textContent ? titleEl.textContent.trim() : '';
            }
            if(!artist){
              var bylineEl = document.querySelector('ytmusic-player-bar .byline a, ytmusic-player-bar .subtitle');
              artist = bylineEl && bylineEl.textContent ? bylineEl.textContent.trim() : 'YouTube Music';
            }
            if(!img){
              var artEl = document.querySelector('ytmusic-player-bar img.image');
              if(artEl && artEl.src && artEl.src.indexOf('http') === 0) img = artEl.src;
            }
          } else {
            if(!t){
              var h1El = document.querySelector('h1.ytd-watch-metadata');
              t = (h1El && h1El.textContent ? h1El.textContent.trim() : '') || document.title.replace(/(?: \\| YouTube Music| - YouTube Music| - YouTube)$/, '').trim();
            }
            if(!artist){
              var ch = document.querySelector('#owner #channel-name a, ytd-channel-name a');
              artist = ch && ch.innerText ? ch.innerText.trim() : 'YouTube';
            }
          }
          var vid = '';
          try {
            var u = new URL(location.href);
            vid = u.searchParams.get('v') || '';
            if(!vid && u.pathname.indexOf('/shorts/') === 0) vid = u.pathname.split('/')[2] || '';
          } catch(e) {}
          var queue = [];
          if(isYTM){
            try {
              var qItems = document.querySelectorAll('ytmusic-player-queue-item');
              for(var i = 0; i < qItems.length && queue.length < 15; i++){
                var item = qItems[i];
                var qt = item.querySelector('.song-title');
                var qa = item.querySelector('.byline');
                var qi = item.querySelector('img');
                var qTitle = qt && qt.textContent ? qt.textContent.trim() : '';
                if(!qTitle) continue;
                var qArtist = qa && qa.textContent ? qa.textContent.trim() : '';
                var qVid = '';
                var qLink = item.querySelector('a[href*="watch?v="]');
                var qHref = qLink ? (qLink.getAttribute('href') || '') : '';
                var mHref = qHref.match(/watch\\?v=([a-zA-Z0-9_-]{11})/);
                if(mHref) qVid = mHref[1];
                var rawSrc = (qi && qi.src) ? qi.src : '';
                if(!qVid && rawSrc){
                  var mImg = rawSrc.match(/\\/vi\\/([a-zA-Z0-9_-]{11})\\//);
                  if(mImg) qVid = mImg[1];
                }
                var qImg = qVid
                  ? ('https://i.ytimg.com/vi/' + qVid + '/hqdefault.jpg')
                  : ((rawSrc.indexOf('http') === 0) ? rawSrc : '');
                queue.push({ title: qTitle, artist: qArtist, img: qImg, vid: qVid, idx: i });
              }
            } catch(e) {}
          }
          return JSON.stringify({
            playing: !v.paused && !v.ended,
            title: t,
            artist: artist,
            pos: isFinite(v.currentTime) ? v.currentTime : 0,
            dur: isFinite(v.duration) ? v.duration : 0,
            vol: Math.round((v.volume || 1) * 100),
            vid: vid,
            img: img,
            isYTM: isYTM,
            queue: queue
          });
        })()
        """

        var browserMatches: [(MediaSnapshot, BrowserTarget)] = []
        var chromeError: String?

        for browser in BrowserTarget.allCases {
            let res = runBrowserJS(js, browser: browser)
            if let err = res.error {
                // Keep Safari silent if Allow JavaScript from Apple Events is off
                if !browser.isSafari {
                    chromeError = err
                }
                continue
            }
            guard let jsonString = res.output,
                  jsonString != "not_running",
                  !jsonString.isEmpty,
                  let data = jsonString.data(using: .utf8),
                  let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }

            let playing = payload["playing"] as? Bool ?? false
            let rawTitle = payload["title"] as? String ?? ""
            let isYTM = payload["isYTM"] as? Bool ?? false
            let title = cleanBrowserTitle(rawTitle, isYTM: isYTM)
            let artist = payload["artist"] as? String ?? (isYTM ? "YouTube Music" : "YouTube")
            let pos = payload["pos"] as? Double ?? 0
            let dur = payload["dur"] as? Double ?? 0
            let vol = payload["vol"] as? Int ?? 100
            let vid = payload["vid"] as? String ?? ""
            let inlineImg = payload["img"] as? String ?? ""
            let artURL = !inlineImg.isEmpty
                ? inlineImg
                : (vid.isEmpty ? nil : "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg")

            let rawQueue = payload["queue"] as? [[String: Any]] ?? []
            let parsedQueue: [QueueTrack] = rawQueue.compactMap { item in
                guard let qTitle = item["title"] as? String, !qTitle.isEmpty else { return nil }
                let qArtist = item["artist"] as? String ?? ""
                let qImg = item["img"] as? String ?? ""
                let qVid = item["vid"] as? String ?? ""
                let qIdx = item["idx"] as? Int ?? -1
                let resolvedArt: String? = !qVid.isEmpty
                    ? "https://i.ytimg.com/vi/\(qVid)/hqdefault.jpg"
                    : (qImg.hasPrefix("http") ? qImg : nil)
                return QueueTrack(
                    id: "ytm|\(qIdx)|\(qTitle)",
                    title: qTitle,
                    artist: qArtist,
                    artworkURL: resolvedArt,
                    index: qIdx,
                    source: .youtube
                )
            }

            let snapshot = MediaSnapshot(
                player: .youtube,
                isPlaying: playing,
                title: title,
                artist: artist,
                position: pos,
                duration: dur,
                volume: vol,
                artworkURLString: artURL,
                trackCacheKey: "youtube|\(isYTM ? "ytm" : "yt")|\(vid)|\(title)",
                queue: parsedQueue
            )
            browserMatches.append((snapshot, browser))
        }

        if let playingMatch = browserMatches.first(where: { $0.0.isPlaying }) {
            return (playingMatch, nil)
        }
        if let firstMatch = browserMatches.first {
            return (firstMatch, nil)
        }
        return (nil, chromeError)
    }

    private nonisolated static func cleanBrowserTitle(_ raw: String, isYTM: Bool) -> String {
        var title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in [" | YouTube Music", " - YouTube Music", " - YouTube"] {
            if title.hasSuffix(suffix) {
                title = String(title.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        if title == "YouTube Music" || title == "YouTube" || title.isEmpty {
            return isYTM ? "YouTube Music" : "YouTube"
        }
        return title
    }

    // MARK: - Command Execution (osascript)

    private nonisolated static func executePlayPause(for player: MediaPlayer, browser: BrowserTarget?) -> String? {
        switch player {
        case .spotify:
            return runOsascript(#"if application "Spotify" is running then tell application "Spotify" to playpause"#).error
        case .music:
            return runOsascript(#"if application "Music" is running then tell application "Music" to playpause"#).error
        case .youtube:
            let js = "var v=document.querySelector('video');if(v){if(v.paused)v.play();else v.pause();}"
            if let browser { return runBrowserJS(js, browser: browser).error }
            return nil
        case .none:
            let script = """
            if application "Spotify" is running then
                tell application "Spotify" to playpause
            else if application "Music" is running then
                tell application "Music" to playpause
            end if
            """
            return runOsascript(script).error
        }
    }

    private nonisolated static func executeSetPlayback(for player: MediaPlayer, playing: Bool, browser: BrowserTarget?) -> String? {
        switch player {
        case .spotify:
            let cmd = playing ? "play" : "pause"
            return runOsascript(#"if application "Spotify" is running then tell application "Spotify" to \#(cmd)"#).error
        case .music:
            let cmd = playing ? "play" : "pause"
            return runOsascript(#"if application "Music" is running then tell application "Music" to \#(cmd)"#).error
        case .youtube:
            let js = playing
                ? "var v=document.querySelector('video');if(v&&v.paused){v.play();}"
                : "var v=document.querySelector('video');if(v&&!v.paused){v.pause();}"
            if let browser { return runBrowserJS(js, browser: browser).error }
            return nil
        case .none:
            let cmd = playing ? "play" : "pause"
            let script = """
            if application "Spotify" is running then
                tell application "Spotify" to \(cmd)
            else if application "Music" is running then
                tell application "Music" to \(cmd)
            end if
            """
            return runOsascript(script).error
        }
    }

    private nonisolated static func executeNext(for player: MediaPlayer, browser: BrowserTarget?) -> String? {
        switch player {
        case .spotify:
            return runOsascript(#"if application "Spotify" is running then tell application "Spotify" to next track"#).error
        case .music:
            return runOsascript(#"if application "Music" is running then tell application "Music" to next track"#).error
        case .youtube:
            let js = """
            (function(){
              var btn = document.querySelector('.ytp-next-button, .next-button');
              if(btn) btn.click();
            })()
            """
            if let browser { return runBrowserJS(js, browser: browser).error }
            return nil
        case .none:
            let script = """
            if application "Spotify" is running then
                tell application "Spotify" to next track
            else if application "Music" is running then
                tell application "Music" to next track
            end if
            """
            return runOsascript(script).error
        }
    }

    private nonisolated static func executePrevious(for player: MediaPlayer, browser: BrowserTarget?) -> String? {
        switch player {
        case .spotify:
            return runOsascript(#"if application "Spotify" is running then tell application "Spotify" to previous track"#).error
        case .music:
            return runOsascript(#"if application "Music" is running then tell application "Music" to previous track"#).error
        case .youtube:
            let js = """
            (function(){
              var v = document.querySelector('video');
              var btn = document.querySelector('.ytp-prev-button, .previous-button');
              if(btn && btn.getAttribute('aria-disabled') !== 'true'){
                btn.click();
              } else if(v && v.currentTime > 3){
                v.currentTime = 0;
              } else {
                history.back();
              }
            })()
            """
            if let browser { return runBrowserJS(js, browser: browser).error }
            return nil
        case .none:
            let script = """
            if application "Spotify" is running then
                tell application "Spotify" to previous track
            else if application "Music" is running then
                tell application "Music" to previous track
            end if
            """
            return runOsascript(script).error
        }
    }

    private nonisolated static func executeSeek(for player: MediaPlayer, delta: Double, browser: BrowserTarget?) -> String? {
        switch player {
        case .spotify:
            let script = """
            if application "Spotify" is running then
                tell application "Spotify"
                    if player state is not stopped then
                        set dur to (duration of current track) / 1000.0
                        set newPos to (player position) + (\(delta))
                        if newPos < 0 then set newPos to 0
                        if dur > 0 and newPos > dur then set newPos to dur
                        set player position to newPos
                    end if
                end tell
            end if
            """
            return runOsascript(script).error
        case .music:
            let script = """
            if application "Music" is running then
                tell application "Music"
                    if player state is not stopped then
                        set dur to duration of current track
                        set newPos to (player position) + (\(delta))
                        if newPos < 0 then set newPos to 0
                        if dur > 0 and newPos > dur then set newPos to dur
                        set player position to newPos
                    end if
                end tell
            end if
            """
            return runOsascript(script).error
        case .youtube:
            let js = """
            (function(){
              var v = document.querySelector('video');
              if(!v) return;
              var dur = isFinite(v.duration) ? v.duration : 999999;
              v.currentTime = Math.max(0, Math.min(dur, v.currentTime + (\(delta))));
            })()
            """
            if let browser { return runBrowserJS(js, browser: browser).error }
            return nil
        case .none:
            let script = """
            if application "Spotify" is running then
                tell application "Spotify"
                    if player state is not stopped then
                        set dur to (duration of current track) / 1000.0
                        set newPos to (player position) + (\(delta))
                        if newPos < 0 then set newPos to 0
                        if dur > 0 and newPos > dur then set newPos to dur
                        set player position to newPos
                    end if
                end tell
            else if application "Music" is running then
                tell application "Music"
                    if player state is not stopped then
                        set dur to duration of current track
                        set newPos to (player position) + (\(delta))
                        if newPos < 0 then set newPos to 0
                        if dur > 0 and newPos > dur then set newPos to dur
                        set player position to newPos
                    end if
                end tell
            end if
            """
            return runOsascript(script).error
        }
    }

    private nonisolated static func executeSeekTo(for player: MediaPlayer, seconds: Double, browser: BrowserTarget?) -> String? {
        switch player {
        case .spotify:
            let script = """
            if application "Spotify" is running then
                tell application "Spotify"
                    if player state is not stopped then
                        set dur to (duration of current track) / 1000.0
                        set newPos to \(seconds)
                        if newPos < 0 then set newPos to 0
                        if dur > 0 and newPos > dur then set newPos to dur
                        set player position to newPos
                    end if
                end tell
            end if
            """
            return runOsascript(script).error
        case .music:
            let script = """
            if application "Music" is running then
                tell application "Music"
                    if player state is not stopped then
                        set dur to duration of current track
                        set newPos to \(seconds)
                        if newPos < 0 then set newPos to 0
                        if dur > 0 and newPos > dur then set newPos to dur
                        set player position to newPos
                    end if
                end tell
            end if
            """
            return runOsascript(script).error
        case .youtube:
            let js = """
            (function(){
              var v = document.querySelector('video');
              if(!v) return;
              var dur = isFinite(v.duration) ? v.duration : 999999;
              v.currentTime = Math.max(0, Math.min(dur, \(seconds)));
            })()
            """
            if let browser { return runBrowserJS(js, browser: browser).error }
            return nil
        case .none:
            return nil
        }
    }

    private nonisolated static func executeSeekToStart(for player: MediaPlayer, browser: BrowserTarget?) -> String? {
        switch player {
        case .spotify:
            return runOsascript(#"if application "Spotify" is running then tell application "Spotify" to set player position to 0"#).error
        case .music:
            return runOsascript(#"if application "Music" is running then tell application "Music" to set player position to 0"#).error
        case .youtube:
            let js = "var v=document.querySelector('video');if(v){v.currentTime=0;}"
            if let browser { return runBrowserJS(js, browser: browser).error }
            return nil
        case .none:
            let script = """
            if application "Spotify" is running then
                tell application "Spotify" to set player position to 0
            else if application "Music" is running then
                tell application "Music" to set player position to 0
            end if
            """
            return runOsascript(script).error
        }
    }

    private nonisolated static func executeDuckVolume(for player: MediaPlayer, browser: BrowserTarget?) -> Double? {
        switch player {
        case .spotify:
            let script = """
            if application "Spotify" is running then
                tell application "Spotify"
                    set v to sound volume
                    set sound volume to 15
                    return (v as string)
                end tell
            end if
            """
            if let out = runOsascript(script).output, let v = Double(out) {
                return v
            }
            return nil
        case .music:
            let script = """
            if application "Music" is running then
                tell application "Music"
                    set v to sound volume
                    set sound volume to 15
                    return (v as string)
                end tell
            end if
            """
            if let out = runOsascript(script).output, let v = Double(out) {
                return v
            }
            return nil
        case .youtube:
            let js = "var v=document.querySelector('video');if(!v)return '';var cur=v.volume*100;v.volume=0.15;return String(cur);"
            if let browser,
               let out = runBrowserJS("(function(){\(js)})()", browser: browser).output,
               let v = Double(out) {
                return v
            }
            return nil
        case .none:
            return nil
        }
    }

    private nonisolated static func executeRestoreVolume(for player: MediaPlayer, savedVolume: Double, browser: BrowserTarget?) {
        let clampedInt = max(0, min(100, Int(savedVolume.rounded())))
        let clampedFloat = max(0.0, min(1.0, savedVolume / 100.0))
        switch player {
        case .spotify:
            _ = runOsascript(#"if application "Spotify" is running then tell application "Spotify" to set sound volume to \#(clampedInt)"#)
        case .music:
            _ = runOsascript(#"if application "Music" is running then tell application "Music" to set sound volume to \#(clampedInt)"#)
        case .youtube:
            let js = "var v=document.querySelector('video');if(v){v.volume=\(clampedFloat);}"
            if let browser {
                _ = runBrowserJS(js, browser: browser)
            }
        case .none:
            break
        }
    }

    private nonisolated static func executeSetVolume(for player: MediaPlayer, volume: Int, browser: BrowserTarget?) -> String? {
        let clamped = max(0, min(100, volume))
        switch player {
        case .spotify:
            return runOsascript(#"if application "Spotify" is running then tell application "Spotify" to set sound volume to \#(clamped)"#).error
        case .music:
            return runOsascript(#"if application "Music" is running then tell application "Music" to set sound volume to \#(clamped)"#).error
        case .youtube:
            let scalar = Double(clamped) / 100.0
            let js = "var v=document.querySelector('video');if(v){v.volume=\(scalar);}"
            if let browser { return runBrowserJS(js, browser: browser).error }
            return nil
        case .none:
            let script = """
            if application "Spotify" is running then
                tell application "Spotify" to set sound volume to \(clamped)
            else if application "Music" is running then
                tell application "Music" to set sound volume to \(clamped)
            end if
            """
            return runOsascript(script).error
        }
    }

    // MARK: - Zero-Permission Spotify Track Lookup (Method A: DuckDuckGo, Method B: iTunes+Songlink IN)

    private nonisolated static func resolveSpotifyTrackURI(encodedQuery: String) async -> String? {
        // Method A: DuckDuckGo HTML search for site:open.spotify.com/track
        if let uri = await fetchDuckDuckGoSpotifyURI(encodedQuery: encodedQuery) {
            return uri
        }

        // Method B: iTunes (IN) -> Songlink (userCountry=IN)
        if let appleTrackURL = await fetchITunesTrackURL(encodedQuery: encodedQuery),
           let uri = await fetchOdesliSpotifyURI(sourceURL: appleTrackURL) {
            return uri
        }

        return nil
    }

    private nonisolated static func fetchDuckDuckGoSpotifyURI(encodedQuery: String) async -> String? {
        guard let url = URL(string: "https://html.duckduckgo.com/html/?q=site%3Aopen.spotify.com%2Ftrack+\(encodedQuery)") else {
            return nil
        }
        var req = URLRequest(url: url, timeoutInterval: 4.5)
        req.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent"
        )

        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let rawHTML = String(data: data, encoding: .utf8) else {
            return nil
        }

        let decodedHTML = rawHTML.removingPercentEncoding ?? rawHTML
        guard let regex = try? NSRegularExpression(pattern: #"open\.spotify\.com/track/([a-zA-Z0-9]{22})"#) else {
            return nil
        }

        for candidate in [rawHTML, decodedHTML] {
            if let match = regex.firstMatch(in: candidate, range: NSRange(candidate.startIndex..., in: candidate)),
               let range = Range(match.range(at: 1), in: candidate) {
                return "spotify:track:\(candidate[range])"
            }
        }
        return nil
    }

    private nonisolated static func fetchITunesTrackURL(encodedQuery: String) async -> String? {
        guard let url = URL(string: "https://itunes.apple.com/search?term=\(encodedQuery)&country=IN&entity=song&limit=1") else {
            return nil
        }
        var req = URLRequest(url: url, timeoutInterval: 4.0)
        req.setValue("Rockstar/1.0", forHTTPHeaderField: "User-Agent")

        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]],
              let trackViewURL = results.first?["trackViewUrl"] as? String,
              !trackViewURL.isEmpty else {
            return nil
        }
        return trackViewURL
    }

    private nonisolated static func fetchOdesliSpotifyURI(sourceURL: String) async -> String? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=?:/")
        guard let encodedSource = sourceURL.addingPercentEncoding(withAllowedCharacters: allowed),
              let odesliURL = URL(string: "https://api.song.link/v1-alpha.1/links?url=\(encodedSource)&userCountry=IN") else {
            return nil
        }

        let req = URLRequest(url: odesliURL, timeoutInterval: 5.0)
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let linksByPlatform = json["linksByPlatform"] as? [String: Any],
              let spotify = linksByPlatform["spotify"] as? [String: Any] else {
            return nil
        }

        if let webURL = spotify["url"] as? String,
           let trackId = webURL.components(separatedBy: "/track/").last?.components(separatedBy: "?").first,
           trackId.count == 22 {
            return "spotify:track:\(trackId)"
        }
        if let uniqueId = spotify["entityUniqueId"] as? String,
           let trackId = uniqueId.components(separatedBy: "::").last,
           trackId.count == 22 {
            return "spotify:track:\(trackId)"
        }
        return nil
    }

    // MARK: - /usr/bin/osascript Runner

    private nonisolated static func resolveYouTubeVideoId(query: String, preferYTMusic: Bool) async -> String? {
        let queryLower = query.lowercased()
        let banned = ["live", "mix", "mashup", "slowed", "reverb", "karaoke"].filter {
            !queryLower.contains($0)
        }

        if preferYTMusic, let ytmURL = URL(string: "https://music.youtube.com/youtubei/v1/search?prettyPrint=false") {
            var req = URLRequest(url: ytmURL, timeoutInterval: 4.0)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36", forHTTPHeaderField: "User-Agent")
            let body: [String: Any] = [
                "context": [
                    "client": [
                        "clientName": "WEB_REMIX",
                        "clientVersion": "1.20241118.01.00",
                        "hl": "en",
                        "gl": "IN"
                    ]
                ],
                "query": query,
                "params": "EgWKAQIIAWoMEAMQBBAJEAoQBRAV"
            ]
            if let bodyData = try? JSONSerialization.data(withJSONObject: body) {
                req.httpBody = bodyData
                if let (data, response) = try? await URLSession.shared.data(for: req),
                   let http = response as? HTTPURLResponse, http.statusCode == 200,
                   let json = try? JSONSerialization.jsonObject(with: data) {
                    if let vid = extractFirstStudioVideoId(from: json, bannedWords: banned) {
                        return vid
                    }
                }
            }
        }

        if let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let ytURL = URL(string: "https://www.youtube.com/results?search_query=\(encoded)") {
            var req = URLRequest(url: ytURL, timeoutInterval: 4.0)
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36", forHTTPHeaderField: "User-Agent")
            if let (data, _) = try? await URLSession.shared.data(for: req),
               let html = String(data: data, encoding: .utf8),
               let regex = try? NSRegularExpression(pattern: #""videoId":"([a-zA-Z0-9_-]{11})""#) {
                let matches = regex.matches(in: html, range: NSRange(html.startIndex..., in: html))
                for match in matches.prefix(10) {
                    if let r = Range(match.range(at: 1), in: html) {
                        return String(html[r])
                    }
                }
            }
        }

        return nil
    }

    private nonisolated static func extractFirstStudioVideoId(from node: Any, bannedWords: [String]) -> String? {
        if let dict = node as? [String: Any] {
            if let renderer = dict["musicResponsiveListItemRenderer"] as? [String: Any] {
                let rawText = String(describing: renderer).lowercased()
                let isBanned = bannedWords.contains { rawText.contains($0) }
                if !isBanned, let vid = findVideoId(in: renderer) {
                    return vid
                }
            }
            for value in dict.values {
                if let found = extractFirstStudioVideoId(from: value, bannedWords: bannedWords) {
                    return found
                }
            }
        } else if let array = node as? [Any] {
            for item in array {
                if let found = extractFirstStudioVideoId(from: item, bannedWords: bannedWords) {
                    return found
                }
            }
        }
        return nil
    }

    private nonisolated static func findVideoId(in node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let vid = dict["videoId"] as? String, vid.count == 11 {
                return vid
            }
            for value in dict.values {
                if let found = findVideoId(in: value) {
                    return found
                }
            }
        } else if let array = node as? [Any] {
            for item in array {
                if let found = findVideoId(in: item) {
                    return found
                }
            }
        }
        return nil
    }

    private nonisolated static func openAndAutoPlayBrowserYouTube(
        urlString: String,
        browser: BrowserTarget,
        isYTMusic: Bool,
        isLikedPlaylist: Bool,
        directWatchPlay: Bool = false,
        spokenQuery: String = ""
    ) {
        let escapedURL = urlString
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let domainMatch = isYTMusic ? "music.youtube.com" : "youtube.com"

        // Reuse existing tab matching domain across all browser windows; never open duplicates
        let navScript: String
        if browser.isSafari {
            navScript = """
            tell application "Safari"
                if (count of windows) = 0 then
                    make new document with properties {URL:"\(escapedURL)"}
                    return
                end if
                set foundTab to false
                repeat with w in windows
                    set tabCount to count of tabs of w
                    repeat with i from 1 to tabCount
                        set t to tab i of w
                        set u to URL of t
                        if u contains "\(domainMatch)" then
                            set URL of t to "\(escapedURL)"
                            set current tab of w to t
                            set foundTab to true
                            exit repeat
                        end if
                    end repeat
                    if foundTab then exit repeat
                end repeat
                if not foundTab then
                    tell front window
                        set current tab to (make new tab with properties {URL:"\(escapedURL)"})
                    end tell
                end if
            end tell
            """
        } else {
            navScript = """
            tell application "Google Chrome"
                if (count of windows) = 0 then
                    make new window
                end if
                set foundTab to false
                repeat with w in windows
                    set tabCount to count of tabs of w
                    repeat with i from 1 to tabCount
                        set t to tab i of w
                        set u to URL of t
                        if u contains "\(domainMatch)" then
                            set URL of t to "\(escapedURL)"
                            set active tab index of w to i
                            set foundTab to true
                            exit repeat
                        end if
                    end repeat
                    if foundTab then exit repeat
                end repeat
                if not foundTab then
                    make new tab at end of tabs of front window with properties {URL:"\(escapedURL)"}
                end if
            end tell
            """
        }
        _ = runOsascript(navScript)

        // Brief pause for navigation commit, then inject self-polling JS (300ms up to 8s)
        Thread.sleep(forTimeInterval: 0.5)

        let clickJS: String
        if directWatchPlay {
            clickJS = """
            (function(){
              var tries = 0;
              var id = setInterval(function(){
                tries++;
                var v = document.querySelector('video');
                if(v){
                  if(v.paused){ v.play().catch(function(){}); }
                  if(!v.paused || tries >= 20){ clearInterval(id); }
                }
                if(tries >= 20) clearInterval(id);
              }, 300);
            })()
            """
        } else if isLikedPlaylist {
            clickJS = """
            (function(){
              var tries = 0;
              var id = setInterval(function(){
                tries++;
                var el = document.querySelector('ytmusic-detail-header-renderer yt-button-shape button, ytmusic-detail-header-renderer ytmusic-play-button-renderer, ytmusic-responsive-list-item-renderer ytmusic-play-button-renderer');
                if(el){
                  clearInterval(id);
                  el.dispatchEvent(new MouseEvent('click', {bubbles: true, cancelable: true}));
                  el.click();
                  return;
                }
                if(tries >= 27) clearInterval(id);
              }, 300);
            })()
            """
        } else if isYTMusic {
            let escapedQuery = spokenQuery.lowercased()
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "\\'")
            clickJS = """
            (function(){
              var queryLower = '\(escapedQuery)';
              var banned = ['live', 'mix', 'mashup', 'slowed', 'reverb', 'karaoke'].filter(function(w){
                return queryLower.indexOf(w) === -1;
              });
              function pickBestSongPlayButton(){
                var rows = document.querySelectorAll('ytmusic-responsive-list-item-renderer');
                for(var r = 0; r < rows.length; r++){
                  var row = rows[r];
                  var titleEl = row.querySelector('.title, yt-formatted-string.title');
                  var rowTitle = (titleEl && titleEl.textContent ? titleEl.textContent : row.textContent || '').toLowerCase();
                  var isBanned = banned.some(function(w){ return new RegExp('\\\\b' + w + '\\\\b').test(rowTitle); });
                  if(!isBanned){
                    var btn = row.querySelector('ytmusic-play-button-renderer');
                    if(btn) return btn;
                  }
                }
                return document.querySelector('ytmusic-responsive-list-item-renderer ytmusic-play-button-renderer, ytmusic-card-shelf-renderer ytmusic-play-button-renderer');
              }
              var tries = 0;
              var chipClicked = false;
              var id = setInterval(function(){
                tries++;
                if(!chipClicked){
                  var chips = document.querySelectorAll('ytmusic-chip-cloud-chip-renderer a, ytmusic-chip-cloud-chip-renderer button');
                  for(var i = 0; i < chips.length; i++){
                    var txt = (chips[i].textContent || '').trim().toLowerCase();
                    if(txt === 'songs'){
                      chipClicked = true;
                      clearInterval(id);
                      chips[i].click();
                      setTimeout(function(){
                        var songPlay = pickBestSongPlayButton();
                        if(songPlay){
                          songPlay.dispatchEvent(new MouseEvent('click', {bubbles: true, cancelable: true}));
                          songPlay.click();
                        }
                      }, 750);
                      return;
                    }
                  }
                }
                if(tries >= 15){
                  clearInterval(id);
                  var fallbackEl = pickBestSongPlayButton();
                  if(fallbackEl){
                    fallbackEl.dispatchEvent(new MouseEvent('click', {bubbles: true, cancelable: true}));
                    fallbackEl.click();
                  }
                }
              }, 300);
            })()
            """
        } else {
            clickJS = """
            (function(){
              var tries = 0;
              var id = setInterval(function(){
                tries++;
                var el = document.querySelector('ytd-video-renderer a#video-title[href*="watch"]');
                if(el && el.href){
                  clearInterval(id);
                  window.location.href = el.href;
                  return;
                }
                if(tries >= 27) clearInterval(id);
              }, 300);
            })()
            """
        }

        let escapedJS = clickJS
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")

        let execScript: String
        if browser.isSafari {
            execScript = """
            tell application "Safari"
                if (count of windows) = 0 then return ""
                repeat with w in windows
                    repeat with t in tabs of w
                        if (URL of t) contains "\(domainMatch)" then
                            try
                                return do JavaScript "\(escapedJS)" in t
                            on error
                                return ""
                            end try
                        end if
                    end repeat
                end repeat
            end tell
            """
        } else {
            execScript = """
            tell application "Google Chrome"
                if (count of windows) = 0 then return ""
                repeat with w in windows
                    repeat with t in tabs of w
                        if (URL of t) contains "\(domainMatch)" then
                            try
                                return execute t javascript "\(escapedJS)"
                            on error
                                return ""
                            end try
                        end if
                    end repeat
                end repeat
            end tell
            """
        }
        _ = runOsascript(execScript)
    }

    private nonisolated static func runBrowserJS(_ js: String, browser: BrowserTarget) -> (output: String?, error: String?) {
        let escaped = js
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")

        let script: String
        if browser.isSafari {
            script = """
            if application "Safari" is running then
                tell application "Safari"
                    if (count of windows) = 0 then return ""
                    set targetTab to missing value
                    try
                        set activeT to current tab of front window
                        set activeURL to URL of activeT
                        if activeURL contains "youtube.com" or activeURL contains "music.youtube.com" then
                            set targetTab to activeT
                        end if
                    end try
                    if targetTab is missing value then
                        repeat with w in windows
                            repeat with t in tabs of w
                                if (URL of t) contains "youtube.com/watch" or (URL of t) contains "music.youtube.com" then
                                    set targetTab to t
                                    exit repeat
                                end if
                            end repeat
                            if targetTab is not missing value then exit repeat
                        end repeat
                    end if
                    if targetTab is missing value then return ""
                    try
                        return do JavaScript "\(escaped)" in targetTab
                    on error
                        return ""
                    end try
                end tell
            else
                return "not_running"
            end if
            """
        } else {
            script = """
            if application "\(browser.rawValue)" is running then
                tell application "\(browser.rawValue)"
                    if (count of windows) = 0 then return ""
                    set targetTab to missing value
                    try
                        set activeT to active tab of front window
                        set activeURL to URL of activeT
                        if activeURL contains "youtube.com" or activeURL contains "music.youtube.com" then
                            set targetTab to activeT
                        end if
                    end try
                    if targetTab is missing value then
                        repeat with w in windows
                            repeat with t in tabs of w
                                if (URL of t) contains "youtube.com/watch" or (URL of t) contains "music.youtube.com" then
                                    set targetTab to t
                                    exit repeat
                                end if
                            end repeat
                            if targetTab is not missing value then exit repeat
                        end repeat
                    end if
                    if targetTab is missing value then return ""
                    try
                        return execute targetTab javascript "\(escaped)"
                    on error
                        return ""
                    end try
                end tell
            else
                return "not_running"
            end if
            """
        }

        return runOsascript(script)
    }

    private nonisolated static func runOsascript(_ source: String) -> (output: String?, error: String?) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            return (nil, error.localizedDescription)
        }

        process.waitUntilExit()

        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()

        let stderrText = String(data: errData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if !stderrText.isEmpty {
            let cleaned = stderrText
                .replacingOccurrences(of: #"^\d+:\d+:\s*execution error:\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (nil, String(cleaned.prefix(120)))
        }

        guard process.terminationStatus == 0 else {
            return (nil, "osascript exited (\(process.terminationStatus))")
        }

        let stdoutText = String(data: outData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (stdoutText, nil)
    }
}
