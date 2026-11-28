import AVFoundation
import CryptoKit
import Foundation
import Network
import Observation
import UIKit

/// What's playing, whichever engine plays it.
struct RemoteTarget {
    let state: @MainActor () -> RemoteState?
    let setPaused: @MainActor (Bool) -> Void
    let skip: @MainActor (Double) -> Void
}

/// iPad: lets paired iPhones pause and resume what's playing.
@MainActor
@Observable
final class RemoteHost {
    static let shared = RemoteHost()
    static var isSupported: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private(set) var pairingCode: String?
    private(set) var hasPairing = false
    private(set) var connectedCount = 0
    private(set) var justPaired = false
    private(set) var networkProblem = false

    @ObservationIgnored private var pairing: RemotePairing?
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var pairingListener: NWListener?
    @ObservationIgnored private var channels: [RemoteChannel] = []
    @ObservationIgnored private var pairingChannels: [RemoteChannel] = []
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var lastSent: RemoteState?
    /// The last one that started is the one controlled (full player → Picture in Picture overlap).
    @ObservationIgnored private var targets: [(id: ObjectIdentifier, target: RemoteTarget)] = []

    private static let keychainKey = "remoteHostPairing"

    private init() {
        if let saved = Keychain.get(Self.keychainKey) {
            pairing = try? JSONDecoder().decode(RemotePairing.self, from: Data(saved.utf8))
        }
        hasPairing = pairing != nil
    }

    // MARK: What's playing

    func began(_ owner: AnyObject, _ target: RemoteTarget) {
        ended(owner)
        targets.append((ObjectIdentifier(owner), target))
        push()
    }

    func ended(_ owner: AnyObject) {
        targets.removeAll { $0.id == ObjectIdentifier(owner) }
        push()
    }

    // MARK: Listening

