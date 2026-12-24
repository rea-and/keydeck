import AppKit
import Foundation
import Network
import Testing
@testable import KeydeckCore

/// Collects connections on localhost.
@MainActor final class Server {
    let listener: NWListener
    var connections: [NWConnection] = []

    init(_ parameters: NWParameters) async throws {
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.connections.append(connection) }
        }
        listener.start(queue: .main)
        try await waitUntil { (self.listener.port?.rawValue ?? 0) != 0 }
    }

    var endpoint: NWEndpoint { .hostPort(host: "127.0.0.1", port: listener.port!) }
}

struct TimedOut: Error {}

@MainActor func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<1000 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw TimedOut()
}

private func pairing(_ id: MacID, _ byte: UInt8) -> Pairing {
    Pairing(id: id, name: "Mac", secret: Data(repeating: byte, count: 32))
}

/// A connected main and receiver, with everything the receiver got.
@MainActor private final class Link {
    let main: Peer
    let receiver: Peer
    let received = Locked<[Message]>([])
    private let server: Server

    init(onReceive: @escaping @Sendable (Message) -> Void = { _ in }) async throws {
        server = try await Server(SecureTransport.parameters(accepting: [pairing(leftID, 1), pairing(mainID, 2), pairing(rightID, 3)]))
        main = Peer(NWConnection(to: server.endpoint, using: SecureTransport.parameters(from: mainID, to: pairing(rightID, 2))))
        let ready = Locked(0)
        let onState: @Sendable (Channel.State) -> Void = { if $0 == .ready { ready.withLock { $0 += 1 } } }
        main.start(onState: onState) { _ in }
        let server = server
        try await waitUntil { !server.connections.isEmpty }
        receiver = Peer(server.connections[0])
        receiver.start(onState: onState) { [received] message in
            received.withLock { $0.append(message) }
            onReceive(message)
        }
        try await waitUntil { ready.withLock { $0 } == 2 }
    }
}

final class FakePointer: PointerHolder {
    let calls = Locked<[String]>([])
    func park(at point: CGPoint) { calls.withLock { $0.append("park") } }
    func hold(against location: CGPoint) {}
    func release(at point: CGPoint?) { calls.withLock { $0.append("release") } }
}

@MainActor @Suite(.serialized) struct ConnectionTests {
    @Test(arguments: [(mainID, UInt8(9)), (MacID(), UInt8(2))])
    func unknownMacsAndWrongSecretsAreRefused(id: MacID, secret: UInt8) async throws {
        let server = try await Server(SecureTransport.parameters(accepting: [pairing(mainID, 2)]))
        let client = Peer(NWConnection(to: server.endpoint, using: SecureTransport.parameters(from: id, to: pairing(rightID, secret))))
        let states = Locked<[Channel.State]>([])
        client.start(onState: { state in states.withLock { $0.append(state) } }) { _ in }
        try await waitUntil { !server.connections.isEmpty }
        let peer = Peer(server.connections[0])
        peer.start(onState: { _ in }) { _ in }
        try await waitUntil { !states.withLock { $0.isEmpty } }
        #expect(states.withLock { !$0.contains(.ready) })
    }

    @Test func inputOvertakesALargeClipboard() async throws {
        let assembler = Locked(ClipboardAssembler())
        let arrived = Locked<ClipboardContent?>(nil)
        let link = try await Link { message in
            switch message {
            case .clipboardStart(let transfer): assembler.withLock { $0.start(transfer) }
            case .clipboardChunk(let chunk):
                if let content = assembler.withLock({ $0.add(chunk) }) { arrived.withLock { $0 = content } }
            default: break
            }
        }
        let image = ClipboardContent(items: [["public.png": Data((0..<20_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })]])
        link.main.send(image)
        link.main.send(.ping)
        try await waitUntil { arrived.withLock { $0 != nil } }
        #expect(arrived.withLock { $0 } == image)
        let position = link.received.withLock { $0.firstIndex(of: .ping) }
        #expect(try #require(position) < 10, "a ping must not wait for the whole image")
    }

    @Test func aNewerClipboardReplacesOneBeingSent() async throws {
        let assembler = Locked(ClipboardAssembler())
        let arrived = Locked<[ClipboardContent]>([])
        let link = try await Link { message in
            if case .clipboardStart(let transfer) = message { assembler.withLock { $0.start(transfer) } }
            if case .clipboardChunk(let chunk) = message, let content = assembler.withLock({ $0.add(chunk) }) {
                arrived.withLock { $0.append(content) }
            }
        }
        let text = ClipboardContent(items: [["public.utf8-plain-text": Data("new".utf8)]])
        link.main.send(ClipboardContent(items: [["public.png": Data(count: 30_000_000)]]))
        link.main.send(text)
        try await waitUntil { arrived.withLock { $0.last } == text }
        #expect(arrived.withLock { $0.count } == 1)
    }

