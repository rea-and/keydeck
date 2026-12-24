import CoreGraphics

public struct Shortcut: Codable, Hashable, Sendable {
    public static let control: UInt64 = CGEventFlags.maskControl.rawValue
    public static let option: UInt64 = CGEventFlags.maskAlternate.rawValue
    public static let shift: UInt64 = CGEventFlags.maskShift.rawValue
    public static let command: UInt64 = CGEventFlags.maskCommand.rawValue
    private static let allModifiers = control | option | shift | command

    public var keyCode: UInt16
    public var modifiers: UInt64

    public init(keyCode: UInt16, modifiers: UInt64) {
        self.keyCode = keyCode
        self.modifiers = modifiers & Self.allModifiers
    }

    /// Needs Control, Option or Command, so that a shortcut can never take over plain typing.
    public var isUsable: Bool { modifiers & (Self.control | Self.option | Self.command) != 0 }

    public func matches(_ key: KeyEvent) -> Bool {
        key.kind == .down && key.keyCode == keyCode && key.flags & Self.allModifiers == modifiers
    }
}

public struct Shortcuts: Codable, Equatable, Sendable {
    private static let numberKeys: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
    private static let defaultModifiers = Shortcut.control | Shortcut.option | Shortcut.command

    /// Always set: this is the way back if anything goes wrong.
    public var returnHome = Shortcut(keyCode: 53, modifiers: defaultModifiers)
    public var togglePointerLock: Shortcut? = Shortcut(keyCode: 37, modifiers: defaultModifiers)
    public var macs: [MacID: Shortcut] = [:]

    public init() {}

    public var all: [Shortcut] { [returnHome] + [togglePointerLock].compactMap { $0 } + macs.values }

    /// Gives a newly paired Mac the first free Control-Option-Command-number.
    public mutating func assignDefault(to mac: MacID) {
        guard macs[mac] == nil else { return }
        macs[mac] = Self.numberKeys.map { Shortcut(keyCode: $0, modifiers: Self.defaultModifiers) }
            .first { !all.contains($0) }
    }
}
