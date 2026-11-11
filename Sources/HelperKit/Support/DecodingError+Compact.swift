import Foundation

extension DecodingError {
    /// A short, one-line reason (the default description is long and includes debug text).
    var compactDescription: String {
        switch self {
        case .dataCorrupted(let context):
            return context.codingPath.isEmpty ? "invalid JSON" : "invalid value at \(Self.describe(context.codingPath))"
        case .keyNotFound(let key, let context):
            let parent = context.codingPath.isEmpty ? "" : " in \(Self.describe(context.codingPath))"
            return "missing field '\(key.stringValue)'\(parent)"
        case .typeMismatch(_, let context), .valueNotFound(_, let context):
            return "wrong type at \(Self.describe(context.codingPath))"
        @unknown default:
            return "undecodable content"
        }
    }

    private static func describe(_ codingPath: [CodingKey]) -> String {
        let path = codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".")
        return path.isEmpty ? "top level" : "'\(path)'"
    }
}
