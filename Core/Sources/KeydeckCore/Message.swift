import CoreGraphics
import Foundation

public enum Message: Codable, Equatable, Sendable {
    // Receiver to main
    case hello(Hello)
    case status(ReceiverStatus)
    case pong

    // Main to receiver
    case ping
    case enter(EnterEvent)
    case leave
    case pointer(PointerEvent)
    case scroll(ScrollEvent)
    case key(KeyEvent)
    case media(MediaKeyEvent)
    case pointerLock(Bool)
    /// A password field on the main Mac keeps the keyboard to itself.
    case typingBlocked
    case lockScreen
    case wakeScreen

    // Either way
    case clipboardStart(ClipboardTransfer)
    case clipboardChunk(Data)
    case unpaired
}

/// Sent by the receiver when the connection opens and whenever its displays change.
public struct Hello: Codable, Equatable, Sendable {
    public static let currentVersion = 2
    public var version = Hello.currentVersion
    public var name: String
    public var desktop: Desktop
    /// Used to wake this Mac over the network later.
    public var hardwareAddresses: [String]

    public init(name: String, desktop: Desktop, hardwareAddresses: [String] = []) {
        self.name = name
        self.desktop = desktop
        self.hardwareAddresses = hardwareAddresses
    }
}

public struct ReceiverStatus: Codable, Equatable, Sendable {
    public var canInject: Bool
    public var screenLocked: Bool

    public init(canInject: Bool, screenLocked: Bool) {
        self.canInject = canInject
        self.screenLocked = screenLocked
    }
}

public struct EnterEvent: Codable, Equatable, Sendable {
    public var location: CGPoint
    /// Show which Mac took over, because the pointer jumped instead of crossing an edge.
    public var announce: Bool

    public init(location: CGPoint, announce: Bool = false) {
        self.location = location
        self.announce = announce
    }
}

public struct ClipboardTransfer: Codable, Equatable, Sendable {
    public var id: UInt32
    public var size: Int

    public init(id: UInt32, size: Int) {
        self.id = id
        self.size = size
    }
}

/// Volume, brightness and playback keys, in the packed form the system uses.
public struct MediaKeyEvent: Codable, Equatable, Sendable {
    public var data: Int
    public var flags: UInt64

    public init(data: Int, flags: UInt64) {
        self.data = data
        self.flags = flags
    }
}

public struct PointerEvent: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable { case move, down, up }
    public var action: Action
    public var location: CGPoint
    public var delta: CGVector
    /// The pressed, released or dragging button. Nil for a plain move.
    public var button: Int64?
    public var clickCount: Int64
    public var flags: UInt64

    public init(action: Action, location: CGPoint, delta: CGVector = .zero,
                button: Int64? = nil, clickCount: Int64 = 0, flags: UInt64 = 0) {
        self.action = action
        self.location = location
        self.delta = delta
        self.button = button
        self.clickCount = clickCount
        self.flags = flags
    }
}

public struct ScrollEvent: Codable, Equatable, Sendable {
    public var lines: CGVector
    public var points: CGVector
    public var fixed: CGVector
    public var continuous: Bool
    public var phase: Int64
    public var momentumPhase: Int64
    public var flags: UInt64

    public init(lines: CGVector, points: CGVector, fixed: CGVector, continuous: Bool,
                phase: Int64, momentumPhase: Int64, flags: UInt64) {
        self.lines = lines
        self.points = points
        self.fixed = fixed
        self.continuous = continuous
        self.phase = phase
        self.momentumPhase = momentumPhase
        self.flags = flags
    }
}

public struct KeyEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case down, up, modifiers }
    public var kind: Kind
    public var keyCode: UInt16
    public var flags: UInt64
    public var isRepeat: Bool
    /// Lets the receiver treat ISO, ANSI and JIS keyboards correctly.
    public var keyboardType: Int64

    public init(kind: Kind, keyCode: UInt16, flags: UInt64, isRepeat: Bool = false, keyboardType: Int64 = 0) {
        self.kind = kind
        self.keyCode = keyCode
        self.flags = flags
        self.isRepeat = isRepeat
        self.keyboardType = keyboardType
    }
}

/// How messages are laid out on the wire: a 4-byte length, a kind byte, then JSON or raw clipboard bytes.
enum Frame {
    static let headerLength = 4
    private static let json: UInt8 = 0
    private static let clipboardChunk: UInt8 = 1

    static func wrap(_ body: Data) -> Data {
        withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) } + body
    }

    /// The body length, or nil if the header is malformed or larger than the limit.
    static func bodyLength(header: Data, limit: Int) -> Int? {
        guard header.count == headerLength else { return nil }
        let length = header.reduce(0) { $0 << 8 | Int($1) }
        return (1...limit).contains(length) ? length : nil
    }

    static func encode(_ message: Message) throws -> Data {
        if case .clipboardChunk(let data) = message { return Data([clipboardChunk]) + data }
        return try Data([json]) + JSONEncoder().encode(message)
    }

    static func decode(_ body: Data) throws -> Message {
        switch body.first {
        case json: return try JSONDecoder().decode(Message.self, from: body.dropFirst())
        case clipboardChunk: return .clipboardChunk(Data(body.dropFirst()))
        default: throw CocoaError(.coderInvalidValue)
        }
    }
}
