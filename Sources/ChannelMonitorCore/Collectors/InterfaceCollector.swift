import Darwin
import Foundation

// 实施规格书 §2.2：网络接口采集。
// getifaddrs 获取接口/地址/flags，ioctl 获取 MTU，scutil --nc list 辅助识别 VPN 服务。
// 不采集 MAC 地址（最小采集原则）。接口风险判断一律基于与基线的差集（§2.2 关键事实），
// 本采集器不产生任何风险结论。

public struct IPv4AddressInfo: Codable, Hashable, Sendable {
    public let address: String
    public let netmask: String?
    public let peer: String?   // 点对点接口的对端地址

    public init(address: String, netmask: String? = nil, peer: String? = nil) {
        self.address = address
        self.netmask = netmask
        self.peer = peer
    }
}

public struct NetworkInterface: Codable, Hashable, Sendable {
    public let name: String
    public let kind: InterfaceKind
    public let isUp: Bool
    public let isRunning: Bool
    public let isPointToPoint: Bool
    public let ipv4: [IPv4AddressInfo]
    public let ipv6: [String]
    public let mtu: Int?
    public let vpnServiceName: String?   // scutil --nc 无法可靠映射到接口，P0 恒为 nil，见 §2.2

    public init(
        name: String,
        kind: InterfaceKind,
        isUp: Bool,
        isRunning: Bool,
        isPointToPoint: Bool = false,
        ipv4: [IPv4AddressInfo] = [],
        ipv6: [String] = [],
        mtu: Int? = nil,
        vpnServiceName: String? = nil
    ) {
        self.name = name
        self.kind = kind
        self.isUp = isUp
        self.isRunning = isRunning
        self.isPointToPoint = isPointToPoint
        self.ipv4 = ipv4
        self.ipv6 = ipv6
        self.mtu = mtu
        self.vpnServiceName = vpnServiceName
    }

    public var isVirtual: Bool { kind.isVirtual }
}

/// 来自 `scutil --nc list` 的已配置 VPN 连接服务。
public struct VPNService: Codable, Hashable, Sendable {
    public let enabled: Bool
    public let status: String      // Connected / Disconnected / ...
    public let kind: String        // IPSec / PPP / ...
    public let name: String
    public let serviceID: String
}

public struct InterfaceSnapshot: Codable, Sendable {
    public let interfaces: [NetworkInterface]
    public let vpnServices: [VPNService]

    public init(interfaces: [NetworkInterface], vpnServices: [VPNService]) {
        self.interfaces = interfaces
        self.vpnServices = vpnServices
    }
}

public final class InterfaceCollector: Collector {
    public let source: CollectorSource = .interfaces

    public init() {}

    public func collect() -> CollectorResult {
        let capturedAt = Date()

        guard let interfaces = Self.readInterfaces() else {
            return CollectorResult(
                source: .interfaces, capturedAt: capturedAt,
                value: .interfaces(InterfaceSnapshot(interfaces: [], vpnServices: [])),
                errors: [.unavailable(reason: "getifaddrs 失败，无法读取网络接口")]
            )
        }

        var vpnServices: [VPNService] = []
        if let output = Shell.run("/usr/sbin/scutil", ["--nc", "list"]) {
            let (services, _) = NCListParser.parse(output.stdout)
            vpnServices = services
        }
        // scutil 不存在（MDM 环境）按 ADR 只降级 vpnServices，不记核心错误。

        return CollectorResult(
            source: .interfaces, capturedAt: capturedAt,
            value: .interfaces(InterfaceSnapshot(interfaces: interfaces, vpnServices: vpnServices)),
            errors: []
        )
    }

    private struct Builder {
        var isUp = false
        var isRunning = false
        var isPointToPoint = false
        var ipv4: [IPv4AddressInfo] = []
        var ipv6: [String] = []
    }

