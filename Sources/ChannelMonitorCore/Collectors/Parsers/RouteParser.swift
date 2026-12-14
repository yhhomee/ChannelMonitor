import Foundation

// 实施规格书 §2.3：netstat 路由表解析。
// 纯函数解析器，可单测；不做任何判断。

public enum RouteParser {

    /// 解析 `netstat -rn -f inet`（IPv4）单表。
    /// 返回“原始行”，上游再分类 default / virtual / notable。
    public static func parseIPv4Table(_ lines: [String]) -> [RouteEntry] {
        var entries: [RouteEntry] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let tokens = trimmed.split(separator: " ")
            guard tokens.count >= 2 else { continue }

            // 跳过表头
            let first = String(tokens[0])
            if first == "Routing" || first == "Internet:" || first == "Internet6:" || first == "Destination" {
                continue
            }
            // IPv6 段（-f inet 不应出现，兜底跳过）
            if first.hasSuffix(":") { continue }

            let destination = String(tokens[0])
            let gateway = String(tokens[1])
            guard let flags = tokens[safe: 2] else { continue }
            let netif = tokens[safe: 3].map(String.init) ?? ""

            entries.append(RouteEntry(
                destination: destination,
                gateway: gateway,
                flags: String(flags),
                interface: netif
            ))
        }
        return entries
    }

    /// 解析 `netstat -rn -f inet6`。IPv6 表 P0 仅入快照与时间线，不生成告警。
    public static func parseIPv6Table(_ lines: [String]) -> [RouteEntry] {
        // 与 IPv4 同样式，但部分行 Netif 列嵌在 Destination 中，按 token 长度容错。
        var entries: [RouteEntry] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let tokens = trimmed.split(separator: " ")
            guard tokens.count >= 2 else { continue }

            let first = String(tokens[0])
            if first == "Routing" || first == "Internet:" || first == "Internet6:" || first == "Destination" {
                continue
            }
            if first.hasSuffix(":") { continue }

            let destination = String(tokens[0])
            let gateway = String(tokens[1])
            guard let flags = tokens[safe: 2] else { continue }
            let netif = tokens[safe: 3].map(String.init) ?? ""

            entries.append(RouteEntry(
                destination: destination,
                gateway: gateway,
                flags: String(flags),
                interface: netif
            ))
        }
        return entries
    }

    /// 默认路由交叉校验：解析 `route -n get default` 输出。
    public static func parseRouteGetDefault(_ lines: [String]) -> DefaultRouteCheck? {
        var gateway: String?
        var interface: String?
        var flags: String?
        var mtu: Int?
        var mtuHeaderIndex: Int?

        let trimmedLines = lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        for line in trimmedLines {
            if line.hasPrefix("gateway:") {
                gateway = String(line.dropFirst("gateway:".count)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("interface:") {
                interface = String(line.dropFirst("interface:".count)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("flags:") {
                flags = String(line.dropFirst("flags:".count)).trimmingCharacters(in: .whitespaces)
            } else {
                let tokens = line.split(separator: " ")
                if tokens.contains("mtu") {
                    mtuHeaderIndex = tokens.firstIndex(of: "mtu")
                }
            }
        }

        if let mtuHeaderIndex, mtuHeaderIndex + 1 < trimmedLines.count {
            let valueTokens = trimmedLines[mtuHeaderIndex + 1].split(separator: " ")
            if valueTokens.indices.contains(mtuHeaderIndex) {
                mtu = Int(valueTokens[mtuHeaderIndex])
            }
        }

        guard let gateway, let interface else { return nil }
        return DefaultRouteCheck(gateway: gateway, interface: interface, flags: flags, mtu: mtu)
    }
}

extension Collection {
    fileprivate subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}