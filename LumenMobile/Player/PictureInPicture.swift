import AVFoundation
import AVKit
import UIKit

/// «صورة داخل صورة» on iPhone and iPad.
///
/// mpv draws into its own Metal layer, which the system's Picture in Picture can't take. So the
/// floating window is an AVPlayer: the player hands over the title at the same second (from Plex,
/// played as is when AVPlayer can, otherwise as HLS), closes, and the floating window carries on
/// while the rest of the app is used. Its «back to full screen» button opens the full player again
/// at the floating window's position. Progress goes to the active profile, as in the player.
@MainActor
final class PictureInPicturePlayer: NSObject {
    static let shared = PictureInPicturePlayer()

    static var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    private(set) var isActive = false

    private var player: AVPlayer?
    private var controller: AVPictureInPictureController?
    private var holder: UIView?
    private var item: PlexItem?
    private var client: PlexServerClient?
    private var plan: PlaybackPlan?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var startContinuation: CheckedContinuation<Bool, Never>?
    private var restoreRequested = false
    /// Where a transcode started in the title (its own clock may start at 0).
    private var baseOffset: Double = 0

    /// The title's position from the player's clock.
    private func titleSeconds(_ playerSeconds: Double) -> Double {
        // Plex keeps the original timestamps (copyts), but some streams restart the clock.
        playerSeconds >= baseOffset - 5 ? playerSeconds : baseOffset + playerSeconds
    }

    private override init() {}

    /// Starts the floating window for `item` at `seconds`, shrinking out of `host` (the full
    /// player: the AVPlayer picture goes over mpv's, under its controls). `true` once floating.
    func start(item: PlexItem, client: PlexServerClient, at seconds: Double, in host: UIView, below controls: UIView) async -> Bool {
        guard Self.isSupported, !isActive,
              let plan = client.playbackPlan(for: item, forceTranscode: PlaybackSettings.forceTranscode,
                                             maxBitrateKbps: PlaybackSettings.maxBitrateKbps, offset: seconds),
              host.window != nil
        else { return false }

        let playerItem = AVPlayerItem(asset: Self.asset(for: plan.url))
        let player = AVPlayer(playerItem: playerItem)
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        // The system takes the picture only from a layer on screen: over mpv's, full size.
        let holder = UIView(frame: host.bounds)
        holder.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        holder.backgroundColor = .clear
        holder.isUserInteractionEnabled = false
        layer.frame = holder.bounds
        holder.layer.addSublayer(layer)
        host.insertSubview(holder, belowSubview: controls)

        guard let controller = AVPictureInPictureController(playerLayer: layer) else {
            holder.removeFromSuperview()
            return false
        }
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = false

        self.player = player
        self.controller = controller
        self.holder = holder
        self.item = item
        self.client = client
        self.plan = plan
        restoreRequested = false

        // A transcode starts at `seconds` already; the file as it is is sought to it.
        baseOffset = plan.isTranscode ? seconds : 0
        // The floating window plays with the app in the background: its sound needs the
        // playback session on (the full player may have left it off).
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        // A seek sent before the stream is ready can be dropped: wait for it (up to 20 s).
        if !plan.isTranscode, seconds > 1 {
            for _ in 0..<80 where playerItem.status == .unknown {
                try? await Task.sleep(for: .milliseconds(250))
            }
            if playerItem.status == .readyToPlay {
                _ = await player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                                      toleranceBefore: .zero, toleranceAfter: CMTime(seconds: 1, preferredTimescale: 600))
            }
        }
        player.play()

