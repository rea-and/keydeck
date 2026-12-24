import CoreGraphics
import Foundation

/// Freezes, hides and restores the main Mac's own pointer.
public protocol PointerHolder: Sendable {
    func park(at point: CGPoint)
    /// Called with every move while parked, in case the pointer drifted.
    func hold(against location: CGPoint)
    func release(at point: CGPoint?)
}

/// Feeds captured events through the `Switchboard` and carries out its decisions.
/// Everything happens under one lock, so messages leave in the order the decisions were made.
public final class InputEngine: Sendable {
    public enum Notice: Equatable, Sendable {
        case activeChanged(from: MacID, to: MacID)
        case pointerLockChanged(Bool)
        case unreachable(MacID)
        case captureInterrupted
    }

    private struct State {
        var switchboard: Switchboard
        var senders: [MacID: @Sendable (Message) -> Void] = [:]
    }

    private let state: Locked<State>
    private let pointer: any PointerHolder
    private let onNotice: @Sendable (Notice) -> Void

    /// `onNotice` runs on the input thread and must not block.
    public init(main: MacID, pointer: any PointerHolder, onNotice: @escaping @Sendable (Notice) -> Void) {
        state = Locked(State(switchboard: Switchboard(main: main)))
        self.pointer = pointer
        self.onNotice = onNotice
    }

    public var active: MacID { state.withLock { $0.switchboard.active } }

    /// Changes settings such as the arrangement or shortcuts.
    public func configure(_ change: (inout Switchboard) -> Void) {
        state.withLock { change(&$0.switchboard) }
    }

    /// Connects a receiver's outgoing messages, or disconnects it with nil.
    public func setSender(_ sender: (@Sendable (Message) -> Void)?, for mac: MacID) {
        perform { $0.setReachable(mac, sender != nil) } before: { $0.senders[mac] = sender ?? $0.senders[mac] }
        if sender == nil { state.withLock { $0.senders[mac] = nil } }
    }

    public func jump(to mac: MacID) {
        let location = CGEvent(source: nil)?.location ?? .zero
        perform { $0.jump(to: mac, mainLocation: location) }
    }

    public func setPointerLocked(_ locked: Bool) {
        perform { $0.setPointerLocked(locked) }
    }

    /// Returns to the main Mac, forgetting held keys and buttons.
    public func reset() {
        perform { $0.reset() }
    }

    public func captureInterrupted() {
        reset()
        onNotice(.captureInterrupted)
    }

    /// Returns true if the main Mac should not see the event.
    public func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        guard event.getIntegerValueField(.eventSourceUserData) != EventFactory.marker else { return false }
        let flags = event.flags.rawValue
        let location = event.location
        switch type {
        case .keyDown, .keyUp, .flagsChanged:
            let key = EventReader.key(from: event, type: type)
            return decide { $0.key(key, mainLocation: location) }
        case .scrollWheel:
            let scroll = EventReader.scroll(from: event)
            return decide { $0.scroll(scroll) }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp:
            let isDown = [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(type)
            let button = event.getIntegerValueField(.mouseEventButtonNumber)
            let time = ProcessInfo.processInfo.systemUptime
            return decide { $0.button(isDown ? .down : .up, button: button, flags: flags, time: time) }
        case EventReader.systemDefined:
            guard let media = EventReader.media(from: event) else { return false }
            return decide { $0.media(media) }
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            let delta = EventReader.delta(of: event)
            return decide(movingFrom: location) { $0.move(at: location, delta: delta, flags: flags) }
        default:
            return false
        }
    }

    private func decide(movingFrom location: CGPoint? = nil,
                        _ body: (inout Switchboard) -> Switchboard.Decision) -> Bool {
        state.withLock { state in
            let wasControlling = state.switchboard.isControlling
            let decision = body(&state.switchboard)
            if wasControlling, state.switchboard.isControlling, let location { pointer.hold(against: location) }
            carryOut(decision.effects, state)
            return decision.swallow
        }
    }

    private func perform(_ body: (inout Switchboard) -> [Switchboard.Effect], before: (inout State) -> Void = { _ in }) {
        state.withLock { state in
            before(&state)
            carryOut(body(&state.switchboard), state)
        }
    }

    private func carryOut(_ effects: [Switchboard.Effect], _ state: State) {
        for effect in effects {
            switch effect {
            case .send(let message, let mac): state.senders[mac]?(message)
            case .park(let point): pointer.park(at: point)
            case .unpark(let point): pointer.release(at: point)
            case .activeChanged(let from, let to): onNotice(.activeChanged(from: from, to: to))
            case .pointerLockChanged(let locked): onNotice(.pointerLockChanged(locked))
            case .unreachable(let mac): onNotice(.unreachable(mac))
            }
        }
    }
}
