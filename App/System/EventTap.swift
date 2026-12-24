import CoreGraphics
import Foundation
import KeydeckCore

/// Sees every mouse and keyboard event before other apps do, and hides the ones that belong to
/// another Mac. Runs on its own thread, so a busy window never delays this Mac's own input.
final class EventTap: @unchecked Sendable {
    /// Shared with the C callback, which only gets a raw pointer.
    private final class Context {
        let engine: InputEngine
        var port: CFMachPort?
        init(engine: InputEngine) { self.engine = engine }
    }

    private let port: CFMachPort
    private let context: Unmanaged<Context>

    /// Fails without the Accessibility permission.
    init?(engine: InputEngine) {
        #if DEBUG
        // Not left to the missing permission: copies started from a terminal inherit the terminal's.
        if Rehearsal.isActive { return nil }
        #endif
        let types: [CGEventType] = [
            .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged,
            .scrollWheel, .keyDown, .keyUp, .flagsChanged, EventReader.systemDefined,
        ]
        let mask = types.reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
        let context = Unmanaged.passRetained(Context(engine: engine))
        let callback: CGEventTapCallBack = { _, type, event, pointer in
            guard let pointer else { return Unmanaged.passUnretained(event) }
            let context = Unmanaged<Context>.fromOpaque(pointer).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                context.engine.captureInterrupted()
                if let port = context.port { CGEvent.tapEnable(tap: port, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            return context.engine.handle(type, event) ? nil : Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: context.toOpaque()) else {
            context.release()
            return nil
        }
        context.takeUnretainedValue().port = port
        self.port = port
        self.context = context

        let thread = Thread { [self] in
            let source = CFMachPortCreateRunLoopSource(nil, self.port, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            // Wakes up once a second to notice that the tap was invalidated.
            while CFMachPortIsValid(self.port) { CFRunLoopRunInMode(.defaultMode, 1, false) }
            self.context.release()
        }
        thread.name = "Keydeck input"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func invalidate() {
        CGEvent.tapEnable(tap: port, enable: false)
        CFMachPortInvalidate(port)
    }
}
