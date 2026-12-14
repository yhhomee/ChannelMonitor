import Foundation

/// 采集器协议与统一结果类型（实施规格书 §2）。
/// 采集器只输出客观数据，不做判断、不打分、不产生告警。

public enum CollectorSource: String, Codable, CaseIterable, Sendable {
    case proxy
    case interfaces
    case routes
    case dns
    case processes
}

public enum CollectionError: Error, Codable, Equatable, Sendable {
    case unavailable(reason: String)
    case parseFailed(reason: String)
    case permissionDenied(reason: String)
}

/// 各采集器的具体负载。M0 CLI 用枚举聚合；M2 应用阶段由 AppModel 拆包装配。
public enum SnapshotSection: Sendable {
    case proxy(ProxySnapshot)
    case interfaces(InterfaceSnapshot)
    case routes(RouteSnapshot)
    case dns(DNSSnapshot)
    case processes(ProcessPortSnapshot)
}

public struct CollectorResult: Sendable {
    public let source: CollectorSource
    public let capturedAt: Date
    public let value: SnapshotSection
    public let errors: [CollectionError]   // 空数组表示完整成功

    public init(source: CollectorSource, capturedAt: Date, value: SnapshotSection, errors: [CollectionError]) {
        self.source = source
        self.capturedAt = capturedAt
        self.value = value
        self.errors = errors
    }
}

public protocol Collector: Sendable {
    var source: CollectorSource { get }
    /// 不 throws：失败也走 errors，由上层决定状态（规格书 §2）。
    func collect() -> CollectorResult
}
