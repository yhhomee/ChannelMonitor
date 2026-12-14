import Darwin
import Foundation

// 实施规格书 §2.5：进程与本地监听端口。
// 三级组合：lsof（当前用户进程名）→ netstat -anv（全量 PID）→ proc_pidpath（可执行路径）。
// 归因链只做 P0 唯一允许的“疑似”判断：系统代理配置端口 → 监听表匹配 → 进程/路径/缺失。

public enum AttributionQuality: String, Codable, Sendable {
    case confirmed      // 拿到了进程名或可执行路径
    case partial        // 只有 PID，拿不到名字/路径
    case unavailable    // 无法确认归属
}

public struct ListeningPort: Codable, Hashable, Sendable {
    public let proto: String
    public let address: String          // "127.0.0.1" / "*" / "::1"
    public let port: Int
    public let pid: Int?
    public let processName: String?     // 仅当前用户可读（lsof）
    public let executablePath: String?  // proc_pidpath 成功时
    public let attributionQuality: AttributionQuality

    public init(
        proto: String,
        address: String,
        port: Int,
        pid: Int? = nil,
        processName: String? = nil,
        executablePath: String? = nil,
        attributionQuality: AttributionQuality = .unavailable
    ) {
        self.proto = proto
        self.address = address
        self.port = port
        self.pid = pid
        self.processName = processName
        self.executablePath = executablePath
        self.attributionQuality = attributionQuality
    }
}

public enum ProxyListenerState: String, Codable, Sendable {
    case listening           // 端口有可归因进程
    case partiallyVisible    // 端口在监听但归属无法确认
    case notListening        // 本地端点无监听
    case notLocal            // 无法确认是本机地址
    case unavailable         // 本地端点缺少有效监听采样
    case mixed               // 仅用于多个端点的汇总
}

extension ProxyEndpoint {
    var displayAddress: String {
        let address = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "\(address):\(port)"
    }
}

public struct EndpointObservation: Codable, Sendable, Equatable {
    public let endpoint: ProxyEndpoint
    public let matches: [ListeningPort]
    public let state: ProxyListenerState
}

public struct ProxyAttribution: Codable, Sendable, Equatable {
    public let configuredProxyPorts: [Int]
    public let matches: [ListeningPort]
    public let state: ProxyListenerState

    /// 旧库中的快照只有汇总字段。新采集即使没有代理也保存空数组。
    public let endpoints: [EndpointObservation]?

    public init(configuredProxyPorts: [Int], matches: [ListeningPort], state: ProxyListenerState,
                endpoints: [EndpointObservation]? = nil) {
        self.endpoints = endpoints
        self.configuredProxyPorts = configuredProxyPorts
        self.matches = matches
        self.state = state
    }

    public static let none = ProxyAttribution(configuredProxyPorts: [], matches: [], state: .notListening)

    init(observations: [EndpointObservation], listeners: [ListeningPort]) {
        let hits = Set(observations.flatMap(\.matches))
        let first = observations.first?.state ?? .notListening
        self.init(configuredProxyPorts: Set(observations.map(\.endpoint.port)).sorted(),
                  matches: listeners.filter(hits.contains),
                  state: observations.allSatisfy { $0.state == first } ? first : .mixed,
                  endpoints: observations)
    }
}

public struct ProcessPortSnapshot: Codable, Sendable {
    public let listeners: [ListeningPort]
    public let attribution: ProxyAttribution

    public init(listeners: [ListeningPort], attribution: ProxyAttribution) {
        self.listeners = listeners
        self.attribution = attribution
    }
}

public final class ProcessPortCollector: Collector {
    public let source: CollectorSource = .processes

    public init() {}

    /// 需要代理配置作为归因输入。不带代理输入时 attribution 为空配置端口（spec 链路从 R-P0-101 开始）。
    public func collect(proxy: ProxySnapshot?) -> CollectorResult {
        let capturedAt = Date()
        var errors: [CollectionError] = []

        // 1. lsof：当前用户进程，含名字
        let lsofParsed: [LsofParser.Parsed]
        if let output = Shell.run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN"]) {
            lsofParsed = LsofParser.parse(output.stdout)
        } else {
            errors.append(.unavailable(reason: "lsof 不可用或被替换"))
            lsofParsed = []
        }