    private static func readInterfaces() -> [NetworkInterface]? {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0 else { return nil }
        defer { freeifaddrs(ifaddrPointer) }

        var builders: [String: Builder] = [:]
        var cursor = ifaddrPointer
        while let ifa = cursor?.pointee {
            defer { cursor = ifa.ifa_next }

            guard let nameCString = ifa.ifa_name else { continue }
            let name = String(cString: nameCString)
            let flags = Int32(ifa.ifa_flags)

            var builder = builders[name] ?? Builder()
            if flags & IFF_UP != 0 { builder.isUp = true }
            if flags & IFF_RUNNING != 0 { builder.isRunning = true }
            if flags & IFF_POINTOPOINT != 0 { builder.isPointToPoint = true }

            if let addr = ifa.ifa_addr {
                switch addr.pointee.sa_family {
                case sa_family_t(AF_INET):
                    addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sa in
                        let address = Self.ntop(sa.pointee.sin_addr)
                        let netmask = ifa.ifa_netmask.map {
                            $0.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { Self.ntop($0.pointee.sin_addr) }
                        }
                        if let dst = ifa.ifa_dstaddr {
                            let peer = dst.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { rebound in
                                let peerAddress = Self.ntop(rebound.pointee.sin_addr)
                                return peerAddress != address ? peerAddress : nil
                            }
                            builder.ipv4.append(IPv4AddressInfo(address: address, netmask: netmask, peer: peer))
                        } else {
                            builder.ipv4.append(IPv4AddressInfo(address: address, netmask: netmask, peer: nil))
                        }
                    }
                case sa_family_t(AF_INET6):
                    addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { sa6 in
                        builder.ipv6.append(Self.ntop6(sa6.pointee.sin6_addr))
                    }
                default:
                    break
                }
            }
            builders[name] = builder
        }

        let socketFD = socket(AF_INET, SOCK_DGRAM, 0)
        defer {
            if socketFD >= 0 { close(socketFD) }
        }

        return builders.map { name, builder in
            NetworkInterface(
                name: name,
                kind: InterfaceClassifier.classify(name: name),
                isUp: builder.isUp,
                isRunning: builder.isRunning,
                isPointToPoint: builder.isPointToPoint,
                ipv4: builder.ipv4,
                ipv6: builder.ipv6,
                mtu: socketFD >= 0 ? Self.mtu(name: name, socketFD: socketFD) : nil,
                vpnServiceName: nil
            )
        }
        .sorted { $0.name < $1.name }
    }

    // MARK: - 工具函数

    private static func ntop(_ addr: in_addr) -> String {
        var copy = addr
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &copy, &buf, socklen_t(buf.count))
        return String(cString: buf)
    }

    private static func ntop6(_ addr: in6_addr) -> String {
        var copy = addr
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        inet_ntop(AF_INET6, &copy, &buf, socklen_t(buf.count))
        return String(cString: buf)
    }

    /// SIOCGIFMTU 的 C 宏未导入 Swift（ifreq 结构不支持），按同一宏手工计算。
    /// _IOWR('i', 51, struct ifreq) = IOC_IN|IOC_OUT | ('i'<<8) | 51 | (sizeof(ifreq)<<16)
    private static let siocgifmtu: UInt = (0x8000_0000 | 0x4000_0000) as UInt
        | (UInt(Character("i").asciiValue!) << 8)
        | 51
        | (32 << 16 /* sizeof(struct ifreq) = 32 */)

    /// ioctl(SIOCGIFMTU)。用与内核同名布局的结构体读取 16 字节 ifr_name 之后的 mtu 字段。
    private static func mtu(name: String, socketFD: Int32) -> Int? {
        var raw = [UInt8](repeating: 0, count: 32)
        let nameBytes = Array(name.utf8.prefix(15))
        raw.replaceSubrange(0..<nameBytes.count, with: nameBytes)

        var success = false
        raw.withUnsafeMutableBytes { pointer in
            guard let base = pointer.baseAddress else { return }
            success = ioctl(socketFD, siocgifmtu, base) == 0
        }
        guard success else { return nil }
        return raw.withUnsafeBytes { buffer -> Int? in
            guard buffer.count >= 18 else { return nil }
            return Int(buffer.loadUnaligned(fromByteOffset: 16, as: Int16.self))
        }
    }
}