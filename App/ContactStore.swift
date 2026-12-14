import CleanerCore
import Contacts
import Foundation

enum ContactPermission: Equatable, Sendable {
    case prompt, denied, restricted, limited, full

    static var current: Self {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        if #available(iOS 18, *), status == .limited { return .limited }
        if status == .authorized { return .full }
        if status == .notDetermined { return .prompt }
        if status == .restricted { return .restricted }
        return .denied
    }

    var allowed: Bool { self == .limited || self == .full }
}

struct ContactFetch {
    let read: ContactRead
    let originals: [String: CNMutableContact]
}

protocol ContactStoreAccess {
    func fetch(sequence: UInt64, keeping ids: Set<String>, cancellable: Bool) throws -> ContactFetch
    func checkScope(_ read: ContactRead, target: ContactCard) throws
    func save(_ request: CNSaveRequest) throws
}

/// 每次操作重新创建。CNContainer 只有类型、标识和名称，没有逐账户的可写/受管标志。
/// 只接受系统默认新建位置的本机或 CardDAV 原始记录，不依赖名称猜测服务商。
struct DeviceContactStore: ContactStoreAccess {
    private let store = CNContactStore()

    private func enumerate(keys: [CNKeyDescriptor], container: String? = nil, cancellable: Bool,
                           visit: (CNContact) throws -> Void) throws {
        let request = CNContactFetchRequest(keysToFetch: keys)
        request.unifyResults = false
        if let container { request.predicate = CNContact.predicateForContactsInContainer(withIdentifier: container) }
        var failure: Error?
        try store.enumerateContacts(with: request) { contact, stop in
            do {
                if cancellable { try Task.checkCancellation() }
                guard contact.areKeysAvailable(keys) else { throw ContactMergeError.incompleteFields }
                try visit(contact)
            } catch {
                failure = error
                stop.pointee = true
            }
        }
        if let failure { throw failure }
    }

    private func currentDefault() throws -> ContactDefaultContainer? {
        let containers = try store.containers(matching: nil).map { container in
            let kind: ContactDefaultContainer.Kind
            switch container.type {
            case .local: kind = .local
            case .cardDAV: kind = .cardDAV
            case .exchange: kind = .exchange
            case .unassigned: kind = .unknown
            @unknown default: kind = .unknown
            }
            return (id: container.identifier, kind: kind)
        }
        return ContactDefaultContainer(defaultID: store.defaultContainerIdentifier(), containers: containers)
    }

    private func visibleIDs(cancellable: Bool) throws -> Set<String> {
        var ids = Set<String>()
        try enumerate(keys: [CNContactIdentifierKey as NSString], cancellable: cancellable) { contact in
            guard ids.insert(contact.identifier).inserted else { throw ContactMergeError.changed }
        }
        return ids
    }

    private func scope(_ permission: ContactPermission, account: ContactDefaultContainer?,
                       ids: Set<String>) -> ContactRead.Authorization {
        let revision = account?.revision ?? "no-supported-default"
        return permission == .full ? .full(revision: revision) : .limited(revision: revision, visibleIDs: ids)
    }

    func fetch(sequence: UInt64, keeping ids: Set<String>, cancellable: Bool) throws -> ContactFetch {
        let permission = ContactPermission.current
        guard permission.allowed else { throw ContactMergeError.notAuthorized }
        let token = store.currentHistoryToken
        let account = try currentDefault()
        var records: [String: ContactSnapshot] = [:]
        var originals: [String: CNMutableContact] = [:]
        // 所有可见 ID 和空卡提示都来自不统一的请求。外部账户只取判断空卡所需的键。
        let common = [CNContactIdentifierKey, CNContactGivenNameKey, CNContactFamilyNameKey, CNContactMiddleNameKey,
                      CNContactNamePrefixKey, CNContactNameSuffixKey, CNContactPreviousFamilyNameKey, CNContactNicknameKey,
                      CNContactPhoneticGivenNameKey, CNContactPhoneticFamilyNameKey, CNContactPhoneticMiddleNameKey,
                      CNContactOrganizationNameKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey]
        try enumerate(keys: common.map { $0 as NSString }, cancellable: cancellable) { c in
            let id = c.identifier
            guard records[id] == nil else { throw ContactMergeError.changed }
            let name = [c.namePrefix, c.familyName, c.middleName, c.givenName, c.nameSuffix, c.previousFamilyName,
                        c.nickname, c.phoneticFamilyName, c.phoneticMiddleName, c.phoneticGivenName].joined(separator: " ")
            let phones = c.phoneNumbers.map { ContactCard.Value(.phone, label: $0.label, value: $0.value.stringValue) }
            let emails = c.emailAddresses.map { ContactCard.Value(.email, label: $0.label, value: $0.value as String) }
            let card = ContactCard(id: id, containerID: "", fields: [.name: name, .organization: c.organizationName],
                                   values: phones + emails)
            records[id] = ContactSnapshot(card: card, version: "excluded", isUnified: false,
                                          access: .unknown, canPreserveAllFields: false)
        }
        if let account, let token, !token.isEmpty {
            try enumerate(keys: ContactCodec.keys, container: account.id, cancellable: cancellable) { c in
                try autoreleasepool {
                    let id = c.identifier
                    guard records[id]?.access == .unknown, let copy = c.mutableCopy() as? CNMutableContact
                    else { throw ContactMergeError.changed }
                    let card = try ContactCodec.project(copy, id: id, container: account.id)
                    let version = try ContactCodec.version(card)
                    records[id] = ContactSnapshot(card: card, version: version, isUnified: false,
                                                  access: account.access(for: card.containerID), canPreserveAllFields: true)
                    if ids.contains(id) { originals[id] = copy }
                }
            }
        }
        guard ContactPermission.current == permission, try currentDefault() == account,
              try visibleIDs(cancellable: cancellable) == Set(records.keys), store.currentHistoryToken == token
        else { throw ContactMergeError.changed }
        let auth = scope(permission, account: account, ids: Set(records.keys))
        let read = ContactRead(sequence: sequence, authorization: auth,
                               records: records.values.sorted { $0.card.id < $1.card.id }, databaseVersion: token ?? Data())
        return ContactFetch(read: read, originals: originals)
    }

    /// 完成文件协调和日志落盘后，再核对授权集合、容器和全库变更令牌。公开 API 不提供原子比较并写入。
    func checkScope(_ read: ContactRead, target: ContactCard) throws {
        let permission = ContactPermission.current
        guard permission.allowed, !read.databaseVersion.isEmpty, let account = try currentDefault(),
              target.containerID == account.id else { throw ContactMergeError.notWritable }
        let visible = try visibleIDs(cancellable: true)
        guard visible == Set(read.records.map(\.card.id)), visible.contains(target.id),
              scope(permission, account: account, ids: visible) == read.authorization,
              permission == ContactPermission.current, try currentDefault() == account,
              store.currentHistoryToken == read.databaseVersion
        else { throw ContactMergeError.changed }
    }

    func save(_ request: CNSaveRequest) throws {
        try Task.checkCancellation()
        try store.execute(request)
    }
}
