import CryptoKit
import Foundation
import Network
import Security

/// A Mac this one trusts, and the secret they share.
public struct Pairing: Codable, Equatable, Identifiable, Sendable {
    public var id: MacID
    public var name: String
    public var secret: Data

    public init(id: MacID, name: String, secret: Data) {
        self.id = id
        self.name = name
        self.secret = secret
    }
}

public enum SecureTransport {
    /// TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256: both sides must hold the shared secret, and
    /// recorded traffic stays unreadable even if that secret leaks later.
    private static let suite: UInt16 = 0xCCAC

    /// For a receiver, which accepts any main Mac it is paired with.
    public static func parameters(accepting pairings: [Pairing]) -> NWParameters {
        parameters(keys: pairings.map { ($0.id, $0.secret) })
    }

    /// For the main Mac, which identifies itself so the receiver can pick the right secret.
    public static func parameters(from own: MacID, to pairing: Pairing) -> NWParameters {
        parameters(keys: [(own, pairing.secret)])
    }

    private static func parameters(keys: [(MacID, Data)]) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        for (id, secret) in keys {
            sec_protocol_options_add_pre_shared_key(options, dispatchData(secret), dispatchData(Data(id.uuidString.utf8)))
        }
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: suite)!)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 2
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.serviceClass = .interactiveVideo
        return parameters
    }

    private static func dispatchData(_ data: Data) -> __DispatchData {
        data.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData
    }
}

/// Agrees on a secret with a Mac that has never been seen before. Both screens show a six-digit code,
/// and nothing is trusted until people confirm on both that the codes match.
///
/// The side that starts commits to its key before seeing the other's, so someone in between gets a
/// single one-in-a-million guess instead of being able to search for a matching code.
public struct PairingHandshake: Sendable {
    public struct Device: Codable, Equatable, Sendable {
        public var id: MacID
        public var name: String

        public init(id: MacID, name: String) {
            self.id = id
            self.name = name
        }

        /// Names come from the network and are shown on screen.
        var sanitized: Device {
            let clean = name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
            return Device(id: id, name: String(String.UnicodeScalarView(clean)).prefix(64).description)
        }
    }

    struct Offer: Codable, Equatable, Sendable {
        var device: Device
        var publicKey: Data
        var nonce: Data

        var transcript: Data {
            var data = Data()
            for part in [Data(device.id.uuidString.utf8), Data(device.name.utf8), publicKey, nonce] {
                data.append(withUnsafeBytes(of: UInt32(part.count).bigEndian) { Data($0) })
                data.append(part)
            }
            return data
        }
    }

    enum Wire: Codable, Equatable, Sendable {
        case commitment(Data)
        case reply(Offer)
        case reveal(Offer)
        case confirmed(Data)
        case cancelled
    }

    public enum Failure: Error, Equatable {
        case unexpectedMessage, tampered, cancelled
    }

    private struct Agreement: Sendable {
        var device: Device
        var secret: Data
        var code: String
        var ownProof: Data
        var expectedProof: Data
    }

    let isInitiator: Bool
    private let privateKey = Curve25519.KeyAgreement.PrivateKey()
    private let offer: Offer
    private var commitment: Data?
    private var agreement: Agreement?
    private var confirmedHere = false
    private var confirmedThere = false

    init(device: Device, isInitiator: Bool) {
        self.isInitiator = isInitiator
        let nonce = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        offer = Offer(device: device.sanitized, publicKey: privateKey.publicKey.rawRepresentation, nonce: nonce)
    }

    /// What to show once both offers are known.
    var code: String? { agreement?.code }
    var otherDevice: Device? { agreement?.device }

    /// Set only when people on both sides have confirmed.
    var result: Pairing? {
        guard confirmedHere, confirmedThere, let agreement else { return nil }
        return Pairing(id: agreement.device.id, name: agreement.device.name, secret: agreement.secret)
    }

    func opening() -> Wire? {
        isInitiator ? .commitment(Data(SHA256.hash(data: offer.transcript))) : nil
    }

    mutating func confirm() -> Wire? {
        guard let agreement, !confirmedHere else { return nil }
        confirmedHere = true
        return .confirmed(agreement.ownProof)
    }

