import Foundation

// 按源分发到具体采集器（规格 §2）。
// MonitorSession 的分节奏调度与 SnapshotAssembler 的全量采集共用同一入口，
// 保证两条链路的采集语义一致。processes 依赖本轮代理配置做归因。

public enum SourceCapture {

    public static func capture(_ source: CollectorSource, proxy: ProxySnapshot) -> CollectorResult {
        switch source {
        case .proxy:
            return ProxyCollector().collect()
        case .dns:
            return DNSCollector().collect()
        case .interfaces:
            return InterfaceCollector().collect()
        case .routes:
            return RouteCollector().collect()
        case .processes:
            return ProcessPortCollector().collect(proxy: proxy)
        }
    }
}