import AppKit

/// Turns received messages into system events. Creating them needs no permission; posting does.
public enum EventFactory {
    /// Marks events created by Keydeck, so a main Mac never captures injected input.
    public static let marker: Int64 = 0x4B44_434B

    public static func event(for pointer: PointerEvent, source: CGEventSource?) -> CGEvent? {
        let button = pointer.button ?? 0
        let type: CGEventType = switch (pointer.action, pointer.button) {
        case (.move, nil): .mouseMoved
        case (.move, 0): .leftMouseDragged
        case (.move, 1): .rightMouseDragged
        case (.move, _): .otherMouseDragged
        case (.down, 1): .rightMouseDown
        case (.down, nil), (.down, 0): .leftMouseDown
        case (.down, _): .otherMouseDown
        case (.up, 1): .rightMouseUp
        case (.up, nil), (.up, 0): .leftMouseUp
        case (.up, _): .otherMouseUp
        }
        let event = CGEvent(mouseEventSource: source, mouseType: type,
                            mouseCursorPosition: pointer.location,
                            mouseButton: CGMouseButton(rawValue: UInt32(clamping: button)) ?? .center)
        event?.setIntegerValueField(.mouseEventButtonNumber, value: button)
        event?.setIntegerValueField(.mouseEventClickState, value: pointer.clickCount)
        event?.setDoubleValueField(.mouseEventDeltaX, value: pointer.delta.dx)
        event?.setDoubleValueField(.mouseEventDeltaY, value: pointer.delta.dy)
        return finish(event, flags: pointer.flags)
    }

    public static func event(for scroll: ScrollEvent, source: CGEventSource?) -> CGEvent? {
        let event = CGEvent(scrollWheelEvent2Source: source, units: scroll.continuous ? .pixel : .line,
                            wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0)
        event?.setIntegerValueField(.scrollWheelEventIsContinuous, value: scroll.continuous ? 1 : 0)
        // Line deltas come first: setting them makes the system recompute the other two.
        event?.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(scroll.lines.dy))
        event?.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64(scroll.lines.dx))
        event?.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: scroll.fixed.dy)
        event?.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: scroll.fixed.dx)
        event?.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(scroll.points.dy))
        event?.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(scroll.points.dx))
        event?.setIntegerValueField(.scrollWheelEventScrollPhase, value: scroll.phase)
        event?.setIntegerValueField(.scrollWheelEventMomentumPhase, value: scroll.momentumPhase)
        return finish(event, flags: scroll.flags)
    }

    public static func event(for key: KeyEvent, source: CGEventSource?) -> CGEvent? {
        let event = CGEvent(keyboardEventSource: source, virtualKey: key.keyCode, keyDown: key.kind != .up)
        if key.kind == .modifiers { event?.type = .flagsChanged }
        event?.setIntegerValueField(.keyboardEventAutorepeat, value: key.isRepeat ? 1 : 0)
        if key.keyboardType != 0 {
            event?.setIntegerValueField(.keyboardEventKeyboardType, value: key.keyboardType)
        }
        return finish(event, flags: key.flags)
    }

    public static func event(for media: MediaKeyEvent) -> CGEvent? {
        let event = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                       modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(media.flags)),
                                       timestamp: 0, windowNumber: 0, context: nil,
                                       subtype: EventReader.mediaKeySubtype, data1: media.data, data2: -1)?.cgEvent
        event?.setIntegerValueField(.eventSourceUserData, value: marker)
        return event
    }

    private static func finish(_ event: CGEvent?, flags: UInt64) -> CGEvent? {
        event?.flags = CGEventFlags(rawValue: flags)
        event?.setIntegerValueField(.eventSourceUserData, value: marker)
        return event
    }
}

/// Reads captured events into messages.
public enum EventReader {
    static let mediaKeySubtype: Int16 = 8
    public static let systemDefined = CGEventType(rawValue: UInt32(NSEvent.EventType.systemDefined.rawValue))!

    /// Nil for the other system events that share this type.
    public static func media(from event: CGEvent) -> MediaKeyEvent? {
        guard let event = NSEvent(cgEvent: event), event.type == .systemDefined,
              event.subtype.rawValue == mediaKeySubtype else { return nil }
        return MediaKeyEvent(data: event.data1, flags: UInt64(event.modifierFlags.rawValue))
    }

    public static func delta(of event: CGEvent) -> CGVector {
        CGVector(dx: event.getDoubleValueField(.mouseEventDeltaX), dy: event.getDoubleValueField(.mouseEventDeltaY))
    }

    public static func scroll(from event: CGEvent) -> ScrollEvent {
        func vector(_ axis1: CGEventField, _ axis2: CGEventField) -> CGVector {
            CGVector(dx: event.getDoubleValueField(axis2), dy: event.getDoubleValueField(axis1))
        }
        return ScrollEvent(
            lines: vector(.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2),
            points: vector(.scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2),
            fixed: vector(.scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2),
            continuous: event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0,
            phase: event.getIntegerValueField(.scrollWheelEventScrollPhase),
            momentumPhase: event.getIntegerValueField(.scrollWheelEventMomentumPhase),
            flags: event.flags.rawValue)
    }

    public static func key(from event: CGEvent, type: CGEventType) -> KeyEvent {
        KeyEvent(kind: type == .flagsChanged ? .modifiers : type == .keyDown ? .down : .up,
                 keyCode: UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)),
                 flags: event.flags.rawValue,
                 isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                 keyboardType: event.getIntegerValueField(.keyboardEventKeyboardType))
    }
}
