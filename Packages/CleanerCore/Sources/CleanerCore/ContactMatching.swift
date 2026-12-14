import Foundation

/// 仅为匹配投影。未经裁剪的原始联系人仍由 App 保管。
public struct ContactRecord: Equatable, Sendable {
    public let id: String
    public let containerID: String
    public let isReadOnly: Bool
    public let name: String
    public let phones: [String]
    public let emails: [String]
    public let organization: String

    public init(id: String, containerID: String, isReadOnly: Bool, name: String,
                phones: [String], emails: [String] = [], organization: String = "") {
        self.id = id
        self.containerID = containerID
        self.isReadOnly = isReadOnly
        self.name = name
        self.phones = phones
        self.emails = emails
        self.organization = organization
    }

    // 有内容但无法规范化的号码仍是联系方式，不能把这类卡片当作空卡。
    public var missingDetails: Bool {
        ([name] + phones + emails).allSatisfy { ContactMatching.trim($0).isEmpty }
    }
}

public struct ContactCandidate: Equatable, Sendable {
    public let records: [ContactRecord]

    public var names: [String] { distinct(records.map(\.name)) }
    public var organizations: [String] { distinct(records.map(\.organization)) }
    public var phones: [String] { distinct(records.flatMap(\.phones)) }
    public var emails: [String] { distinct(records.flatMap(\.emails)) }
    public var hasConflicts: Bool { names.count > 1 || organizations.count > 1 }

    private func distinct(_ values: [String]) -> [String] {
        Set(values.map(ContactMatching.trim).filter { !$0.isEmpty }).sorted()
    }
}

public enum ContactMatching {
    fileprivate static func trim(_ raw: String) -> String {
        raw.folding(options: .widthInsensitive, locale: nil).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 在同一容器内按一个完整键分组。共用电话不代表同一个人，不做传递合并。
    public static func candidates(for records: [ContactRecord]) throws -> [ContactCandidate] {
        try validateIDs(records.map(\.id))
        var groups: [String: [String: [ContactRecord]]] = [:]
        for record in records.sorted(by: { $0.id < $1.id }) {
            let container = record.containerID
            guard !record.isReadOnly, !container.isEmpty,
                  container == container.trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
            let keys = record.phones.compactMap(phoneKey) + record.emails.compactMap(emailKey)
            for key in Set(keys) {
                groups[container, default: [:]][key, default: []].append(record)
            }
        }
        var seen = Set<[String]>()
        var result: [ContactCandidate] = []
        for (_, matches) in groups.sorted(by: { $0.key < $1.key }) {
            for key in matches.keys.sorted() {
                guard let group = matches[key], group.count > 1,
                      seen.insert(group.map(\.id)).inserted else { continue }
                result.append(ContactCandidate(records: group))
            }
        }
        return result
    }

    static func phoneKey(_ raw: String) -> String? {
        let key = trim(raw).filter { !" ()-.\u{a0}\u{202f}\u{2010}\u{2011}".contains($0) }
        let digits = key.dropFirst(key.hasPrefix("+") ? 1 : 0)
        guard (7...15).contains(digits.count),
              digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return key
    }

    static func emailKey(_ raw: String) -> String? {
        let key = trim(raw).lowercased()
        let parts = key.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
              !key.unicodeScalars.contains(where: {
                  CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
              }) else { return nil }
        return key
    }
}
