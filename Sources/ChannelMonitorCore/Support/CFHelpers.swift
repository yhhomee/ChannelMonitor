import Foundation

/// SCDynamicStore 返回的 CFDictionary 桥接为 [String: Any] 后的取值助手。
/// 全部返回可选值：键不存在或类型不符 = 未配置，调用方按“正常缺失”处理，
/// 不得当作采集失败（规格书 §2.1 边界）。
extension Dictionary where Key == String, Value == Any {
    func intValue(_ key: String) -> Int? {
        switch self[key] {
        case let number as NSNumber: return number.intValue
        case let string as String: return Int(string)
        default: return nil
        }
    }

    func stringValue(_ key: String) -> String? {
        self[key] as? String
    }

    func stringArrayValue(_ key: String) -> [String]? {
        switch self[key] {
        case let array as [String]: return array
        // ExceptionsList 偶尔以 CFArray 出现，逐项桥接兜底
        case let array as [Any]: return array.compactMap { $0 as? String }
        default: return nil
        }
    }
}