        let started: Bool = await withCheckedContinuation { continuation in
            startContinuation = continuation
            // Ready to float once AVPlayer shows the stream (checked twice a second; KVO on
            // isPictureInPicturePossible isn't reliable). Gives up after 20 s.
            Task { @MainActor in
                for _ in 0..<40 {
                    guard self.startContinuation != nil else { return }
                    // A stream AVPlayer can't open: back to the full player at once.
                    if playerItem.status == .failed { break }
                    if controller.isPictureInPicturePossible {
                        controller.startPictureInPicture()
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(500))
                }
                self.finishStart(false)
            }
        }
        if started {
            isActive = true
            RemoteHost.shared.began(player, RemoteTarget(avPlayer: player, item: item) { [weak self] seconds in
                self?.titleSeconds(seconds) ?? seconds
            })
            observeProgress()
        } else {
            await tearDown(save: false)
        }
        return started
    }

    /// Closes the floating window (another title starts playing).
    func stop() async {
        guard isActive else { return }
        controller?.stopPictureInPicture()
        await tearDown(save: true)
    }

    /// The player's sleep timer carries on in the floating window (which has no next episode, so
    /// the end of the title needs nothing).
    private var sleepTask: Task<Void, Never>?
    func sleep(at date: Date?) {
        sleepTask?.cancel()
        guard let date else { return }
        sleepTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            self?.player?.pause()
        }
    }

    private func finishStart(_ value: Bool) {
        startContinuation?.resume(returning: value)
        startContinuation = nil
    }

    /// Every 10 s: the profile's progress, then the timeline Plex needs (as the system player).
    private func observeProgress() {
        guard let player, let item, let client, let plan else { return }
        let store = ProfileStore.shared
        let durationMs = item.duration ?? 0
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 10, preferredTimescale: 1), queue: .main) { [weak self] time in
            guard let self else { return }
            let seconds = MainActor.assumeIsolated { self.titleSeconds(time.seconds) }
            guard seconds.isFinite, seconds > 10 else { return }
            MainActor.assumeIsolated {
                store.recordProgress(item.mediaInfo, offsetMs: Int(seconds * 1000), durationMs: durationMs)
            }
            Task {
                await client.reportTimeline(item: item, state: "playing", timeMs: Int(seconds * 1000),
                                            durationMs: durationMs, sessionID: plan.sessionID)
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                             object: player.currentItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.controller?.stopPictureInPicture() }
        }
    }

    /// Saves where it stopped (watched past 90 %), stops a transcode and lets the app refresh.
    private func tearDown(save: Bool) async {
        guard let player else { return }
        sleepTask?.cancel()
        RemoteHost.shared.ended(player)
        player.pause()
        let store = ProfileStore.shared
        if save, let item, let client, let plan {
            let seconds = titleSeconds(player.currentTime().seconds)
            let durationMs = item.duration ?? 0
            if seconds.isFinite {
                if durationMs > 0, seconds * 1000 / Double(durationMs) > 0.9 {
                    store.setWatched([item.mediaInfo], watched: true)
                } else if seconds > 10 {
                    store.recordProgress(item.mediaInfo, offsetMs: Int(seconds * 1000), durationMs: durationMs)
                }
                await client.reportTimeline(item: item, state: "stopped", timeMs: Int(seconds * 1000),
                                            durationMs: durationMs, sessionID: plan.sessionID)
            }
            store.flush()
        }
        if let plan, plan.isTranscode, let client { await client.stopTranscode(sessionID: plan.sessionID) }
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
        holder?.removeFromSuperview()
        holder = nil
        controller = nil
        self.player = nil
        plan = nil
        isActive = false
        if save { NotificationCenter.default.post(name: .plexPlaybackDidEnd, object: nil) }
    }

}

extension PictureInPicturePlayer {
    /// The Plex token and client values go in the URL of the first request only: the HLS
    /// playlist's segments are relative paths without them. Sent as headers too, they reach
    /// every request of the stream.
    static func asset(for url: URL) -> AVURLAsset {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var headers: [String: String] = [:]
        for item in items where item.name.hasPrefix("X-Plex-") {
            if let value = item.value { headers[item.name] = value }
        }
        return AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
    }
}

extension PictureInPicturePlayer: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated { finishStart(true) }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                failedToStartPictureInPictureWithError error: any Error) {
        MainActor.assumeIsolated { finishStart(false) }
    }

    /// «Back to full screen»: the full player opens where the floating window was.
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        MainActor.assumeIsolated { restoreRequested = true }
        completionHandler(true)
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            guard isActive else { return }
            let restore = restoreRequested
            let item = item
            let client = client
            Task { @MainActor in
                await self.tearDown(save: true)
                guard restore, let item, let client else { return }
                await PlaybackManager.shared.play(item, client: client)
            }
        }
    }
}
