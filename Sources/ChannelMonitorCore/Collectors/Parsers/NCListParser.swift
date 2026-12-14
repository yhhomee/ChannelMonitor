import Foundation

// `scutil --nc list` 输出解析。
// 实际格式（服务存在时）：`*  (Connected)  IPSec  "Corp VPN"  1234-5678-...`
// 名称可含空格，因此用正则匹配引号段。本机当前无已配置 VPN 服务，输出仅含表头。
public enum NCListParser {
    // 形如 `*  (Connected)  IPSec  "Corp VPN"  com.apple.IPSec`
    private static let linePattern = #"^\s*\*?\s*\(([A-Za-z]+)\)\s+([A-Za-z0-9]+)\s+"([^"]*)"\s+(\S+)"#

    public static func parse(_ text: String) -> ([VPNService], parseErrors: [String]) {
        var services: [VPNService] = []
        var errors: [String] = []

        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            // 表头
            if trimmed.hasPrefix("Available") || trimmed.hasPrefix("=") { continue }

            guard let match = regexMatch(trimmed) else {
                errors.append("无法解析行：\(trimmed)")
                continue
            }
            let status = match.status
            let kind = match.kind
            let name = match.name
            let serviceID = match.serviceID

            services.append(VPNService(
                enabled: trimmed.hasPrefix("*"),
                status: status, kind: kind, name: name, serviceID: serviceID
            ))
        }
        return (services, errors)
    }

    private static func regexMatch(_ line: String) -> (status: String, kind: String, name: String, serviceID: String)? {
        guard let regex = try? NSRegularExpression(pattern: linePattern) else { return nil }
        let range = NSRange(line.startIndex..., in: line)
        guard let match = regex.firstMatch(in: line, options: [], range: range),
              match.numberOfRanges == 5
        else { return nil }

        func capture(_ index: Int) -> String {
            guard let r = Range(match.range(at: index), in: line) else { return "" }
            return String(line[r])
        }
        return (capture(1), capture(2), capture(3), capture(4))
    }
}