import Foundation

/// 設定の復元で、解釈できずに初期値へ戻した（または除外した）項目を集める。
final class ConfigDecodingIssues {
    private(set) var paths: [String] = []

    func record(_ codingPath: [CodingKey]) {
        paths.append(codingPath.map(\.stringValue).joined(separator: "."))
    }
}

extension CodingUserInfoKey {
    static let configIssues = CodingUserInfoKey(rawValue: "facet.configIssues")!
}

/// 1項目が解釈できなくても、他の項目は読み取る。
struct LenientContainer<Key: CodingKey> {
    let raw: KeyedDecodingContainer<Key>
    private let issues: ConfigDecodingIssues?

    init(_ decoder: Decoder, keyedBy: Key.Type) throws {
        raw = try decoder.container(keyedBy: Key.self)
        issues = decoder.userInfo[.configIssues] as? ConfigDecodingIssues
    }

    /// 無いキーは初期値。解釈できない値も初期値にして記録する。
    func value<T: Decodable>(_ key: Key, _ fallback: @autoclosure () -> T) -> T {
        do {
            return try raw.decodeIfPresent(T.self, forKey: key) ?? fallback()
        } catch {
            issues?.record(raw.codingPath + [key])
            return fallback()
        }
    }

    /// 配列は解釈できない要素だけを除外する。
    func array<T: Decodable>(_ key: Key, _ fallback: @autoclosure () -> [T]) -> [T] {
        let elements: [Element<T>]? = value(key, nil)
        guard let elements else { return fallback() }
        let decoded = elements.compactMap(\.value)
        if decoded.count != elements.count { issues?.record(raw.codingPath + [key]) }
        return decoded
    }

    private struct Element<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }
}