    /// Captured events in, injected events out, with only the system calls replaced.
    @Test func inputTravelsFromTheMainMacToTheReceiver() async throws {
        let posted = Locked<[CGEvent]>([])
        let injector = Injector(post: { event in posted.withLock { $0.append(event) } }, onActivity: {})
        let link = try await Link { injector.handle($0) }
        let pointer = FakePointer()
        let notices = Locked<[InputEngine.Notice]>([])
        let engine = InputEngine(main: mainID, pointer: pointer) { notice in notices.withLock { $0.append(notice) } }
        engine.configure {
            $0.arrangement.set(mainID, desktop: stacked, origin: .zero)
            $0.arrangement.set(rightID, desktop: laptop, origin: CGPoint(x: 480, y: 35))
        }
        engine.setSender({ [main = link.main] in main.send($0) }, for: rightID)

        func mouse(_ type: CGEventType, dx: Double) -> Bool {
            let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: 1919.9, y: 540), mouseButton: .left)!
            event.setDoubleValueField(.mouseEventDeltaX, value: dx)
            return engine.handle(type, event)
        }
        func key(_ code: CGKeyCode, down: Bool) -> Bool {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
            return engine.handle(event.type, event)
        }
        #expect(!mouse(.mouseMoved, dx: -3))
        #expect(!key(0, down: true) && !key(0, down: false))
        #expect(mouse(.mouseMoved, dx: 5))
        #expect(mouse(.mouseMoved, dx: 50))
        #expect(mouse(.leftMouseDown, dx: 0))
        #expect(key(0, down: true))
        engine.jump(to: mainID)
        #expect(!mouse(.mouseMoved, dx: -3))

        try await waitUntil { posted.withLock { $0.count } == 6 }
        let events = posted.withLock { $0 }
        #expect(events.map(\.type) == [.mouseMoved, .mouseMoved, .leftMouseDown, .keyDown, .keyUp, .leftMouseUp],
                "the held key and button are released when control leaves")
        #expect(events[0].location == CGPoint(x: 1, y: 500) && events[1].location == CGPoint(x: 51, y: 500))
        #expect(injector.keyPresses == 1)
        #expect(pointer.calls.withLock { $0 } == ["park", "release"])
        #expect(notices.withLock { $0 } == [.activeChanged(from: mainID, to: rightID), .activeChanged(from: rightID, to: mainID)])
        #expect(events.allSatisfy { !engine.handle($0.type, $0) }, "injected events are never captured again")
    }
}

@Suite struct FormatTests {
    @Test func framesRejectBadLengths() {
        #expect(Frame.bodyLength(header: Data([0, 0, 0, 0]), limit: 100) == nil)
        #expect(Frame.bodyLength(header: Data([0, 0, 0, 101]), limit: 100) == nil)
        #expect(Frame.bodyLength(header: Data([0, 0, 1, 2]), limit: 1000) == 258)
        #expect(throws: (any Error).self) { try Frame.decode(Data([7, 1, 2])) }
    }

    @Test func eventsSurviveTheTripThroughCoreGraphics() throws {
        let scroll = ScrollEvent(lines: CGVector(dx: 0, dy: -2), points: CGVector(dx: 3, dy: -17),
                                 fixed: CGVector(dx: 0.25, dy: -1.75), continuous: true, phase: 2, momentumPhase: 0, flags: 0)
        #expect(EventReader.scroll(from: try #require(EventFactory.event(for: scroll, source: nil))) == scroll)

        for key in [KeyEvent(kind: .down, keyCode: 0, flags: 0x100008, isRepeat: true, keyboardType: 91),
                    KeyEvent(kind: .up, keyCode: 0, flags: 0, keyboardType: 91),
                    KeyEvent(kind: .modifiers, keyCode: 56, flags: 0x20002, keyboardType: 91)] {
            let event = try #require(EventFactory.event(for: key, source: nil))
            let read = EventReader.key(from: event, type: event.type)
            #expect(read.kind == key.kind && read.keyCode == key.keyCode && read.isRepeat == key.isRepeat)
            #expect(read.keyboardType == key.keyboardType && read.flags & key.flags == key.flags)
        }

        let volumeUp = MediaKeyEvent(data: 0 << 16 | 0xA << 8, flags: 0)
        let event = try #require(EventFactory.event(for: volumeUp))
        #expect(event.type == EventReader.systemDefined)
        #expect(EventReader.media(from: event)?.data == volumeUp.data)
        #expect(event.getIntegerValueField(.eventSourceUserData) == EventFactory.marker)
    }

    @Test func clipboardKeepsTextAndImagesButNotSecretsOrFiles() throws {
        let from = NSPasteboard.withUniqueName(), to = NSPasteboard.withUniqueName()
        defer { from.releaseGlobally(); to.releaseGlobally() }
        from.clearContents()
        from.setString("ciao", forType: .string)
        from.setData(Data([1, 2, 3]), forType: .init("com.example.private"))
        let content = try #require(ClipboardContent.read(from: from))
        #expect(content.write(to: to) == to.changeCount)
        #expect(to.string(forType: .string) == "ciao")
        #expect(to.data(forType: .init("com.example.private")) == nil)

        from.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        #expect(ClipboardContent.read(from: from) == nil)
        from.clearContents()
        from.writeObjects([URL(fileURLWithPath: "/etc/hosts") as NSURL])
        #expect(ClipboardContent.read(from: from) == nil)
        from.clearContents()
        #expect(ClipboardContent.read(from: from) == nil)
    }

    @Test func wakePacketAndOwnAddresses() {
        let packet = WakeOnLAN.packet(for: "aa:bb:cc:00:11:22")
        #expect(packet?.count == 102 && packet?.prefix(7) == Data([255, 255, 255, 255, 255, 255, 0xAA]))
        #expect(WakeOnLAN.packet(for: "nonsense") == nil)
        #expect(WakeOnLAN.ownAddresses().allSatisfy { WakeOnLAN.packet(for: $0) != nil })
        #expect(!WakeOnLAN.ownAddresses().isEmpty)
    }
}
