import Foundation

/// Remembers which Mac saw each key go down, so its release goes to the same place
/// and no key stays stuck when the pointer crosses while keys are held.
public struct KeyRouter: Sendable {
    public enum Owner: Equatable, Sendable {
        case mac(MacID)
        case nobody
    }

    private var held: [UInt16: Owner] = [:]

    public init() {}

    /// Who should get this key event. A repeat belongs to whoever got the first press.
    public mutating func route(keyCode: UInt16, isDown: Bool, active: MacID) -> Owner {
        if isDown {
            let owner = held[keyCode] ?? .mac(active)
            held[keyCode] = owner
            return owner
        }
        return held.removeValue(forKey: keyCode) ?? .mac(active)
    }

    /// Hides a press and its release from every Mac.
    public mutating func discard(keyCode: UInt16) {
        held[keyCode] = .nobody
    }
}

/// Modifier keys report changes instead of presses. The device bits say which physical key is down.
public enum ModifierKey {
    public static let capsLock: UInt16 = 57

    private static let deviceMask: [UInt16: UInt64] = [
        55: 0x08, 54: 0x10,       // command left, right
        56: 0x02, 60: 0x04,       // shift
        58: 0x20, 61: 0x40,       // option
        59: 0x01, 62: 0x2000,     // control
        63: 0x800000,             // fn
    ]

    public static func isDown(keyCode: UInt16, flags: UInt64) -> Bool? {
        deviceMask[keyCode].map { flags & $0 != 0 }
    }
}

/// Counts double and triple clicks from the pointer position on the receiver. The main Mac's
/// own count is wrong there, because its pointer is parked and never appears to move.
public struct ClickCounter: Sendable {
    private var last: (button: Int64, point: CGPoint, time: TimeInterval, count: Int64)?

    public init() {}

    public mutating func press(button: Int64, at point: CGPoint, time: TimeInterval,
                               interval: TimeInterval) -> Int64 {
        var count: Int64 = 1
        if let last, last.button == button, time - last.time <= interval,
           hypot(point.x - last.point.x, point.y - last.point.y) <= 5 {
            count = last.count + 1
        }
        last = (button, point, time, count)
        return count
    }

    public var current: Int64 { last?.count ?? 1 }
}
