import Darwin
import Foundation

/// Wakes a sleeping Mac by broadcasting its hardware address on the local network.
public enum WakeOnLAN {
    /// Six bytes of 0xFF followed by the address sixteen times.
    static func packet(for address: String) -> Data? {
        let parts = address.split(separator: ":")
        let bytes = parts.compactMap { UInt8($0, radix: 16) }
        guard parts.count == 6, bytes.count == 6 else { return nil }
        return Data(repeating: 0xFF, count: 6) + Data(repeatElement(bytes, count: 16).joined())
    }

    public static func wake(_ addresses: [String]) {
        let packets = addresses.compactMap(packet)
        guard !packets.isEmpty else { return }
        let descriptor = socket(AF_INET, SOCK_DGRAM, 0)
        guard descriptor >= 0 else { return }
        defer { Darwin.close(descriptor) }
        var enabled: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_BROADCAST, &enabled, socklen_t(MemoryLayout<Int32>.size))
        for var target in broadcastAddresses() {
            target.sin_port = UInt16(9).bigEndian
            for packet in packets {
                _ = packet.withUnsafeBytes { bytes in
                    withUnsafePointer(to: &target) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            sendto(descriptor, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
            }
        }
    }

    /// Hardware addresses of this Mac's Ethernet and Wi-Fi interfaces that are connected.
    public static func ownAddresses() -> [String] {
        var active: Set<String> = []
        var addresses: [String: String] = [:]
        forEachInterface { name, flags, address, _ in
            guard name.hasPrefix("en"), flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING) else { return }
            if address.pointee.sa_family == UInt8(AF_INET) { active.insert(name) }
            if address.pointee.sa_family == UInt8(AF_LINK) {
                address.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { link in
                    guard link.pointee.sdl_alen == 6 else { return }
                    let offset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)! + Int(link.pointee.sdl_nlen)
                    let bytes = UnsafeRawPointer(link).advanced(by: offset).assumingMemoryBound(to: UInt8.self)
                    addresses[name] = (0..<6).map { String(format: "%02x", bytes[$0]) }.joined(separator: ":")
                }
            }
        }
        return addresses.filter { active.contains($0.key) }.sorted { $0.key < $1.key }.map(\.value)
    }

    private static func broadcastAddresses() -> [sockaddr_in] {
        var result: [sockaddr_in] = []
        forEachInterface { name, flags, address, broadcast in
            guard name.hasPrefix("en"), flags & UInt32(IFF_BROADCAST) != 0,
                  address.pointee.sa_family == UInt8(AF_INET), let broadcast else { return }
            broadcast.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { result.append($0.pointee) }
        }
        return result
    }

    private static func forEachInterface(
        _ body: (String, UInt32, UnsafeMutablePointer<sockaddr>, UnsafeMutablePointer<sockaddr>?) -> Void) {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return }
        defer { freeifaddrs(first) }
        var next = first
        while let interface = next?.pointee {
            next = interface.ifa_next
            guard let address = interface.ifa_addr else { continue }
            body(String(cString: interface.ifa_name), interface.ifa_flags, address, interface.ifa_dstaddr)
        }
    }
}
