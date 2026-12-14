import Foundation

// `netstat -anv -p tcp` 输出解析（规格书 §2.5 第 2 级：所有用户 PID 兜底）。
//
// 实测行格式（macOS 15）：
//   tcp4  0  0  127.0.0.1.7892  *.*  LISTEN  0  0  131072  131072  4200  0  ...
//   tcp6  ...  ::1.6311  `.  ...
//
// 列定位（0 基）：0=proto，3=local，5=state（LISTEN），10=PID。
// local：IPv4 "127.0.0.1.7892"，通配 "*.49169"，IPv6 "fe80::1%en0.5353"。
public enum NetstatParser {

    public struct Parsed: Hashable, Sendable {
        public let proto: String        // "tcp4" / "tcp6"
        public let address: String      // "127.0.0.1" / "*" / "fe80::1%en0"
        public let port: Int
        public let pid: Int?

        public init(proto: String, address: String, port: Int, pid: Int?) {
            self.proto = proto
            self.address = address
            self.port = port
            self.pid = pid
        }
    }

    public static func parse(_ text: String, listeningOnly: Bool = true) -> [Parsed] {
        var results: [Parsed] = []
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.hasPrefix("tcp") else { continue }
            let tokens = trimmed.split(separator: " ", omittingEmptySubsequences: true)
            guard tokens.count >= 6 else { continue }

            let proto = String(tokens[0])
            let state = String(tokens[5])
            if listeningOnly && state != "LISTEN" { continue }

            guard let (address, port) = Self.parseLocalAddress(String(tokens[3])) else { continue }
            guard let rawPid = tokens[safe: 10], let pid = Int(rawPid), pid > 0 else {
                results.append(Parsed(proto: proto, address: address, port: port, pid: nil))
                continue
            }
            results.append(Parsed(proto: proto, address: address, port: port, pid: pid))
        }
        return results
    }

    /// 本地地址 "127.0.0.1.7892" / "*.49169" / "fe80::1%en0.5353" → (address, port)。
    public static func parseLocalAddress(_ local: String) -> (address: String, port: Int)? {
        guard let lastDot = local.lastIndex(of: ".") else { return nil }
        let address = String(local[..<lastDot])
        guard let port = Int(local[local.index(after: lastDot)...]) else { return nil }
        return (address, port)
    }
}

extension Collection {
    fileprivate subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}