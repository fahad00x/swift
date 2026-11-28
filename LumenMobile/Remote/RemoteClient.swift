import CryptoKit
import Foundation
import Network
import Observation
import UIKit

/// iPhone: finds the paired iPad on the local network and controls its player.
@MainActor
@Observable
final class RemoteClient {
    static let shared = RemoteClient()
    static var isSupported: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    enum PairingStep: Equatable { case idle, searching, paired, failed }

    private(set) var isPaired = false
    private(set) var isConnected = false
    private(set) var state: RemoteState?
    private(set) var pairingStep: PairingStep = .idle

    @ObservationIgnored private var pairing: RemotePairing?
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var channel: RemoteChannel?
    @ObservationIgnored private var endpoint: NWEndpoint?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var active = false

    @ObservationIgnored private var pairingBrowser: NWBrowser?
    @ObservationIgnored private var pairingChannels: [NWEndpoint: RemoteChannel] = [:]
    @ObservationIgnored private var pairingTimeout: Task<Void, Never>?

    private static let keychainKey = "remoteClientPairing"

    private init() {
        if let saved = Keychain.get(Self.keychainKey) {
            pairing = try? JSONDecoder().decode(RemotePairing.self, from: Data(saved.utf8))
        }
        isPaired = pairing != nil
    }

    // MARK: Connection

    func activate() {
        active = true
        guard Self.isSupported, let pairing, browser == nil else { return }
        let browser = NWBrowser(for: .bonjour(type: RemoteLink.controlType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.endpoint = results.map(\.endpoint).first { Self.name($0) == pairing.id }
                self.connect()
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func deactivate() {
        active = false
        retry?.cancel()
        browser?.cancel()
        browser = nil
        endpoint = nil
        drop()
    }

    private func drop() {
        let old = channel
        channel = nil
        isConnected = false
        state = nil
        old?.close()
    }

    private func connect() {
        guard active, channel == nil, let pairing, let endpoint else { return }
        let channel = RemoteChannel(NWConnection(to: endpoint, using: RemoteLink.parameters(key: SymmetricKey(data: pairing.key))))
        self.channel = channel
        channel.onReady = { [weak self] in self?.isConnected = true }
        channel.onMessage = { [weak self] message in
            if message.kind == .state { self?.state = message.state }
        }
        channel.onClose = { [weak self, weak channel] in
            guard let self, self.channel === channel else { return }
            drop()
            retry?.cancel()
            // The service may still be listed (iPad coming back): try again while it is.
            retry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                self?.connect()
            }
        }
        channel.start()
    }

    private static func name(_ endpoint: NWEndpoint) -> String? {
        if case .service(let name, _, _, _) = endpoint { return name }
        return nil
    }

    // MARK: Commands

    /// Says what it wants (play or pause), so a repeated tap can't flip it back.
    func togglePause() {
        guard var current = state, current.title != nil else { return }
        channel?.send(RemoteMessage(kind: current.paused ? .play : .pause))
        current.paused.toggle()
        state = current
    }

    func skip(forward: Bool) { channel?.send(RemoteMessage(kind: forward ? .forward : .back)) }

    // MARK: Pairing

    func pair(code typed: String) {
        cancelPairing()
        pairingStep = .searching
        let key = RemoteLink.pairingKey(RemoteLink.normalized(typed))
        let browser = NWBrowser(for: .bonjour(type: RemoteLink.pairingType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated {
                guard let self, self.pairingStep == .searching else { return }
                // Several iPads may be pairing: only the one showing this code accepts it.
                for endpoint in results.map(\.endpoint) where self.pairingChannels[endpoint] == nil {
                    self.tryPairing(endpoint, key: key)
                }
            }
        }
        browser.start(queue: .main)
        pairingBrowser = browser
        pairingTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, let self, pairingStep == .searching else { return }
            cancelPairing()
            pairingStep = .failed
        }
    }

    private func tryPairing(_ endpoint: NWEndpoint, key: SymmetricKey) {
        let channel = RemoteChannel(NWConnection(to: endpoint, using: RemoteLink.parameters(key: key)))
        pairingChannels[endpoint] = channel
        channel.onMessage = { [weak self] message in
            guard let self, pairingStep == .searching, message.kind == .pair,
                  let new = message.pairing, new.key.count == 32 else { return }
            save(new)
            cancelPairing()
            pairingStep = .paired
            deactivate()
            activate()
        }
        channel.start()
    }

    func cancelPairing() {
        pairingTimeout?.cancel()
        pairingBrowser?.cancel()
        pairingBrowser = nil
        for channel in pairingChannels.values { channel.close() }
        pairingChannels = [:]
        pairingStep = .idle
    }

    func forget() {
        cancelPairing()
        deactivate()
        active = true
        save(nil)
    }

    private func save(_ new: RemotePairing?) {
        pairing = new
        isPaired = new != nil
        let data = new.flatMap { try? JSONEncoder().encode($0) }
        Keychain.set(data.map { String(decoding: $0, as: UTF8.self) }, for: Self.keychainKey)
    }
}