    /// On launch and each return to the app (the system drops a listener of a suspended app).
    func activate() {
        guard Self.isSupported, let pairing else { return }
        if let listener, case .ready = listener.state, channels.contains(where: \.isReady) { return }
        stopListening()
        guard let listener = makeListener(key: SymmetricKey(data: pairing.key), name: pairing.id, type: RemoteLink.controlType,
                                          accept: { [weak self] in self?.accept($0) }) else { return }
        self.listener = listener
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.push() }
        }
    }

    /// Locked or out of the app: the player pauses and the app is suspended, so say goodbye. Left
    /// open, a tap on the iPhone would wait and start the video when the iPad is unlocked.
    /// Picture in Picture keeps the app running, and keeps its remote.
    func deactivate() {
        endPairing()
        guard !PictureInPicturePlayer.shared.isActive else { return }
        stopListening()
    }

    private func makeListener(key: SymmetricKey, name: String, type: String,
                              accept: @escaping @MainActor (NWConnection) -> Void) -> NWListener? {
        guard let listener = try? NWListener(using: RemoteLink.parameters(key: key)) else {
            networkProblem = true
            return nil
        }
        listener.service = NWListener.Service(name: name, type: type)
        listener.newConnectionHandler = { connection in MainActor.assumeIsolated { accept(connection) } }
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .ready: self?.networkProblem = false
                case .waiting, .failed: self?.networkProblem = true
                default: break
                }
            }
        }
        listener.start(queue: .main)
        return listener
    }

    private func stopListening() {
        ticker?.invalidate()
        ticker = nil
        listener?.cancel()
        listener = nil
        for channel in channels { channel.close() }
        channels = []
        connectedCount = 0
    }

    private func accept(_ connection: NWConnection) {
        guard channels.count < 6 else { connection.cancel(); return }
        let channel = RemoteChannel(connection)
        channels.append(channel)
        channel.onReady = { [weak self, weak channel] in
            guard let self, let channel else { return }
            connectedCount = channels.filter(\.isReady).count
            channel.send(RemoteMessage(kind: .state, state: currentState()))
        }
        channel.onMessage = { [weak self] in self?.handle($0) }
        channel.onClose = { [weak self, weak channel] in
            guard let self else { return }
            channels.removeAll { $0 === channel }
            connectedCount = channels.filter(\.isReady).count
        }
        channel.start()
    }

    private func handle(_ message: RemoteMessage) {
        guard let target = targets.last?.target else { return push() }
        switch message.kind {
        case .play: target.setPaused(false)
        case .pause: target.setPaused(true)
        case .forward: target.skip(PlaybackSettings.skipSeconds)
        case .back: target.skip(-PlaybackSettings.skipSeconds)
        case .pair, .state: return
        }
        // mpv applies it a moment later; the ticker corrects anything slower.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { MainActor.assumeIsolated { self.push() } }
    }

    private func currentState() -> RemoteState { targets.last?.target.state() ?? RemoteState() }

    private func push() {
        guard channels.contains(where: \.isReady) else { lastSent = nil; return }
        let state = currentState()
        guard state != lastSent else { return }
        lastSent = state
        for channel in channels where channel.isReady { channel.send(RemoteMessage(kind: .state, state: state)) }
    }

    // MARK: Pairing

    func beginPairing() {
        guard Self.isSupported else { return }
        endPairing()
        justPaired = false
        let code = RemoteLink.newCode()
        pairingCode = code
        pairingListener = makeListener(key: RemoteLink.pairingKey(code), name: UUID().uuidString,
                                       type: RemoteLink.pairingType) { [weak self] connection in
            guard let self, pairingChannels.count < 6 else { connection.cancel(); return }
            let channel = RemoteChannel(connection)
            pairingChannels.append(channel)
            channel.onReady = { [weak self, weak channel] in
                guard let self, let channel, pairingCode == code else { return }
                // One iPhone per code.
                pairingCode = nil
                channel.send(RemoteMessage(kind: .pair, pairing: ensurePairing()))
                justPaired = true
                activate()
                pairingListener?.cancel()
                pairingListener = nil
            }
            channel.onClose = { [weak self, weak channel] in self?.pairingChannels.removeAll { $0 === channel } }
            channel.start()
        }
    }

    func endPairing() {
        pairingCode = nil
        pairingListener?.cancel()
        pairingListener = nil
        for channel in pairingChannels { channel.close() }
        pairingChannels = []
    }

    /// Every iPhone loses access; pairing again makes a new key.
    func forgetAll() {
        endPairing()
        stopListening()
        pairing = nil
        hasPairing = false
        justPaired = false
        Keychain.set(nil, for: Self.keychainKey)
    }

    private func ensurePairing() -> RemotePairing {
        if let pairing { return pairing }
        let new = RemotePairing(id: UUID().uuidString, key: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
        pairing = new
        hasPairing = true
        if let data = try? JSONEncoder().encode(new) {
            Keychain.set(String(decoding: data, as: UTF8.self), for: Self.keychainKey)
        }
        return new
    }
}


extension RemoteTarget {
    /// The system player and Picture in Picture. `titleSeconds` turns the player's clock into the title's.
    @MainActor
    init(avPlayer: AVPlayer, item: PlexItem, titleSeconds: @escaping @MainActor (Double) -> Double = { $0 }) {
        let title = item.isEpisode ? (item.grandparentTitle ?? item.title) : item.title
        let subtitle = item.isEpisode ? item.cardSubtitle : item.year.map { ArabicFormat.digits($0) }
        self.init(
            state: { [weak avPlayer] in
                guard let avPlayer else { return nil }
                let seconds = titleSeconds(avPlayer.currentTime().seconds)
                return RemoteState(title: title, subtitle: subtitle, paused: avPlayer.rate == 0,
                                   position: seconds.isFinite ? seconds.rounded() : 0,
                                   duration: (Double(item.duration ?? 0) / 1000).rounded(), skip: PlaybackSettings.skipSeconds)
            },
            setPaused: { [weak avPlayer] paused in paused ? avPlayer?.pause() : avPlayer?.play() },
            skip: { [weak avPlayer] seconds in
                guard let avPlayer, avPlayer.currentTime().seconds.isFinite else { return }
                avPlayer.seek(to: CMTime(seconds: max(0, avPlayer.currentTime().seconds + seconds), preferredTimescale: 600))
            })
    }
}
