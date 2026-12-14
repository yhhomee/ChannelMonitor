import Foundation
import SystemConfiguration

// 实施规格书 §2.1：系统代理与 PAC。
// 禁止解析 scutil 文本；直接使用 SCDynamicStore 读取 State:/Network/Global/Proxies
// 与逐服务 Setup:/Network/Service/<id>/Proxies（ADR-2）。

public struct ProxyEndpoint: Codable, Hashable, Sendable {
    public let host: String
    public let port: Int

    public init(host: String, port: Int) {
        self.host = host
        self.port = port
    }
}

public struct ProxySettings: Codable, Hashable, Sendable {
    public var http: ProxyEndpoint?
    public var https: ProxyEndpoint?
    public var socks: ProxyEndpoint?
    public var pacURL: String? {
        didSet { pacURL = pacURL.map(Self.redactPAC) }
    }

    // 在进入快照、事件、告警和 CLI 输出之前处理。旧快照解码也走同一路径。
    private static func redactPAC(_ raw: String) -> String {
        let marker = " [redacted]"
        let marked = raw.hasSuffix(marker)
        let value = marked ? String(raw.dropLast(marker.count)) : raw
        guard var url = URLComponents(string: value),
              let scheme = url.scheme?.lowercased(),
              scheme == "file" || (["http", "https"].contains(scheme) && url.host?.isEmpty == false)
        else { return "[redacted]" }
        let hidden = marked || url.user != nil || url.password != nil || url.query != nil || url.fragment != nil
        url.user = nil
        url.password = nil
        url.query = nil
        url.fragment = nil
        guard let clean = url.string else { return "[redacted]" }
        return hidden ? clean + marker : clean
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            http: try values.decodeIfPresent(ProxyEndpoint.self, forKey: .http),
            https: try values.decodeIfPresent(ProxyEndpoint.self, forKey: .https),
            socks: try values.decodeIfPresent(ProxyEndpoint.self, forKey: .socks),
            pacURL: try values.decodeIfPresent(String.self, forKey: .pacURL),
            autoDiscoveryEnabled: try values.decode(Bool.self, forKey: .autoDiscoveryEnabled),
            exceptions: try values.decode([String].self, forKey: .exceptions)
        )
    }

    public var autoDiscoveryEnabled: Bool
    public var exceptions: [String]

    public init(
        http: ProxyEndpoint?,
        https: ProxyEndpoint?,
        socks: ProxyEndpoint?,
        pacURL: String?,
        autoDiscoveryEnabled: Bool,
        exceptions: [String]
    ) {
        self.http = http
        self.https = https
        self.socks = socks
        self.pacURL = pacURL.map(Self.redactPAC)
        self.autoDiscoveryEnabled = autoDiscoveryEnabled
        self.exceptions = exceptions
    }

    public static let none = ProxySettings(
        http: nil, https: nil, socks: nil,
        pacURL: nil, autoDiscoveryEnabled: false, exceptions: []
    )

    public var isAnyEnabled: Bool {
        http != nil || https != nil || socks != nil
            || pacURL != nil || autoDiscoveryEnabled
    }

    /// 从 SCDynamicStore 的 CFDictionary 桥接字典映射。
    /// 键缺失或类型不符 = 该类型未启用（正常值），不记错误。
    public init(from dict: [String: Any]) {
        func endpoint(enableKey: String, hostKey: String, portKey: String) -> ProxyEndpoint? {
            guard dict.intValue(enableKey) == 1,
                  let host = dict.stringValue(hostKey),
                  let port = dict.intValue(portKey) else { return nil }
            // 防御空地址（State 域偶现空串）
            guard !host.isEmpty, port > 0 else { return nil }
            return ProxyEndpoint(host: host, port: port)
        }

        http = endpoint(enableKey: "HTTPEnable", hostKey: "HTTPProxy", portKey: "HTTPPort")
        https = endpoint(enableKey: "HTTPSEnable", hostKey: "HTTPSProxy", portKey: "HTTPSPort")
        socks = endpoint(enableKey: "SOCKSEnable", hostKey: "SOCKSProxy", portKey: "SOCKSPort")

        if dict.intValue("ProxyAutoConfigEnable") == 1 {
            pacURL = dict.stringValue("ProxyAutoConfigURLString").map(Self.redactPAC)
        } else {
            pacURL = nil
        }
        autoDiscoveryEnabled = dict.intValue("ProxyAutoDiscoveryEnable") == 1
        exceptions = dict.stringArrayValue("ExceptionsList") ?? []
    }
}

