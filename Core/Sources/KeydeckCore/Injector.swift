import CoreGraphics
import Foundation

/// Replays the main Mac's input on a receiver, and makes sure nothing stays pressed afterwards.
public final class Injector: Sendable {
    private struct State {
        var heldKeys: Set<UInt16> = []
        var heldButtons: Set<Int64> = []
        var position = CGPoint.zero
        var lastActivity = Date.distantPast
        var keyPresses = 0
    }

    private let state = Locked(State())
    private let source = Locked(CGEventSource(stateID: .hidSystemState))
    private let post: @Sendable (CGEvent) -> Void
    private let onActivity: @Sendable () -> Void

    /// `onActivity` is called at most every few seconds while input arrives, to keep the screen awake.
    public init(post: @escaping @Sendable (CGEvent) -> Void, onActivity: @escaping @Sendable () -> Void) {
        self.post = post
        self.onActivity = onActivity
    }

    /// How many keys were pressed so far. Only the count is kept, never which keys.
    public var keyPresses: Int { state.withLock { $0.keyPresses } }

    /// Returns false if the message is not about input.
    @discardableResult
    public func handle(_ message: Message) -> Bool {
        state.withLock { state in
            switch message {
            case .enter(let event):
                state.lastActivity = .distantPast
                inject(PointerEvent(action: .move, location: event.location), &state)
            case .leave: releaseEverything(&state)
            case .pointer(let event): inject(event, &state)
            case .scroll(let event): emit(&state) { EventFactory.event(for: event, source: $0) }
            case .key(let event): inject(event, &state)
            case .media(let event): emit(&state) { _ in EventFactory.event(for: event) }
            default: return false
            }
            return true
        }
    }

    public func releaseEverything() {
        state.withLock { releaseEverything(&$0) }
    }

    private func inject(_ event: PointerEvent, _ state: inout State) {
        state.position = event.location
        if let button = event.button {
            if event.action == .down { state.heldButtons.insert(button) }
            if event.action == .up { state.heldButtons.remove(button) }
        }
        emit(&state) { EventFactory.event(for: event, source: $0) }
    }

    private func inject(_ event: KeyEvent, _ state: inout State) {
        let isDown = event.kind == .modifiers
            ? ModifierKey.isDown(keyCode: event.keyCode, flags: event.flags) ?? false
            : event.kind == .down
        if isDown { state.heldKeys.insert(event.keyCode) } else { state.heldKeys.remove(event.keyCode) }
        if event.kind == .down, !event.isRepeat { state.keyPresses += 1 }
        emit(&state) { EventFactory.event(for: event, source: $0) }
    }

    private func releaseEverything(_ state: inout State) {
        for keyCode in state.heldKeys.sorted() {
            let isModifier = ModifierKey.isDown(keyCode: keyCode, flags: 0) != nil
            inject(KeyEvent(kind: isModifier ? .modifiers : .up, keyCode: keyCode, flags: 0), &state)
        }
        for button in state.heldButtons.sorted() {
            inject(PointerEvent(action: .up, location: state.position, button: button, clickCount: 1), &state)
        }
    }

    private func emit(_ state: inout State, _ make: (CGEventSource?) -> CGEvent?) {
        if Date().timeIntervalSince(state.lastActivity) > 5 {
            state.lastActivity = Date()
            onActivity()
        }
        if let event = source.withLock({ make($0) }) { post(event) }
    }
}
