import CryptoKit
import Foundation
import Network
import Security

/// The iPhone as a remote for the iPad's player, over the local network and without iCloud (the
/// two devices can belong to different accounts).
///
/// Pairing: the iPad shows a 12-letter code (60 random bits, only while its pairing page is open).
/// The code is the TLS pre-shared key of a first connection, over which the iPad hands the iPhone
/// its own random 256-bit key; every later connection uses that key. Nothing is ever in the clear.
enum RemoteLink {
    static let controlType = "_lumenremote._tcp"
    static let pairingType = "_lumenpair._tcp"

    static func parameters(key: SymmetricKey) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let secret = key.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data("lumen-remote".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        let options = tls.securityProtocolOptions
        sec_protocol_options_add_pre_shared_key(options, secret as __DispatchData, identity as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.connectionTimeout = 8
        tcp.noDelay = true
        return NWParameters(tls: tls, tcp: tcp)
    }

    /// No 0/O, 1/I/L… 32 symbols = 5 bits each.
    private static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    static func newCode() -> String {
        String((0..<12).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] })
    }

    static func normalized(_ code: String) -> String {
        String(code.uppercased().filter { alphabet.contains($0) })
    }

    static func spaced(_ code: String) -> String {
        stride(from: 0, to: code.count, by: 4)
            .map { String(Array(code)[$0..<min($0 + 4, code.count)]) }
            .joined(separator: "-")
    }

    static func pairingKey(_ code: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(code.utf8)),
                               salt: Data("lumen-remote-pairing".utf8), outputByteCount: 32)
    }
}

/// One line of JSON each way.
struct RemoteMessage: Codable {
    enum Kind: String, Codable { case pair, state, play, pause, forward, back }
    var kind: Kind
    var pairing: RemotePairing?
    var state: RemoteState?
}

/// What the iPad hands over when pairing.
struct RemotePairing: Codable, Equatable {
    var id: String
    var key: Data
}

struct RemoteState: Codable, Equatable {
    /// nil: nothing is playing.
    var title: String?
    var subtitle: String?
    var paused = true
    var position: Double = 0
    var duration: Double = 0
    var skip: Double = 10
}

/// Newline-delimited JSON over one connection.
@MainActor
final class RemoteChannel {
    let connection: NWConnection
    var onReady: (() -> Void)?
    var onMessage: ((RemoteMessage) -> Void)?
    var onClose: (() -> Void)?
    private(set) var isReady = false
    private var buffer = Data()
    private var closed = false

    init(_ connection: NWConnection) { self.connection = connection }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch state {
                case .ready:
                    self.isReady = true
                    self.onReady?()
                    self.receive()
                // `waiting` includes a wrong key or a refused connection: don't hang on it.
                case .waiting, .failed, .cancelled: self.close()
                default: break
                }
            }
        }
        connection.start(queue: .main)
    }

    func send(_ message: RemoteMessage, then done: (() -> Void)? = nil) {
        guard var data = try? JSONEncoder().encode(message) else { return }
        data.append(0x0A)
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                if error != nil { self?.close() } else { done?() }
            }
        })
    }

    func close() {
        guard !closed else { return }
        closed = true
        isReady = false
        connection.stateUpdateHandler = nil
        connection.cancel()
        let callback = onClose
        onClose = nil
        onMessage = nil
        onReady = nil
        callback?()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, complete, error in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                if let data { self.buffer.append(data) }
                while let end = self.buffer.firstIndex(of: 0x0A) {
                    let line = Data(self.buffer[self.buffer.startIndex..<end])
                    self.buffer = Data(self.buffer[self.buffer.index(after: end)...])
                    if let message = try? JSONDecoder().decode(RemoteMessage.self, from: line) { self.onMessage?(message) }
                    if self.closed { return }
                }
                if complete || error != nil || self.buffer.count > 65_536 { self.close() } else { self.receive() }
            }
        }
    }
}
