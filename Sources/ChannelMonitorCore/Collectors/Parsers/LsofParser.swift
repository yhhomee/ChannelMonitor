import Foundation

// `lsof -nP -iTCP -sTCP:LISTEN` 输出解析（规格书 §2.5 三级组合第 1 级）。
// 纯函数，可单测。
public enum LsofParser {

    public struct Parsed: Hashable, Sendable {
        public let processName: String
        public let pid: Int?
        public let proto: String          // "tcp4" / "tcp6"
        public let address: String        // "127.0.0.1" / "*"
        public let port: Int

        public init(processName: String, pid: Int?, proto: String, address: String, port: Int) {
            self.processName = processName
            self.pid = pid
            self.proto = proto
            self.address = address
            self.port = port
        }
    }

    public static func parse(_ text: String) -> [Parsed] {
        var results: [Parsed] = []
        for line in text.components(separatedBy: "\n") {
            guard !line.isEmpty else { continue }
            guard !line.hasPrefix("COMMAND") else { continue }

            let tokens = line.split(separator: " ", omittingEmptySubsequences: true)
            // COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME
            guard tokens.count >= 9 else { continue }

            let processName = String(tokens[0])
            let pid = Int(tokens[1])
            let type = String(tokens[4])
            let proto: String = type == "IPv6" ? "tcp6" : "tcp4"

            let nameToken = String(tokens[8])
            // 形如 "127.0.0.1:14013 (LISTEN)" / "*:49169 (LISTEN)" / "[::1]:1234 (LISTEN)"
            guard let (address, port) = Self.parseEndpoint(nameToken) else { continue }

            results.append(Parsed(processName: processName, pid: pid, proto: proto, address: address, port: port))
        }
        return results
    }

    /// 解析 NAME 中的端点，忽略 " (LISTEN)" 后缀。支持 IPv6 括号形式。
    public static func parseEndpoint(_ name: String) -> (address: String, port: Int)? {
        var token = name
        if token.hasSuffix(")") {
            token = token.replacingOccurrences(of: "(LISTEN)", with: "").trimmingCharacters(in: .whitespaces)
        }

        if token.hasPrefix("[") {
            // [addr]:port
            guard let close = token.firstIndex(of: "]") else { return nil }
            let address = String(token[token.index(after: token.startIndex)..<close])
            let after = token[token.index(after: close)...]
            guard after.hasPrefix(":"), let port = Int(after.dropFirst()) else { return nil }
            return (address, port)
        }

        guard let lastColon = token.lastIndex(of: ":") else { return nil }
        let address = String(token[..<lastColon])
        guard let port = Int(token[token.index(after: lastColon)...]) else { return nil }
        return (address, port)
    }
}