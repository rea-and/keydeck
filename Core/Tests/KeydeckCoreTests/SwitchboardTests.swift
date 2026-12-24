import CoreGraphics
import Foundation
import Testing
@testable import KeydeckCore

private let chord: UInt64 = Shortcut.control | Shortcut.option | Shortcut.command
private let somewhere = CGPoint(x: 700, y: 500)

/// Left laptop, main Mac, right laptop, all in a row. A class, because test macros cannot call mutating methods.
private final class Board {
    var state = Switchboard(main: mainID)

    init(reachable: [MacID] = [leftID, rightID]) {
        state.arrangement.set(mainID, desktop: stacked, origin: .zero)
        state.arrangement.set(leftID, desktop: laptop, origin: CGPoint(x: -300, y: 35))
        state.arrangement.set(rightID, desktop: laptop, origin: CGPoint(x: 480, y: 35))
        state.shortcuts.assignDefault(to: leftID)
        state.shortcuts.assignDefault(to: rightID)
        for mac in reachable { _ = state.setReachable(mac, true) }
    }

    func move(_ dx: CGFloat, _ dy: CGFloat = 0, at location: CGPoint = CGPoint(x: 1919.9, y: 540)) -> Switchboard.Decision {
        state.move(at: location, delta: CGVector(dx: dx, dy: dy), flags: 0)
    }
    func button(_ action: PointerEvent.Action, time: TimeInterval = 0) -> Switchboard.Decision {
        state.button(action, button: 0, flags: 0, time: time)
    }
    func key(_ code: UInt16, _ kind: KeyEvent.Kind = .down, flags: UInt64 = 0) -> Switchboard.Decision {
        state.key(KeyEvent(kind: kind, keyCode: code, flags: flags), mainLocation: somewhere)
    }
    func reset() -> [Switchboard.Effect] { state.reset() }
    func setReachable(_ mac: MacID, _ value: Bool) -> [Switchboard.Effect] { state.setReachable(mac, value) }
}

