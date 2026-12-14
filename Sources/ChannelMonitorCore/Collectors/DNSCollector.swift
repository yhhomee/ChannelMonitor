import Foundation
import SystemConfiguration

// 实施规格书 §2.4：DNS 配置（仅辅助证据）。
// 与代理同源，读取 State:/Network/Global/DNS 与逐服务 State:/Network/Service/<id>/DNS。

public struct DNSSnapshot: Codable, Sendable {
    public let globalServers: [String]
    /// serviceName -> servers
    public let perServiceServers: [String: [String]]

    public init(globalServers: [String], perServiceServers: [String: [String]] = [:]) {
        self.globalServers = globalServers
        self.perServiceServers = perServiceServers
    }

    public static let none = DNSSnapshot(globalServers: [], perServiceServers: [:])
}

public final class DNSCollector: Collector {
    public let source: CollectorSource = .dns

    public init() {}

    public func collect() -> CollectorResult {
        let capturedAt = Date()

        guard let store = SCDynamicStoreCreate(nil, "ChannelMonitor" as CFString, nil, nil) else {
            return CollectorResult(
                source: .dns, capturedAt: capturedAt,
                value: .dns(.none),
                errors: [.unavailable(reason: "SCDynamicStoreCreate 失败")]
            )
        }

        var errors: [CollectionError] = []

        var globalServers: [String] = []
        if let dict = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any] {
            globalServers = dict.stringArrayValue("ServerAddresses") ?? []
        }
        // 无 DNS 配置（如全隧道接管）输出空数组，正常。

        var perServiceServers: [String: [String]] = [:]
        if let prefs = SCPreferencesCreate(nil, "ChannelMonitor" as CFString, nil),
           let all = SCNetworkServiceCopyAll(prefs) as? [SCNetworkService] {
            for service in all {
                guard let serviceID = SCNetworkServiceGetServiceID(service) as String?,
                      let serviceName = SCNetworkServiceGetName(service) as String?
                else { continue }
                let key = "State:/Network/Service/\(serviceID)/DNS" as CFString
                if let dict = SCDynamicStoreCopyValue(store, key) as? [String: Any],
                   let servers = dict.stringArrayValue("ServerAddresses") {
                    perServiceServers[serviceName] = servers
                }
            }
        } else {
            errors.append(.permissionDenied(reason: "无法枚举网络服务，逐服务 DNS 缺失"))
        }

        return CollectorResult(
            source: .dns, capturedAt: capturedAt,
            value: .dns(DNSSnapshot(globalServers: globalServers, perServiceServers: perServiceServers)),
            errors: errors
        )
    }
}