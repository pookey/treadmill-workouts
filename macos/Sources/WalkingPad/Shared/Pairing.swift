import CryptoKit
import Foundation
import Network
import PadKit
import Security
import SwiftUI

/// The key the Mac and iPhone apps share once they're paired. It lives in the keychain, and encrypts and
/// authenticates the link between them, so nothing else on the network can read it or drive the belt.
enum PairKey {
    struct Stored: Codable { var key: Data; var peer: String }
    private static let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "io.github.pookey.walkingpad.pair", kSecAttrAccount: "peer"]

    static func load() -> Stored? {
        // For tests with the simulator: the same 64 hex digits on both sides.
        if let hex = ProcessInfo.processInfo.environment["WALKINGPAD_PAIR_KEY"], hex.count == 64 {
            let c = Array(hex)
            return Stored(key: Data(stride(from: 0, to: 64, by: 2).compactMap { UInt8(String(c[$0...($0 + 1)]), radix: 16) }), peer: "")
        }
        var out: CFTypeRef?
        let q = query.merging([kSecReturnData: true]) { a, _ in a }
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return try? JSONDecoder().decode(Stored.self, from: d)
    }

    @discardableResult
    static func save(_ s: Stored) -> Bool {
        guard let d = try? JSONEncoder().encode(s) else { return false }
        SecItemDelete(query as CFDictionary)
        // Readable while locked: the iPhone reconnects in the background during a workout.
        let add = query.merging([kSecValueData: d, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { a, _ in a }
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func delete() { SecItemDelete(query as CFDictionary) }

    /// TLS with that key as its only credential.
    static func parameters(_ key: Data) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let o = tls.securityProtocolOptions
        func dispatch(_ d: Data) -> __DispatchData { d.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData }
        sec_protocol_options_add_pre_shared_key(o, dispatch(key), dispatch(Data("walkingpad".utf8)))
        sec_protocol_options_append_tls_ciphersuite(o, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        sec_protocol_options_set_min_tls_protocol_version(o, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(o, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        return NWParameters(tls: tls, tcp: tcp)
    }
}

/// Pairs the Mac (`host`) with the iPhone. Both make a throwaway key and show the same six digits, worked out
/// from both keys; if the digits match on the two screens, nobody is in between, and both keep the shared key.
/// The iPhone commits to its key before it sees the Mac's, so a middleman can't search for matching digits.
@MainActor
final class Pairing: ObservableObject {
    enum Step: Equatable { case looking, compare(code: String, peer: String), waiting(peer: String), done(peer: String), failed(String) }
    @Published private(set) var step = Step.looking

    private enum Message: Codable { case commit(hash: Data, name: String), key(Data, name: String), reveal(key: Data, nonce: Data), match, saved }
    private let host: Bool
    private let name: String
    private let onPaired: () -> Void
    private let mine = Curve25519.KeyAgreement.PrivateKey()
    private let nonce = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var buffer = Data()
    private var commitment: Data?
    private var theirs: Data?
    private var peer = ""
    private var secret: Data?
    private var iSaidYes = false, theySaidYes = false
    private var iSaved = false, theySaved = false

    init(host: Bool, name: String, onPaired: @escaping () -> Void) {
        self.host = host
        self.name = name
        self.onPaired = onPaired
        if host { listen() } else { browse() }
    }

    func stop() {
        // Never leave one side paired and the other not.
        if iSaved, !theySaved { PairKey.delete(); iSaved = false }
        listener?.cancel(); browser?.cancel(); connection?.cancel()
        listener = nil; browser = nil; connection = nil
    }

    private func fail(_ why: String) {
        if case .done = step { return }
        stop()
        step = .failed(why)
    }

    private func listen() {
        guard let l = try? NWListener(using: .tcp) else { fail("Couldn't listen on the network."); return }
        l.service = NWListener.Service(name: name, type: LiveLink.pairingType)
        l.newConnectionHandler = { [weak self] c in
            Task { @MainActor in
                guard let self, self.connection == nil else { c.cancel(); return }
                self.open(c)
            }
        }
        l.stateUpdateHandler = { [weak self] s in
            if case let .failed(e) = s { Task { @MainActor in self?.fail(e.localizedDescription) } }
        }
        l.start(queue: .main)
        listener = l
    }

    private func browse() {
        let b = NWBrowser(for: .bonjour(type: LiveLink.pairingType, domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in
                guard let self, self.connection == nil, let r = results.first else { return }
                self.open(NWConnection(to: r.endpoint, using: .tcp))
            }
        }
        b.start(queue: .main)
        browser = b
    }

    private func open(_ c: NWConnection) {
        connection = c
        c.stateUpdateHandler = { [weak self] s in
            Task { @MainActor in
                guard let self, self.connection === c else { return }
                switch s {
                case .ready:
                    if !self.host {
                        self.send(.commit(hash: Data(SHA256.hash(data: self.mine.publicKey.rawRepresentation + self.nonce)), name: self.name))
                    }
                case .failed, .cancelled: self.fail("The connection was lost. Try again.")
                default: break
                }
            }
        }
        c.start(queue: .main)
        receive(c)
    }

    private func send(_ m: Message) {
        guard var d = try? JSONEncoder().encode(m) else { return }
        d.append(0x0A)
        connection?.send(content: d, completion: .contentProcessed { _ in })
    }

    private func receive(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, done, error in
            Task { @MainActor in
                guard let self, self.connection === c else { return }
                self.buffer += data ?? Data()
                while let nl = self.buffer.firstIndex(of: 0x0A) {
                    let line = Data(self.buffer[self.buffer.startIndex..<nl])
                    self.buffer.removeSubrange(self.buffer.startIndex...nl)
                    guard let m = try? JSONDecoder().decode(Message.self, from: line) else { self.fail("Pairing went wrong. Try again."); return }
                    self.handle(m)
                }
                if self.buffer.count > 8192 { self.fail("Pairing went wrong. Try again."); return }
                if done || error != nil { self.fail("The other device stopped pairing.") } else { self.receive(c) }
            }
        }
    }

    private func handle(_ m: Message) {
        switch m {
        case let .commit(hash, name) where host && commitment == nil:
            commitment = hash
            peer = String(name.prefix(60))
            send(.key(mine.publicKey.rawRepresentation, name: self.name))
        case let .key(k, name) where !host && theirs == nil:
            theirs = k
            peer = String(name.prefix(60))
            send(.reveal(key: mine.publicKey.rawRepresentation, nonce: nonce))
            agree(hostKey: k, guestKey: mine.publicKey.rawRepresentation, nonce: nonce)
        case let .reveal(k, n) where host && commitment != nil && theirs == nil:
            guard Data(SHA256.hash(data: k + n)) == commitment else { fail("Pairing went wrong. Try again."); return }
            theirs = k
            agree(hostKey: mine.publicKey.rawRepresentation, guestKey: k, nonce: n)
        case .match where secret != nil:
            theySaidYes = true
            finishIfAgreed()
        case .saved where secret != nil:
            theySaved = true
            finishIfSaved()
        default:
            fail("Pairing went wrong. Try again.")
        }
    }

    private func agree(hostKey: Data, guestKey: Data, nonce: Data) {
        guard let t = theirs, let pub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: t),
              let shared = try? mine.sharedSecretFromKeyAgreement(with: pub) else { fail("Pairing went wrong. Try again."); return }
        let transcript = Data(SHA256.hash(data: Data("walkingpad pair".utf8) + hostKey + guestKey + nonce))
        secret = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript, sharedInfo: Data("link".utf8), outputByteCount: 32)
            .withUnsafeBytes { Data($0) }
        let n = transcript.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } % 1_000_000
        let digits = String(format: "%06d", n)
        step = .compare(code: "\(digits.prefix(3)) \(digits.suffix(3))", peer: peer)
    }

    /// The digits are the same on both screens.
    func matches() {
        iSaidYes = true
        send(.match)
        step = .waiting(peer: peer)
        finishIfAgreed()
    }

    func differs() { fail("The digits didn't match, so nothing was paired. Try again.") }

    private func finishIfAgreed() {
        guard iSaidYes, theySaidYes, !iSaved, let secret else { return }
        guard PairKey.save(.init(key: secret, peer: peer)) else { fail("Couldn't store the key in the keychain."); return }
        iSaved = true
        send(.saved)
        finishIfSaved()
    }

    /// Paired only once both have stored the key.
    private func finishIfSaved() {
        guard iSaved, theySaved else { return }
        step = .done(peer: peer)
        onPaired()
        // Let the last message out before closing.
        Task { try? await Task.sleep(for: .seconds(1)); stop() }
    }
}