@Suite struct SwitchboardTests {
    @Test func crossingHandsOverAndComesBack() {
        let board = Board()
        #expect(board.move(5) == .init(swallow: true, effects: [
            .park(at: CGPoint(x: 1919.9, y: 540)),
            .send(.enter(EnterEvent(location: CGPoint(x: 1, y: 500))), to: rightID),
            .activeChanged(from: mainID, to: rightID),
        ]))
        #expect(board.move(10, 5).effects == [.send(.pointer(PointerEvent(
            action: .move, location: CGPoint(x: 11, y: 505), delta: CGVector(dx: 10, dy: 5))), to: rightID)])
        _ = board.move(-10, -5)
        #expect(board.move(-10).effects == [
            .send(.leave, to: rightID), .unpark(at: CGPoint(x: 1918, y: 540)), .activeChanged(from: rightID, to: mainID),
        ])
        #expect(board.move(3, at: somewhere) == .pass)
    }

    @Test func draggingAndLockingStopTheCrossing() {
        let board = Board()
        _ = board.button(.down)
        #expect(board.move(5) == .pass)
        _ = board.button(.up)
        #expect(board.key(37, flags: chord).effects == [.pointerLockChanged(true)])
        #expect(board.move(5) == .pass)
        #expect(board.key(37, .up, flags: chord).swallow)
        #expect(board.key(37, flags: chord).effects == [.pointerLockChanged(false)])
        #expect(board.state.active == mainID)
        _ = board.move(5)
        #expect(board.state.active == rightID)
    }

    @Test func dragOnAReceiverStaysThere() {
        let board = Board()
        _ = board.move(5)
        _ = board.button(.down)
        #expect(board.move(-50).effects == [.send(.pointer(PointerEvent(
            action: .move, location: CGPoint(x: 0, y: 500), delta: CGVector(dx: -50, dy: 0), button: 0, clickCount: 1)), to: rightID)])
        #expect(board.state.active == rightID)
    }

    @Test func shortcutsJumpDirectlyBetweenReceivers() {
        let board = Board()
        #expect(board.key(19, flags: chord).effects == [
            .park(at: somewhere),
            .send(.enter(EnterEvent(location: CGPoint(x: 750, y: 500), announce: true)), to: rightID),
            .activeChanged(from: mainID, to: rightID),
        ])
        #expect(board.key(18, flags: chord).effects == [
            .send(.leave, to: rightID),
            .send(.enter(EnterEvent(location: CGPoint(x: 750, y: 500), announce: true)), to: leftID),
            .activeChanged(from: rightID, to: leftID),
        ])
        #expect(board.key(53, flags: chord).effects == [
            .send(.leave, to: leftID), .unpark(at: nil), .activeChanged(from: leftID, to: mainID),
        ])
        // The releases belong to nobody.
        for code: UInt16 in [18, 19, 53] { #expect(board.key(code, .up) == .init(swallow: true, effects: [])) }
    }

    @Test func returnHomeAlwaysUnlocksThePointer() {
        let board = Board()
        _ = board.key(19, flags: chord)
        _ = board.key(37, flags: chord)
        #expect(Array(board.key(53, flags: chord).effects.prefix(2)) == [.send(.pointerLock(false), to: rightID), .pointerLockChanged(false)])
        #expect(board.state.active == mainID && !board.state.isPointerLocked)
    }

    @Test func keysStayWithTheMacThatSawThePress() {
        let board = Board()
        #expect(board.key(55, .modifiers, flags: 0x100008) == .pass)
        _ = board.move(5)
        #expect(board.key(8, flags: 0x100008).effects.count == 1)
        #expect(board.key(55, .modifiers, flags: 0) == .pass)
        _ = board.key(18, flags: chord)
        #expect(board.key(8) == .init(swallow: true, effects: []))
        #expect(board.key(8, .up) == .init(swallow: true, effects: []))
        #expect(board.key(8).effects == [.send(.key(KeyEvent(kind: .down, keyCode: 8, flags: 0)), to: leftID)])
    }

    @Test func losingTheActiveMacReturnsControl() {
        let board = Board()
        _ = board.move(5)
        #expect(board.setReachable(leftID, false) == [])
        #expect(board.setReachable(rightID, false) == [
            .send(.leave, to: rightID), .unpark(at: nil), .activeChanged(from: rightID, to: mainID),
        ])
        #expect(board.key(19, flags: chord).effects == [.unreachable(rightID)])
        #expect(board.move(5) == .pass)
        #expect(board.reset() == [])
    }

    @Test func doubleClicksFollowTheReceiversPointer() {
        let board = Board()
        _ = board.move(5)
        func count(_ decision: Switchboard.Decision) -> Int64? {
            if case .send(.pointer(let event), _) = decision.effects.first { event.clickCount } else { nil }
        }
        #expect(count(board.button(.down, time: 1)) == 1)
        #expect(count(board.button(.up, time: 1.1)) == 1)
        #expect(count(board.button(.down, time: 1.2)) == 2)
        _ = board.button(.up, time: 1.3)
        _ = board.move(100)
        #expect(count(board.button(.down, time: 1.4)) == 1)
    }

    @Test func recordingAShortcutDoesNotTriggerIt() {
        let board = Board()
        board.state.ignoresShortcuts = true
        #expect(board.key(19, flags: chord) == .pass)
    }

    @Test func nothingLeavesALockedMainMac() {
        let board = Board()
        board.state.isSuspended = true
        #expect(board.move(5) == .pass)
        #expect(board.key(19, flags: chord) == .pass)
        #expect(board.state.active == mainID)
    }

    @Test func defaultShortcutsAreUniqueAndSafe() {
        var shortcuts = Shortcuts()
        for _ in 0..<12 { shortcuts.assignDefault(to: MacID()) }
        #expect(shortcuts.macs.count == 9)
        #expect(Set(shortcuts.all).count == shortcuts.all.count)
        #expect(shortcuts.all.allSatisfy { $0.isUsable })
        #expect(!Shortcut(keyCode: 0, modifiers: Shortcut.shift).isUsable)
    }
}