/// 逐服务配置。Setup 域无单独配置（nil）表示“继承全局配置”，由 UI 标注，不是错误。
public struct ProxyServiceConfig: Codable, Hashable, Sendable {
    public let serviceID: String
    public let serviceName: String
    public let settings: ProxySettings
    public let inheritsGlobal: Bool

    public init(serviceID: String, serviceName: String, settings: ProxySettings, inheritsGlobal: Bool) {
        self.serviceID = serviceID
        self.serviceName = serviceName
        self.settings = settings
        self.inheritsGlobal = inheritsGlobal
    }
}

public struct ProxySnapshot: Codable, Sendable {
    public let global: ProxySettings
    public let services: [ProxyServiceConfig]

    public init(global: ProxySettings, services: [ProxyServiceConfig]) {
        self.global = global
        self.services = services
    }

    public static let none = ProxySnapshot(global: .none, services: [])
}

public final class ProxyCollector: Collector {
    public let source: CollectorSource = .proxy

    private static let kGlobalProxies = "State:/Network/Global/Proxies"

    public init() {}

    public func collect() -> CollectorResult {
        let capturedAt = Date()

        guard let store = SCDynamicStoreCreate(nil, "ChannelMonitor" as CFString, nil, nil) else {
            return CollectorResult(
                source: .proxy, capturedAt: capturedAt,
                value: .proxy(ProxySnapshot(global: .none, services: [])),
                errors: [.unavailable(reason: "SCDynamicStoreCreate 失败")
            ])
        }

        var errors: [CollectionError] = []

        // Global（合并后生效）
        var global = ProxySettings.none
        if let dict = SCDynamicStoreCopyValue(store, Self.kGlobalProxies as CFString) as? [String: Any] {
            global = ProxySettings(from: dict)
        }
        // State:/Network/Global/Proxies 不存在 = 无代理配置，正常空值，不得当作失败。

        // 逐服务 Setup 配置
        var services: [ProxyServiceConfig] = []
        if let prefs = SCPreferencesCreate(nil, "ChannelMonitor" as CFString, nil) {
            if let all = SCNetworkServiceCopyAll(prefs) as? [SCNetworkService] {
                for service in all {
                    guard let serviceID = SCNetworkServiceGetServiceID(service) as String?,
                          let serviceName = SCNetworkServiceGetName(service) as String?
                    else { continue }

                    let setupKey = "Setup:/Network/Service/\(serviceID)/Proxies" as CFString
                    let inherits = SCDynamicStoreCopyValue(store, setupKey) == nil
                    let settings: ProxySettings
                    if let dict = SCDynamicStoreCopyValue(store, setupKey) as? [String: Any] {
                        settings = ProxySettings(from: dict)
                    } else {
                        settings = .none
                    }
                    services.append(ProxyServiceConfig(
                        serviceID: serviceID,
                        serviceName: serviceName,
                        settings: settings,
                        inheritsGlobal: inherits
                    ))
                }
            } else {
                errors.append(.permissionDenied(reason: "SCNetworkServiceCopyAll 返回空，无法枚举网络服务"))
            }
        } else {
            errors.append(.unavailable(reason: "SCPreferencesCreate 失败，无法读取逐服务代理"))
        }

        return CollectorResult(
            source: .proxy, capturedAt: capturedAt,
            value: .proxy(ProxySnapshot(global: global, services: services)),
            errors: errors
        )
    }
}