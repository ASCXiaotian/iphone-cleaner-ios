import Foundation

/// 仅为匹配投影。未经裁剪的原始联系人仍由 App 保管。
public struct ContactRecord: Equatable {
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
}

public struct ContactCandidate: Equatable {
    public let records: [ContactRecord]

    // 保留每个字段的原值及来源。单值字段冲突交由用户选择。
    public var names: [String] { distinct(records.map(\.name)) }
    public var organizations: [String] { distinct(records.map(\.organization)) }
    public var phones: [String] { distinct(records.flatMap(\.phones)) }
    public var emails: [String] { distinct(records.flatMap(\.emails)) }
    public var hasConflicts: Bool { names.count > 1 || organizations.count > 1 }

    private func distinct(_ values: [String]) -> [String] {
        let trimmed = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return Set(trimmed.filter { !$0.isEmpty }).sorted()
    }
}

public enum ContactMatching {
    /// 同一个完整号码才产生候选。共用电话不代表同一个人，不跨号码传递合并。
    public static func candidates(for records: [ContactRecord]) throws -> [ContactCandidate] {
        try validateIDs(records.map(\.id))
        var byPhone: [String: [ContactRecord]] = [:]
        for record in records.sorted(by: { $0.id < $1.id }) {
            for phone in Set(record.phones.compactMap(phoneKey)) {
                byPhone[phone, default: []].append(record)
            }
        }

        var seen = Set<[String]>()
        var result: [ContactCandidate] = []
        for phone in byPhone.keys.sorted() {
            guard let matches = byPhone[phone], let first = matches.first, matches.count > 1,
                  matches.allSatisfy({ !$0.isReadOnly && $0.containerID == first.containerID }),
                  !first.containerID.isEmpty,
                  first.containerID == first.containerID.trimmingCharacters(in: .whitespacesAndNewlines),
                  seen.insert(matches.map(\.id)).inserted else { continue }
            result.append(ContactCandidate(records: matches))
        }
        return result
    }

    private static func phoneKey(_ raw: String) -> String? {
        let key = raw.filter { !" ()-".contains($0) }
        let digits = key.dropFirst(key.hasPrefix("+") ? 1 : 0)
        guard (7...15).contains(digits.count),
              digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return key
    }
}
