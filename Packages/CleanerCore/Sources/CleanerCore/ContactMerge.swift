import Foundation

/// 原值用于备份和核对。复合字段须由适配器提供无损表示，不能用展示字符串代替。
/// 备注不在字段集合中。不得请求、备份或覆盖备注。
public struct ContactCard: Equatable, Sendable {
    public enum Field: String, Hashable, CaseIterable, Sendable {
        case name, familyName, middleName, namePrefix, nameSuffix, previousFamilyName
        case phoneticGivenName, phoneticMiddleName, phoneticFamilyName, phoneticOrganizationName
        case nickname, organization, department, jobTitle, birthday, nonGregorianBirthday, image, contactType
    }

    public struct Value: Hashable, Sendable {
        public enum Kind: String, Hashable, CaseIterable, Sendable {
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

        /// 电话和邮箱不因标签或格式不同再加一条。已有标签留在原记录上。
        fileprivate var identity: Self {
            switch kind {
            case .phone: return Self(kind, label: nil, value: ContactMatching.phoneKey(value) ?? value)
            case .email: return Self(kind, label: nil, value: ContactMatching.emailKey(value) ?? value)
            default: return self
            }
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

    public var name: String {
        let parts: [Field] = [.namePrefix, .familyName, .middleName, .name, .nameSuffix, .previousFamilyName,
                              .nickname, .phoneticFamilyName, .phoneticMiddleName, .phoneticGivenName]
        return parts.compactMap { fields[$0] }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // vCard 可以重排多值，不能丢失标签、重复次数或改变标签与值的对应关系。
    private var counts: [Value: Int] {
        values.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.containerID == rhs.containerID &&
        lhs.fields == rhs.fields && lhs.counts == rhs.counts
    }

    public func includes(_ other: Self) -> Bool {
        containerID == other.containerID &&
        other.fields.allSatisfy { fields[$0.key] == $0.value } &&
        Set(values.map(\.identity)).isSuperset(of: other.values.map(\.identity))
    }

    /// 多人组也应有一个共同目标，不能沿着一串两两相交的号码推断整组都已合并。
    public static func alreadyMerged(_ cards: [Self], completed: Set<Set<String>>) -> Bool {
        cards.count > 1 && cards.contains { target in
            cards.allSatisfy { source in
                source.id == target.id || (source.containerID == target.containerID &&
                    (target.includes(source) || completed.contains([source.id, target.id])))
            }
        }
    }
}

/// 系统默认新建位置决定候选范围。仅凭 CardDAV 不能识别服务商，也不能保证服务器接受写入。
public struct ContactDefaultContainer: Equatable, Sendable {
    public enum Kind: String, Sendable { case local, cardDAV, exchange, unknown }
    public let id: String
    public let kind: Kind
    public var revision: String { kind.rawValue + "-" + id }

    public init?(defaultID: String?, containers: [(id: String, kind: Kind)]) {
        guard let defaultID, !defaultID.isEmpty,
              defaultID == defaultID.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        let matches = containers.filter { $0.id == defaultID }
        guard matches.count == 1, let match = matches.first,
              match.kind == .local || match.kind == .cardDAV else { return nil }
        id = defaultID
        kind = match.kind
    }

    public func access(for containerID: String) -> ContactSnapshot.Access {
        containerID == id ? .eligibleDefault : .unknown
    }
}

public struct ContactSnapshot: Equatable, Sendable {
    public enum Access: Sendable {
        case writable, eligibleDefault, readOnly, managed, unknown

        public var canAttemptWrite: Bool { self == .writable || self == .eligibleDefault }
    }

    public let card: ContactCard
    public let version: String
    public let isUnified: Bool
    public let access: Access
    public let canPreserveAllFields: Bool

    public init(card: ContactCard, version: String, isUnified: Bool, access: Access,
                canPreserveAllFields: Bool) {
        self.card = card
        self.version = version
        self.isUnified = isUnified
        self.access = access
        self.canPreserveAllFields = canPreserveAllFields
    }

    public var projection: ContactRecord {
        ContactRecord(id: card.id, containerID: card.containerID, isReadOnly: !access.canAttemptWrite || isUnified,
                      name: card.name, phones: card.values.filter { $0.kind == .phone }.map(\.value),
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
public struct ContactRead: Sendable {
    public enum Authorization: Equatable, Sendable {
        case denied
        case full(revision: String)
        case limited(revision: String, visibleIDs: Set<String>)
    }

    public let sequence: UInt64
    public let authorization: Authorization
    public let records: [ContactSnapshot]
    public let databaseVersion: Data

    public init(sequence: UInt64, authorization: Authorization, records: [ContactSnapshot],
                databaseVersion: Data = Data()) {
        self.sequence = sequence
        self.authorization = authorization
        self.records = records
        self.databaseVersion = databaseVersion
    }

    public func candidates() throws -> [ContactCandidate] {
        try validateAccess()
        return try ContactMatching.candidates(for: records.map(\.projection))
    }

    private func validateAccess() throws {
        let allIDs = records.map(\.card.id)
        try validateIDs(allIDs)
        switch authorization {
        case .denied: throw ContactMergeError.notAuthorized
        case let .full(revision): try validateIDs([revision])
        case let .limited(revision, visibleIDs):
            try validateIDs([revision])
            guard Set(allIDs) == visibleIDs else { throw ContactMergeError.notAuthorized }
        }
    }

    func members(_ ids: Set<String>) throws -> [ContactSnapshot] {
        try validateAccess()
        let selected = records.filter { ids.contains($0.card.id) }.sorted { $0.card.id < $1.card.id }
        guard selected.count == ids.count, let first = selected.first else { throw ContactMergeError.invalidGroup }
        try validateIDs([first.card.containerID])
        for record in selected {
            try validateIDs([record.version])
            guard !record.isUnified else { throw ContactMergeError.notOriginal }
            guard record.access.canAttemptWrite, record.card.containerID == first.card.containerID
            else { throw ContactMergeError.notWritable }
        }
        return selected
    }
}

/// 先选参与人。大组允许明确勾选子集，但同时绑定完整分组和所有重叠组。
public struct ContactParticipants: Equatable, Sendable {
    public let members: [ContactSnapshot]
    public let groupIDs: Set<String>
    let authorization: ContactRead.Authorization
    let databaseVersion: Data
    let overlaps: [[String]]

    public init(read: ContactRead, selectedIDs: [String], groupIDs: Set<String>) throws {
        try validateIDs(selectedIDs)
        guard selectedIDs.count <= DeletionReview.batchLimit else { throw ContactMergeError.batchTooLarge }
        let ids = Set(selectedIDs)
        let selected = try read.members(ids)
        let groups = try read.candidates().map { $0.records.map(\.id) }.filter { !ids.isDisjoint(with: $0) }
        guard ids.count > 1, ids.isSubset(of: groupIDs), groups.contains(where: { Set($0) == groupIDs })
        else { throw ContactMergeError.invalidGroup }
        members = selected
        self.groupIDs = groupIDs
        authorization = read.authorization
        databaseVersion = read.databaseVersion
        overlaps = groups
    }

    public func validate(_ read: ContactRead) throws {
        guard try Self(read: read, selectedIDs: members.map(\.card.id), groupIDs: groupIDs) == self
        else { throw ContactMergeError.changed }
    }

    public func verify(_ cards: [ContactCard]) throws {
        guard cards.sorted(by: { $0.id < $1.id }) == members.map(\.card)
        else { throw ContactMergeError.invalidBackup }
    }
}

public struct ContactMergePreview: Equatable, Sendable {
    public enum Decision: Equatable, Sendable {
        case keep, add(ContactCard.Value)
    }

    public let sequence: UInt64
    public let participants: ContactParticipants
    public var authorization: ContactRead.Authorization { participants.authorization }
    public let target: ContactSnapshot
    public let sources: [ContactSnapshot]
    /// 每个可改变的单值必须选择一次，空字符串代表保留目标空值。
    public let options: [ContactCard.Field: Set<String>]
    public var conflicts: [ContactCard.Field: Set<String>] { options.filter { !$0.value.contains("") || $0.value.count > 2 } }
    /// 每组只能追加一种原值和标签，或保留目标。保留项及已有重复项都不动。
    public let additions: [[ContactCard.Value]]

    public var scopeNotice: String? {
        if case .limited = authorization { return "仅统计已授权的联系人" }
        return nil
    }

    public init(read: ContactRead, selectedIDs: [String], targetID: String?, groupIDs: Set<String>? = nil) throws {
        let selection = try ContactParticipants(read: read, selectedIDs: selectedIDs, groupIDs: groupIDs ?? Set(selectedIDs))
        guard let target = selection.members.first(where: { $0.card.id == targetID })
        else { throw ContactMergeError.invalidGroup }
        sequence = read.sequence
        participants = selection
        self.target = target
        sources = selection.members.filter { $0.card.id != targetID }
        var choices: [ContactCard.Field: Set<String>] = [:]
        var groups: [[ContactCard.Value]] = []
        var indices: [ContactCard.Value: Int] = [:]
        let existing = Set(target.card.values.map(\.identity))
        for source in sources {
            for (key, value) in source.card.fields where !value.isEmpty && target.card.fields[key] != value {
                choices[key, default: [target.card.fields[key] ?? ""]].insert(value)
            }
            for value in source.card.values where !existing.contains(value.identity) {
                if let index = indices[value.identity] {
                    if !groups[index].contains(value) { groups[index].append(value) }
                } else {
                    indices[value.identity] = groups.count
                    groups.append([value])
                }
            }
        }
        options = choices
        additions = groups
    }

    public func plan(choices: [ContactCard.Field: String], decisions: [Int: Decision],
                     userSelectedVCF: String) throws -> ContactMergePlan {
        guard target.canPreserveAllFields, sources.allSatisfy(\.canPreserveAllFields)
        else { throw ContactMergeError.incompleteFields }
        guard Set(choices.keys) == Set(options.keys),
              choices.allSatisfy({ options[$0.key]?.contains($0.value) == true }),
              Set(decisions.keys) == Set(additions.indices)
        else { throw ContactMergeError.unresolvedConflicts }
        try validateIDs([userSelectedVCF])
        let name = userSelectedVCF.split(separator: "/", omittingEmptySubsequences: false).last
        guard let name, name.count > 4, name.lowercased().hasSuffix(".vcf")
        else { throw ContactMergeError.invalidBackup }

        var fields = target.card.fields
        var changed = Set<String>()
        for (key, value) in choices where !value.isEmpty && value != fields[key] {
            fields[key] = value
            changed.insert(key.rawValue)
        }
        var values = target.card.values
        for index in additions.indices {
            if case let .add(value) = decisions[index] {
                guard additions[index].contains(value) else { throw ContactMergeError.unresolvedConflicts }
                changed.insert(value.kind.rawValue)
                values.append(value)
            }
        }
        guard !changed.isEmpty else { throw ContactMergeError.unchangedTarget }
        let merged = ContactCard(id: target.card.id, containerID: target.card.containerID,
                                 fields: fields, values: values)
        return ContactMergePlan(preview: self, userSelectedVCF: userSelectedVCF, mergedTarget: merged,
                                changedFields: changed.sorted())
    }
}

public struct ContactMergePlan: Equatable, Sendable {
    public let preview: ContactMergePreview
    public let userSelectedVCF: String
    public let mergedTarget: ContactCard
    public let changedFields: [String]
    public var participantCount: Int { preview.sources.count + 1 }
    public static let notesWarning = "备注无法读取或备份，来源联系人已保留，需要你自己核对后再手动删除。"
    public static let syncWarning = "iCloud 联系人的修改会同步到其他设备，同步有延迟，不要因为短时间内还看到重复就再合并一次。"
    public static let backupWarning = "备份只能恢复已导出的字段。"
}
