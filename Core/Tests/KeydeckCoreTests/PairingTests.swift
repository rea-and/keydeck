import CoreGraphics
import Foundation
import Network
import Testing
@testable import KeydeckCore

private let studio = PairingHandshake.Device(id: mainID, name: "Studio")
private let book = PairingHandshake.Device(id: rightID, name: "Book")

@Suite struct PairingTests {
    @Test func bothSidesGetTheSameCodeAndSecret() throws {
        var a = PairingHandshake(device: studio, isInitiator: true)
        var b = PairingHandshake(device: book, isInitiator: false)
        let reveal = try a.receive(try b.receive(a.opening()!)!)!
        #expect(try b.receive(reveal) == nil)
        #expect(a.code == b.code && a.code?.count == 6)

        let fromA = a.confirm()!
        #expect(try b.receive(fromA) == nil)
        #expect(a.result == nil && b.result == nil, "one confirmation is not enough")
        #expect(try a.receive(b.confirm()!) == nil)
        #expect(a.result?.secret == b.result?.secret && a.result?.secret.count == 32)
        #expect(a.result?.name == "Book" && b.result?.name == "Studio")
    }

    /// Someone relaying between the two Macs runs two separate handshakes, so the codes differ.
    @Test func someoneInBetweenChangesTheCode() throws {
        var differing = 0
        for _ in 0..<20 {
            var a = PairingHandshake(device: studio, isInitiator: true), b = PairingHandshake(device: book, isInitiator: false)
            var fakeB = PairingHandshake(device: book, isInitiator: false), fakeA = PairingHandshake(device: studio, isInitiator: true)
            _ = try fakeB.receive(try a.receive(try fakeB.receive(a.opening()!)!)!)
            _ = try b.receive(try fakeA.receive(try b.receive(fakeA.opening()!)!)!)
            if a.code != b.code { differing += 1 }
            #expect(throws: PairingHandshake.Failure.tampered) { try b.receive(a.confirm()!) }
        }
        #expect(differing >= 19)
    }

    @Test func aKeySwappedAfterCommittingIsRejected() throws {
        let a = PairingHandshake(device: studio, isInitiator: true)
        var other = PairingHandshake(device: studio, isInitiator: true), b = PairingHandshake(device: book, isInitiator: false)
        let reply = try b.receive(a.opening()!)!
        let swapped = try other.receive(reply)!
        #expect(throws: PairingHandshake.Failure.tampered) { try b.receive(swapped) }
    }

    @Test func outOfOrderMessagesAndControlCharactersAreHandled() {
        var a = PairingHandshake(device: studio, isInitiator: true), b = PairingHandshake(device: book, isInitiator: false)
        #expect(a.confirm() == nil)
        #expect(throws: PairingHandshake.Failure.unexpectedMessage) { try a.receive(.commitment(Data())) }
        #expect(throws: PairingHandshake.Failure.unexpectedMessage) { try b.receive(.confirmed(Data())) }
        #expect(PairingHandshake.Device(id: mainID, name: "A\nB" + String(repeating: "x", count: 99)).sanitized.name.count == 64)
    }

    @MainActor @Test func pairsOverARealConnection() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let server = try await Server(parameters)
        let client = PairingSession(NWConnection(to: server.endpoint, using: .tcp), device: studio, isInitiator: true)
        var clientEvents: [PairingSession.Event] = [], serverEvents: [PairingSession.Event] = []
        client.start { clientEvents.append($0) }
        try await waitUntil { !server.connections.isEmpty }
        let host = PairingSession(server.connections[0], device: book, isInitiator: false)
        host.start { serverEvents.append($0) }

        try await waitUntil { clientEvents.count == 1 && serverEvents.count == 1 }
        guard case .showCode(let shown, _) = clientEvents[0], case .showCode(let other, _) = serverEvents[0] else {
            Issue.record("no code"); return
        }
        #expect(shown == other)
        client.confirm()
        host.confirm()
        try await waitUntil { clientEvents.count == 2 && serverEvents.count == 2 }
        guard case .paired(let atMain) = clientEvents[1], case .paired(let atReceiver) = serverEvents[1] else {
            Issue.record("not paired"); return
        }
        #expect(atMain.secret == atReceiver.secret && atMain.id == rightID && atReceiver.id == mainID)
    }
}
