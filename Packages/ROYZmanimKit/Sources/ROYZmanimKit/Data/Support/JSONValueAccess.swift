import Foundation

/// Reading and writing JSONValue (Spec.swift) the way the site reads its JSON answers.
extension JSONValue {
    static func parse(_ data: Data) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: data) }

    func data(sorted: Bool = false) -> Data {
        let e = JSONEncoder()
        if sorted { e.outputFormatting = [.sortedKeys] }
        return (try? e.encode(self)) ?? Data("null".utf8)
    }

    subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    subscript(index: Int) -> JSONValue? {
        if case .array(let a) = self, index >= 0, index < a.count { return a[index] }
        return nil
    }

    /// A finite number (JS's `Number.isFinite(v)`), else nil.
    var number: Double? { if case .number(let n) = self, n.isFinite { return n }; return nil }
    var string: String? { if case .string(let s) = self { return s }; return nil }
    var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    var array: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    var object: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
    var isNull: Bool { if case .null = self { return true }; return false }

    /// JS truthiness (for `x ? ... : ...` on a value from JSON).
    var truthy: Bool {
        switch self {
        case .null: return false
        case .bool(let b): return b
        case .number(let n): return n != 0 && !n.isNaN
        case .string(let s): return !s.isEmpty
        case .array, .object: return true
        }
    }

    /// Numbers of an array, null (or anything else) as nil: an hourly column.
    var numbers: [Double?] { (array ?? []).map { $0.number } }

    /// Decode a Codable value from it.
    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(T.self, from: data())
    }

    static func encode<T: Encodable>(_ value: T) throws -> JSONValue {
        try JSONValue.parse(JSONEncoder().encode(value))
    }
}