    /// Handles a message and returns the answer to send, if any.
    mutating func receive(_ message: Wire) throws -> Wire? {
        switch message {
        case .commitment(let hash):
            guard !isInitiator, commitment == nil else { throw Failure.unexpectedMessage }
            commitment = hash
            return .reply(offer)
        case .reply(let other):
            guard isInitiator, agreement == nil else { throw Failure.unexpectedMessage }
            agreement = try agree(initiator: offer, responder: other, other: other)
            return .reveal(offer)
        case .reveal(let other):
            guard !isInitiator, agreement == nil, let commitment else { throw Failure.unexpectedMessage }
            guard Data(SHA256.hash(data: other.transcript)) == commitment else { throw Failure.tampered }
            agreement = try agree(initiator: other, responder: offer, other: other)
            return nil
        case .confirmed(let proof):
            guard let agreement, !confirmedThere else { throw Failure.unexpectedMessage }
            guard proof == agreement.expectedProof else { throw Failure.tampered }
            confirmedThere = true
            return nil
        case .cancelled:
            throw Failure.cancelled
        }
    }

    private func agree(initiator: Offer, responder: Offer, other: Offer) throws -> Agreement {
        guard other.device.id != offer.device.id else { throw Failure.unexpectedMessage }
        let shared = try privateKey.sharedSecretFromKeyAgreement(
            with: Curve25519.KeyAgreement.PublicKey(rawRepresentation: other.publicKey))
        let transcript = Data(SHA256.hash(data: initiator.transcript + responder.transcript))
        func derive(_ purpose: String) -> Data {
            shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript, sharedInfo: Data(purpose.utf8),
                                           outputByteCount: 32).withUnsafeBytes { Data($0) }
        }
        let number = derive("keydeck code").prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 1_000_000
        let proofs = [derive("keydeck initiator confirms"), derive("keydeck responder confirms")]
        return Agreement(device: other.device.sanitized, secret: derive("keydeck pairing secret"),
                         code: String(format: "%06d", Int(number)),
                         ownProof: proofs[isInitiator ? 0 : 1], expectedProof: proofs[isInitiator ? 1 : 0])
    }
}

/// Runs a `PairingHandshake` over a connection.
@MainActor
public final class PairingSession {
    public enum Event: Equatable, Sendable {
        case showCode(String, PairingHandshake.Device)
        case paired(Pairing)
        case failed(String)
    }

    private let channel: Channel
    private var handshake: PairingHandshake
    private var onEvent: ((Event) -> Void)?

    public init(_ connection: NWConnection, device: PairingHandshake.Device, isInitiator: Bool) {
        channel = Channel(connection, bodyLimit: 4096)
        handshake = PairingHandshake(device: device, isInitiator: isInitiator)
    }

    public func start(onEvent: @escaping (Event) -> Void) {
        self.onEvent = onEvent
        channel.start(onState: { [weak self] state in
            onMain { self?.handle(state) }
        }, onFrame: { [weak self] body in
            onMain { self?.receive(body) }
        })
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(120))
            self?.fail("Pairing took too long. Try again.")
        }
    }

    public func confirm() {
        handshake.confirm().map(send)
        finishIfDone()
    }

    public func cancel() {
        onEvent = nil
        send(.cancelled)
        channel.close()
    }

    private func handle(_ state: Channel.State) {
        switch state {
        case .ready: handshake.opening().map(send)
        case .closed(let reason): fail("The connection was lost. \(reason ?? "")")
        }
    }

    private func receive(_ body: Data) {
        guard onEvent != nil else { return }
        do {
            let hadCode = handshake.code != nil
            let answer = try handshake.receive(JSONDecoder().decode(PairingHandshake.Wire.self, from: body))
            answer.map(send)
            if !hadCode, let code = handshake.code, let device = handshake.otherDevice {
                onEvent?(.showCode(code, device))
            }
            finishIfDone()
        } catch PairingHandshake.Failure.cancelled {
            fail("Pairing was cancelled on the other Mac.")
        } catch {
            fail("The other Mac sent something unexpected, so pairing was stopped.")
        }
    }

    private func finishIfDone() {
        guard let pairing = handshake.result, let onEvent else { return }
        self.onEvent = nil
        channel.close()
        onEvent(.paired(pairing))
    }

    private func fail(_ message: String) {
        guard let onEvent else { return }
        self.onEvent = nil
        channel.cancel()
        onEvent(.failed(message))
    }

    private func send(_ message: PairingHandshake.Wire) {
        if let body = try? JSONEncoder().encode(message) { channel.send(body) }
    }
}

/// Runs work on the main actor, in the order it was submitted.
public func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
    DispatchQueue.main.async { MainActor.assumeIsolated(work) }
}