        // 2. netstat：全量 PID 兜底
        var netstatParsed: [NetstatParser.Parsed] = []
        if let output = Shell.run("/usr/sbin/netstat", ["-anv", "-p", "tcp"]) {
            netstatParsed = NetstatParser.parse(output.stdout)
        } else {
            errors.append(.permissionDenied(reason: "netstat 不可用，PID 兜底缺失"))
        }

        let listeners = Self.merge(lsof: lsofParsed, netstat: netstatParsed)
        let attribution = Self.computeAttribution(proxy: proxy ?? .none, listeners: listeners)

        return CollectorResult(
            source: .processes, capturedAt: capturedAt,
            value: .processes(ProcessPortSnapshot(listeners: listeners, attribution: attribution)),
            errors: errors
        )
    }

    public func collect() -> CollectorResult {
        collect(proxy: nil)
    }

    // MARK: - 纯函数（可单测）

    struct ListenerKey: Hashable {
        let proto: String
        let address: String
        let port: Int
    }

    private static func validPID(_ value: Int?) -> Int32? {
        guard let value, value > 0 else { return nil }
        return Int32(exactly: value)
    }

    private static func wildcard(_ address: String) -> Bool {
        address == "*" || normalized(address) == "::"
    }

    /// 在原始行上检查两侧唯一性，避免同键覆盖掩盖冲突。tcp6 本身不能证明支持 IPv4。
    private static func dualStackPorts(lsof: [LsofParser.Parsed], netstat: [NetstatParser.Parsed]) -> Set<Int> {
        let v6 = Dictionary(grouping: lsof.filter { $0.proto == "tcp6" && wildcard($0.address) }, by: \.port)
        let candidates = Dictionary(grouping: netstat.filter {
            ($0.proto == "tcp46" || $0.proto == "tcp6") && wildcard($0.address)
        }, by: \.port)
        return Set(v6.compactMap { port, rows -> Int? in
            guard (1...65535).contains(port), rows.count == 1,
                  let pid = validPID(rows[0].pid),
                  let others = candidates[port], others.count == 1,
                  others[0].proto == "tcp46", validPID(others[0].pid) == pid else { return nil }
            return port
        })
    }

    /// 原有精确匹配按协议、地址、端口去重。双栈只合并已核实的那一对通配行。
    public static func merge(lsof: [LsofParser.Parsed], netstat: [NetstatParser.Parsed]) -> [ListeningPort] {
        let dual = dualStackPorts(lsof: lsof, netstat: netstat)
        var netstatByKey: [ListenerKey: NetstatParser.Parsed] = [:]
        for row in netstat {
            if row.proto == "tcp46", dual.contains(row.port), wildcard(row.address) { continue }
            let key = ListenerKey(proto: row.proto, address: row.address, port: row.port)
            if let prior = netstatByKey[key], prior.pid != row.pid {
                netstatByKey[key] = NetstatParser.Parsed(proto: row.proto, address: row.address, port: row.port, pid: nil)
            } else {
                netstatByKey[key] = row
            }
        }

        var result: [ListeningPort] = []
        var seen: Set<ListenerKey> = []
        for row in lsof {
            let paired = row.proto == "tcp6" && dual.contains(row.port) && wildcard(row.address)
            let key = ListenerKey(proto: paired ? "tcp46" : row.proto, address: paired ? "*" : row.address, port: row.port)
            guard seen.insert(key).inserted else { continue }
            let pid = validPID(row.pid)
            let path = pid.flatMap { Self.executablePath(pid: $0) }
            result.append(ListeningPort(
                proto: key.proto, address: key.address, port: key.port,
                pid: pid.map(Int.init), processName: row.processName, executablePath: path,
                attributionQuality: pid != nil ? .confirmed : .unavailable
            ))
            netstatByKey.removeValue(forKey: key)
        }

        for (key, row) in netstatByKey {
            let pid = validPID(row.pid)
            let path = pid.flatMap { Self.executablePath(pid: $0) }
            result.append(ListeningPort(
                proto: key.proto, address: key.address, port: key.port,
                pid: pid.map(Int.init), processName: nil, executablePath: path,
                attributionQuality: path != nil ? .confirmed : (pid != nil ? .partial : .unavailable)
            ))
        }

        return result.sorted {
            ($0.port, $0.address, $0.proto) < ($1.port, $1.address, $1.proto)
        }
    }

    /// 仅解析数字地址，不查询 DNS。保留 IPv6 区域标识，避免跨接口匹配。
    private static func normalized(_ input: String) -> String {
        var host = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host == "localhost." { return "localhost" }
        let parts = host.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
        var addr = in6_addr()
        if inet_pton(AF_INET6, String(parts[0]), &addr) == 1 {
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            if inet_ntop(AF_INET6, &addr, &buffer, socklen_t(buffer.count)) != nil {
                return String(cString: buffer) + (parts.count == 2 ? "%" + parts[1] : "")
            }
        }
        return host
    }

    private static func loopback(_ host: String) -> Bool {
        if host == "::1" || host == "localhost" { return true }
        var addr = in_addr()
        return host.hasPrefix("127.") && inet_pton(AF_INET, host, &addr) == 1
    }

    private static func accepts(_ host: String, listener: ListeningPort) -> Bool {
        let bound = normalized(listener.address)
        let v4 = listener.proto == "tcp4" || listener.proto == "tcp46"
        let v6 = listener.proto == "tcp6" || listener.proto == "tcp46"
        if host == "localhost" {
            return ((v4 || v6) && bound == "*") || (v4 && ["127.0.0.1", "0.0.0.0"].contains(bound))
                || (v6 && ["::1", "::"].contains(bound))
        }
        let ipv6 = host.contains(":")
        guard ipv6 ? v6 : v4 else { return false }
        if bound == "*" || bound == (ipv6 ? "::" : "0.0.0.0") { return true }
        if bound == "localhost" { return host == "::1" || host == "127.0.0.1" }
        return bound == host
    }

    private static func targets(_ proxy: ProxySnapshot) -> [ProxyEndpoint] {
        let settings = [proxy.global] + proxy.services.filter { !$0.inheritsGlobal }.map(\.settings)
        return Set(settings.flatMap { [$0.http, $0.https, $0.socks].compactMap { $0 } })
            .sorted { ($0.port, $0.host) < ($1.port, $1.host) }
    }

    public static func configuredProxyPorts(_ proxy: ProxySnapshot) -> [Int] {
        Set(targets(proxy).map(\.port)).sorted()
    }

    /// 失败时传入此前已确认的结果（无历史时为空数组），只沿用仍配置的同一端点。
    public static func computeAttribution(proxy: ProxySnapshot, listeners: [ListeningPort],
                                          interfaces: [NetworkInterface] = [],
                                          fallback: [EndpointObservation]? = nil) -> ProxyAttribution {
        let targets = targets(proxy)
        if targets.isEmpty {
            return ProxyAttribution(configuredProxyPorts: [], matches: [], state: .notListening, endpoints: [])
        }
        let addresses = Set(interfaces.flatMap { iface in
            iface.ipv4.map(\.address) + iface.ipv6.flatMap { address -> [String] in
                let ip = normalized(address)
                guard ip.hasPrefix("fe80:") else { return [ip] }
                let bare = String(ip.prefix { $0 != "%" })
                return [bare, bare + "%" + iface.name.lowercased()]
            }
        })
        let observations = targets.map { target -> EndpointObservation in
            let host = normalized(target.host)
            guard loopback(host) || host == "::" || host == "0.0.0.0" || addresses.contains(host) else {
                return EndpointObservation(endpoint: target, matches: [], state: .notLocal)
            }
            if let fallback {
                return fallback.first { $0.endpoint == target && $0.state != .notLocal }
                    ?? EndpointObservation(endpoint: target, matches: [], state: .unavailable)
            }
            let hits = listeners.filter { $0.port == target.port && accepts(host, listener: $0) }
            let state: ProxyListenerState = hits.isEmpty ? .notListening :
                (hits.allSatisfy { $0.attributionQuality == .unavailable } ? .partiallyVisible : .listening)
            return EndpointObservation(endpoint: target, matches: hits, state: state)
        }
        return ProxyAttribution(observations: observations, listeners: listeners)
    }

    // MARK: - 进程路径

    static func executablePath(pid: Int32) -> String? {
        // 无法验证为当前用户进程时不读取可执行路径，也不读取命令行参数。
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == getuid(), info.pbi_ruid == getuid() else { return nil }
        // PROC_PIDPATHINFO_MAXSIZE = 4 * MAXPATHLEN = 4096（宏未导入 Swift）
        let bufferSize = 4 * 1024
        var buffer = [CChar](repeating: 0, count: bufferSize)
        let count = buffer.withUnsafeMutableBufferPointer { pointer -> Int32 in
            guard let base = pointer.baseAddress else { return 0 }
            return proc_pidpath(pid, base, UInt32(bufferSize))
        }
        guard count > 0 else { return nil }
        return String(cString: buffer)
    }
}
