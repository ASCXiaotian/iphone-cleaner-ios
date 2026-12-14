import Foundation

/// 原值用于备份和核对。复合字段须由适配器提供无损表示，不能用展示字符串代替。
/// 备注不在字段集合中。不得请求、备份或覆盖备注。
public struct ContactCard: Equatable {
    public enum Field: Hashable {
        case name, organization, nickname, department, jobTitle, birthday, nonGregorianBirthday, image
    }

    public struct Value: Hashable {
        public enum Kind: Hashable {
            case phone, email, address, url, date, relation, socialProfile, instantMessage
        }

        public let kind: Kind
        public let label: String?
        public let value: String

        public init(_ kind: Kind, label: String?, value: String) {
            self.kind = kind
            self.label = label
            self.value = value
        }
    }

    public let id: String
    public let containerID: String
    public let fields: [Field: String]
    public let values: [Value]

    public init(id: String, containerID: String, fields: [Field: String], values: [Value]) {
        self.id = id
        self.containerID = containerID
        self.fields = fields
        self.values = values
    }

    // vCard 可以重排多值，不能丢失标签、重复次数或改变标签与值的对应关系。
    fileprivate var counts: [Value: Int] {
        values.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.containerID == rhs.containerID &&
        lhs.fields == rhs.fields && lhs.counts == rhs.counts
    }
}

public struct ContactSnapshot: Equatable {
    public enum Access { case writable, readOnly, managed, unknown }

    public let card: ContactCard
    public let version: String
    public let isUnified: Bool
    public let access: Access
    /// 除备注外，读取不完整、存在无法保全的未建模内容或无法无损写回时必须为 false。
    public let canPreserveAllFields: Bool

    public init(card: ContactCard, version: String, isUnified: Bool, access: Access,
                canPreserveAllFields: Bool) {
        self.card = card
        self.version = version
        self.isUnified = isUnified
        self.access = access
        self.canPreserveAllFields = canPreserveAllFields
    }

    fileprivate var projection: ContactRecord {
        ContactRecord(id: card.id, containerID: card.containerID, isReadOnly: access != .writable,
                      name: card.fields[.name] ?? "",
                      phones: card.values.filter { $0.kind == .phone }.map(\.value),
                      emails: card.values.filter { $0.kind == .email }.map(\.value),
                      organization: card.fields[.organization] ?? "")
    }
}

public enum ContactMergeError: Error {
    case notAuthorized, notOriginal, notWritable, invalidGroup, batchTooLarge
    case incompleteFields, unresolvedConflicts, unchangedTarget, invalidBackup
    case wrongStep, staleRead, changed, notConfirmed, notReady
}

/// 一次完整的授权范围内重读。sequence 由适配器在实际取回新数据后递增。
public struct ContactRead {
    public enum Authorization: Equatable {
        case denied
        case full(revision: String)
        case limited(revision: String, visibleIDs: Set<String>)
    }

    public let sequence: UInt64
    public let authorization: Authorization
    public let records: [ContactSnapshot]

    public init(sequence: UInt64, authorization: Authorization, records: [ContactSnapshot]) {
        self.sequence = sequence
        self.authorization = authorization
        self.records = records
    }

    func members(_ ids: Set<String>) throws -> [ContactSnapshot] {
        let allIDs = records.map(\.card.id)
        try validateIDs(allIDs)
        switch authorization {
        case .denied: throw ContactMergeError.notAuthorized
        case let .full(revision): try validateIDs([revision])
        case let .limited(revision, visibleIDs):
            try validateIDs([revision])
            guard Set(allIDs) == visibleIDs else { throw ContactMergeError.notAuthorized }
        }
        let selected = records.filter { ids.contains($0.card.id) }.sorted { $0.card.id < $1.card.id }
        guard selected.count == ids.count, let first = selected.first else { throw ContactMergeError.invalidGroup }
        try validateIDs([first.card.containerID])
        for record in selected {
            try validateIDs([record.version])
            guard !record.isUnified else { throw ContactMergeError.notOriginal }
            guard record.access == .writable, record.card.containerID == first.card.containerID
            else { throw ContactMergeError.notWritable }
        }
        return selected
    }
}