/// The pairing window, the same on both devices.
struct PairingView: View {
    @StateObject private var pairing: Pairing
    @Environment(\.dismiss) private var dismiss
    private let other: String

    init(link: SessionLink, onPaired: @escaping () -> Void) {
        let host = !compactLayout
        other = host ? "iPhone" : "Mac"
        let name = link.deviceName
        _pairing = StateObject(wrappedValue: Pairing(host: host, name: name, onPaired: onPaired))
    }

    var body: some View {
        VStack(spacing: 18) {
            Text("Pair with your \(other)").font(.title2.bold())
            switch pairing.step {
            case .looking:
                ProgressView()
                Text("On the \(other), open Walking Pad, then Settings › Pair with \(compactLayout ? "iPhone" : "Mac"). Both need to be on the same network.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
            case let .compare(code, peer):
                Text("Does \(peer) show the same digits?")
                Text(code).font(.system(size: 52, weight: .heavy, design: .rounded).monospacedDigit()).textSelection(.disabled)
                HStack {
                    Button("No") { pairing.differs() }
                    Button("Yes, They Match") { pairing.matches() }.buttonStyle(.borderedProminent)
                }
            case let .waiting(peer):
                ProgressView()
                Text("Now confirm on \(peer).").foregroundStyle(.secondary)
            case let .done(peer):
                Label("Paired with \(peer)", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
            case let .failed(why):
                Label(why, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).multilineTextAlignment(.center)
            }
            Button({ if case .done = pairing.step { "Done" } else { "Close" } }()) { dismiss() }
        }
        .padding(28)
        .frame(minWidth: compactLayout ? nil : 420, minHeight: 280)
        .onDisappear { pairing.stop() }
    }
}
