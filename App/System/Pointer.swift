import CoreGraphics
import Foundation
import KeydeckCore

/// Holds this Mac's own pointer still and hidden while another Mac is being controlled.
/// Only called by `InputEngine`, which never calls it from two threads at once.
final class ParkedPointer: PointerHolder, @unchecked Sendable {
    private var parkedAt: CGPoint?

    init() {
        // By default the system ignores the mouse for 0.25 s after the pointer is moved by code.
        CGEventSource(stateID: .combinedSessionState)?.localEventsSuppressionInterval = 0
        Self.allowHidingInBackground()
    }

    func park(at point: CGPoint) {
        guard parkedAt == nil else { return }
        parkedAt = point
        CGAssociateMouseAndMouseCursorPosition(0)
        CGDisplayHideCursor(CGMainDisplayID())
    }

    /// Detaching the pointer is only documented for the frontmost app, so put it back if it drifts.
    func hold(against location: CGPoint) {
        guard let parkedAt, hypot(location.x - parkedAt.x, location.y - parkedAt.y) > 1 else { return }
        CGWarpMouseCursorPosition(parkedAt)
    }

    func release(at point: CGPoint?) {
        guard let parkedAt else { return }
        self.parkedAt = nil
        CGWarpMouseCursorPosition(point ?? parkedAt)
        CGAssociateMouseAndMouseCursorPosition(1)
        CGDisplayShowCursor(CGMainDisplayID())
    }

    /// Hiding the pointer normally works only for the frontmost app. This private setting lifts that.
    /// If a macOS update removes it, the pointer just stays visible where it was parked.
    private static func allowHidingInBackground() {
        typealias MainConnection = @convention(c) () -> Int32
        typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        let everywhere = UnsafeMutableRawPointer(bitPattern: -2)
        guard let connectionSymbol = dlsym(everywhere, "CGSMainConnectionID"),
              let propertySymbol = dlsym(everywhere, "CGSSetConnectionProperty") else { return }
        let connection = unsafeBitCast(connectionSymbol, to: MainConnection.self)()
        _ = unsafeBitCast(propertySymbol, to: SetProperty.self)(
            connection, connection, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }
}
