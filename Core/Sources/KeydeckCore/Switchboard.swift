import CoreGraphics
import Foundation

/// Decides, for every input event on the main Mac, which Mac it belongs to.
/// Holds no system resources: it returns what should happen, and `InputEngine` carries it out.
public struct Switchboard: Sendable {
    public enum Effect: Equatable, Sendable {
        case send(Message, to: MacID)
        /// Freeze and hide the main Mac's own pointer here.
        case park(at: CGPoint)
        /// Give the main Mac its pointer back: at a new position, or where it was parked.
        case unpark(at: CGPoint?)
        case activeChanged(from: MacID, to: MacID)
        case pointerLockChanged(Bool)
        case unreachable(MacID)
    }

    public struct Decision: Equatable, Sendable {
        /// Whether to hide the event from the main Mac.
        public var swallow: Bool
        public var effects: [Effect]

        static let pass = Decision(swallow: false, effects: [])
    }

    public let main: MacID
    public private(set) var active: MacID
    public private(set) var isPointerLocked = false
    public var arrangement = Arrangement()
    /// Receivers that are connected and allowed to inject input.
    public private(set) var reachable: Set<MacID> = []
    public var shortcuts = Shortcuts()
    /// Set while a new shortcut is being recorded.
    public var ignoresShortcuts = false
    /// Set while the main Mac is locked, when its input must only reach its own lock screen.
    public var isSuspended = false
    public var doubleClickInterval: TimeInterval = 0.5

    private var router = KeyRouter()
    private var clicks = ClickCounter()
    private var heldButtons: [Int64] = []
    /// The last pointer position on each receiver.
    private var positions: [MacID: CGPoint] = [:]

    public init(main: MacID) {
        self.main = main
        active = main
    }

    public var isControlling: Bool { active != main }

    // MARK: Events

    public mutating func move(at location: CGPoint, delta: CGVector, flags: UInt64) -> Decision {
        let point = isControlling ? positions[active] ?? .zero : location
        if heldButtons.isEmpty, !isPointerLocked, !isSuspended,
           let next = arrangement.crossing(from: active, at: point, delta: delta, reachable: reachable.union([main])) {
            return Decision(swallow: true, effects: activate(next.mac, at: next.point, mainLocation: location,
                                                             announce: false))
        }
        guard isControlling, let desktop = arrangement[active]?.desktop else { return .pass }
        let moved = desktop.move(point, by: delta)
        positions[active] = moved
        return Decision(swallow: true, effects: [.send(.pointer(PointerEvent(
            action: .move, location: moved, delta: delta, button: heldButtons.last,
            clickCount: heldButtons.isEmpty ? 0 : clicks.current, flags: flags)), to: active)])
    }

    public mutating func button(_ action: PointerEvent.Action, button: Int64, flags: UInt64,
                                time: TimeInterval) -> Decision {
        heldButtons.removeAll { $0 == button }
        if action == .down { heldButtons.append(button) }
        guard isControlling, let point = positions[active] else { return .pass }
        let count = action == .down
            ? clicks.press(button: button, at: point, time: time, interval: doubleClickInterval)
            : clicks.current
        return Decision(swallow: true, effects: [.send(.pointer(PointerEvent(
            action: action, location: point, button: button, clickCount: count, flags: flags)), to: active)])
    }

    public mutating func scroll(_ event: ScrollEvent) -> Decision {
        isControlling ? Decision(swallow: true, effects: [.send(.scroll(event), to: active)]) : .pass
    }

    public mutating func media(_ event: MediaKeyEvent) -> Decision {
        isControlling ? Decision(swallow: true, effects: [.send(.media(event), to: active)]) : .pass
    }

    public mutating func key(_ event: KeyEvent, mainLocation: CGPoint) -> Decision {
        if !ignoresShortcuts, !isSuspended, let effects = handleShortcut(event, mainLocation: mainLocation) {
            router.discard(keyCode: event.keyCode)
            return Decision(swallow: true, effects: effects)
        }
        let isDown: Bool
        switch event.kind {
        case .down: isDown = true
        case .up: isDown = false
        case .modifiers:
            guard event.keyCode != ModifierKey.capsLock,
                  let down = ModifierKey.isDown(keyCode: event.keyCode, flags: event.flags) else {
                return isControlling ? Decision(swallow: true, effects: [.send(.key(event), to: active)]) : .pass
            }
            isDown = down
        }
        switch router.route(keyCode: event.keyCode, isDown: isDown, active: active) {
        case .mac(main): return .pass
        // A Mac that is no longer active has already released everything.
        case .mac(active): return Decision(swallow: true, effects: [.send(.key(event), to: active)])
        case .mac, .nobody: return Decision(swallow: true, effects: [])
        }
    }

    // MARK: Changes from outside

    /// Moves control to a Mac directly, at the last pointer position there or its centre.
    public mutating func jump(to mac: MacID, mainLocation: CGPoint) -> [Effect] {
        guard mac != active else { return [] }
        if mac == main { return activate(main, at: nil, mainLocation: mainLocation, announce: false) }
        guard reachable.contains(mac), let desktop = arrangement[mac]?.desktop else { return [.unreachable(mac)] }
        let last = positions[mac].flatMap { desktop.contains($0) ? $0 : nil }
        return activate(mac, at: last ?? desktop.center, mainLocation: mainLocation, announce: true)
    }

    public mutating func setReachable(_ mac: MacID, _ isReachable: Bool) -> [Effect] {
        if isReachable {
            reachable.insert(mac)
            return []
        }
        reachable.remove(mac)
        return active == mac ? activate(main, at: nil, mainLocation: .zero, announce: false) : []
    }

    public mutating func setPointerLocked(_ locked: Bool) -> [Effect] {
        guard locked != isPointerLocked else { return [] }
        isPointerLocked = locked
        // Shown on the screen people are looking at.
        return (isControlling ? [.send(.pointerLock(locked), to: active)] : []) + [.pointerLockChanged(locked)]
    }

    /// The system paused input capture, so releases may have been missed. Start clean on the main Mac.
    public mutating func reset() -> [Effect] {
        router = KeyRouter()
        heldButtons = []
        return isControlling ? activate(main, at: nil, mainLocation: .zero, announce: false) : []
    }

    private mutating func handleShortcut(_ event: KeyEvent, mainLocation: CGPoint) -> [Effect]? {
        if shortcuts.returnHome.matches(event) {
            return setPointerLocked(false) + jump(to: main, mainLocation: mainLocation)
        }
        if shortcuts.togglePointerLock?.matches(event) == true { return setPointerLocked(!isPointerLocked) }
        guard let mac = shortcuts.macs.first(where: { $0.value.matches(event) })?.key else { return nil }
        return jump(to: mac, mainLocation: mainLocation)
    }

    private mutating func activate(_ mac: MacID, at point: CGPoint?, mainLocation: CGPoint,
                                   announce: Bool) -> [Effect] {
        let previous = active
        var effects: [Effect] = []
        if previous == main {
            effects.append(.park(at: mainLocation))
        } else {
            effects.append(.send(.leave, to: previous))
        }
        active = mac
        heldButtons = []
        if mac == main {
            effects.append(.unpark(at: point))
        } else {
            positions[mac] = point
            effects.append(.send(.enter(EnterEvent(location: point ?? .zero, announce: announce)), to: mac))
        }
        return effects + [.activeChanged(from: previous, to: mac)]
    }
}