/// 一次只预览一个完整的同号候选。用户显式选择参加合并的组和写入目标。
public struct ContactMergePreview: Equatable {
    public let sequence: UInt64
    public let authorization: ContactRead.Authorization
    public let target: ContactSnapshot
    public let sources: [ContactSnapshot]
    public let conflicts: [ContactCard.Field: Set<String>]
    private let options: [ContactCard.Field: Set<String>]

    public var scopeNotice: String? {
        if case .limited = authorization { return "仅统计已授权的联系人" }
        return nil
    }

    public init(read: ContactRead, selectedIDs: [String], targetID: String?) throws {
        try validateIDs(selectedIDs)
        guard selectedIDs.count <= DeletionReview.batchLimit else { throw ContactMergeError.batchTooLarge }
        let ids = Set(selectedIDs)
        let members = try read.members(ids)
        guard let target = members.first(where: { $0.card.id == targetID }),
              try ContactMatching.candidates(for: read.records.map(\.projection)).contains(where: {
                  Set($0.records.map(\.id)) == ids
              }) else { throw ContactMergeError.invalidGroup }

        var options: [ContactCard.Field: Set<String>] = [:]
        for member in members {
            for (key, value) in member.card.fields where !value.isEmpty {
                options[key, default: []].insert(value)
            }
        }
        sequence = read.sequence
        authorization = read.authorization
        self.target = target
        sources = members.filter { $0.card.id != targetID }
        self.options = options
        conflicts = options.filter { $0.value.count > 1 }
    }

    public func plan(choices: [ContactCard.Field: String], userSelectedVCF: String) throws -> ContactMergePlan {
        guard target.canPreserveAllFields, sources.allSatisfy(\.canPreserveAllFields)
        else { throw ContactMergeError.incompleteFields }
        guard Set(choices.keys) == Set(conflicts.keys),
              choices.allSatisfy({ conflicts[$0.key]?.contains($0.value) == true })
        else { throw ContactMergeError.unresolvedConflicts }
        try validateIDs([userSelectedVCF])
        let name = userSelectedVCF.split(separator: "/", omittingEmptySubsequences: false).last
        guard let name, name.count > 4, name.lowercased().hasSuffix(".vcf")
        else { throw ContactMergeError.invalidBackup }

        var fields = target.card.fields
        for (key, values) in options {
            fields[key] = choices[key] ?? values.first
        }
        // 多重集并集。保留每种原值及标签的最大出现次数，避免反复追加共享号码。
        var values = target.card.values
        var counts = target.card.counts
        for source in sources {
            var seen: [ContactCard.Value: Int] = [:]
            for value in source.card.values {
                let occurrence = (seen[value] ?? 0) + 1
                seen[value] = occurrence
                if occurrence > counts[value, default: 0] {
                    counts[value] = occurrence
                    values.append(value)
                }
            }
        }
        let merged = ContactCard(id: target.card.id, containerID: target.card.containerID,
                                 fields: fields, values: values)
        guard merged != target.card else { throw ContactMergeError.unchangedTarget }
        return ContactMergePlan(preview: self, userSelectedVCF: userSelectedVCF, mergedTarget: merged)
    }
}

public struct ContactMergePlan: Equatable {
    public let preview: ContactMergePreview
    public let userSelectedVCF: String
    public let mergedTarget: ContactCard
    public var participantCount: Int { preview.sources.count + 1 }
    public static let notesWarning = "备注无法读取或备份，来源联系人已保留，需要你自己核对后再手动删除。"
    public static let syncWarning = "iCloud 联系人的修改会同步到所有设备。同步可能有延迟，请勿因短时间内仍看到重复而再次合并。"
    public static let backupWarning = "备份只能恢复已导出的字段。"
}
