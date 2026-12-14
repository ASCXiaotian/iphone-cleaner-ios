import CleanerCore
import Contacts
import CryptoKit
import Foundation

/// CN 对象只在一次同步操作中使用。穷举可读写的公开属性，不从展示文本重建复合字段。
enum ContactCodec {
    typealias Field = ContactCard.Field
    typealias Value = ContactCard.Value

    private static var strings: [(Field, String, ReferenceWritableKeyPath<CNMutableContact, String>)] { [
        (.name, CNContactGivenNameKey, \.givenName),
        (.familyName, CNContactFamilyNameKey, \.familyName),
        (.middleName, CNContactMiddleNameKey, \.middleName),
        (.namePrefix, CNContactNamePrefixKey, \.namePrefix),
        (.nameSuffix, CNContactNameSuffixKey, \.nameSuffix),
        (.previousFamilyName, CNContactPreviousFamilyNameKey, \.previousFamilyName),
        (.nickname, CNContactNicknameKey, \.nickname),
        (.phoneticGivenName, CNContactPhoneticGivenNameKey, \.phoneticGivenName),
        (.phoneticMiddleName, CNContactPhoneticMiddleNameKey, \.phoneticMiddleName),
        (.phoneticFamilyName, CNContactPhoneticFamilyNameKey, \.phoneticFamilyName),
        (.phoneticOrganizationName, CNContactPhoneticOrganizationNameKey, \.phoneticOrganizationName),
        (.organization, CNContactOrganizationNameKey, \.organizationName),
        (.department, CNContactDepartmentNameKey, \.departmentName),
        (.jobTitle, CNContactJobTitleKey, \.jobTitle)
    ] }

    static var keys: [CNKeyDescriptor] { (strings.map { $0.1 } + [
        CNContactIdentifierKey, CNContactTypeKey, CNContactBirthdayKey, CNContactNonGregorianBirthdayKey,
        CNContactImageDataKey, CNContactImageDataAvailableKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey,
        CNContactPostalAddressesKey, CNContactUrlAddressesKey, CNContactDatesKey, CNContactRelationsKey,
        CNContactSocialProfilesKey, CNContactInstantMessageAddressesKey
    ]).map { $0 as NSString } }

    private static func json<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private static func hash(_ data: Data) -> String {
        Data(SHA256.hash(data: data)).base64EncodedString()
    }

    static func version(_ card: ContactCard) throws -> String {
        let single = Field.allCases.map { [$0.rawValue, card.fields[$0]] }
        let values = try card.values.map { try json([$0.kind.rawValue, $0.label, $0.value]) }.sorted()
        return try hash(Data(json([json(single), json(values)]).utf8))
    }

    /// 同一组映射用于创建脱离数据库的 vCard、核验所有字段和追加带原标签的值。
    private struct Labeled {
        let value: Value
        let append: (CNMutableContact) -> Void
    }

    private static func labeled(_ c: CNMutableContact) throws -> [Labeled] {
        var result: [Labeled] = []
        func collect<T: NSCopying & NSSecureCoding>(
            _ kind: Value.Kind, _ path: ReferenceWritableKeyPath<CNMutableContact, [CNLabeledValue<T>]>,
            _ encode: (T) throws -> String
        ) rethrows {
            for entry in c[keyPath: path] {
                let value = Value(kind, label: entry.label, value: try encode(entry.value))
                result.append(Labeled(value: value) { target in
                    target[keyPath: path].append(CNLabeledValue(label: entry.label, value: entry.value))
                })
            }
        }
        collect(.phone, \.phoneNumbers) { $0.stringValue }
        collect(.email, \.emailAddresses) { $0 as String }
        collect(.url, \.urlAddresses) { $0 as String }
        collect(.relation, \.contactRelations) { $0.name }
        try collect(.date, \.dates) { try json($0 as DateComponents) }
        try collect(.address, \.postalAddresses) {
            try json([$0.street, $0.subLocality, $0.city, $0.subAdministrativeArea,
                      $0.state, $0.postalCode, $0.country, $0.isoCountryCode])
        }
        try collect(.socialProfile, \.socialProfiles) {
            try json([$0.service, $0.username, $0.userIdentifier, $0.urlString])
        }
        try collect(.instantMessage, \.instantMessageAddresses) { try json([$0.service, $0.username]) }
        return result
    }

    static func project(_ c: CNMutableContact, id: String, container: String) throws -> ContactCard {
        guard c.areKeysAvailable(keys), !c.imageDataAvailable || c.imageData != nil
        else { throw ContactMergeError.incompleteFields }
        var fields: [Field: String] = [.contactType: String(c.contactType.rawValue)]
        for (key, _, path) in strings where !c[keyPath: path].isEmpty { fields[key] = c[keyPath: path] }
        fields[.birthday] = try c.birthday.map(json)
        fields[.nonGregorianBirthday] = try c.nonGregorianBirthday.map(json)
        fields[.image] = c.imageData.map(hash)
        return try ContactCard(id: id, containerID: container, fields: fields, values: labeled(c).map(\.value))
    }

    /// 不把不透明的 vCard 描述符交给数据库。仅对白名单字段填充的全新对象检查描述符并序列化，
    /// 不把按部分键取回的数据库对象直接交给序列化器。系统若无法满足描述符，停止导出。
    static func serialize(_ raw: CNMutableContact) throws -> Data {
        guard raw.areKeysAvailable(keys) else { throw ContactMergeError.incompleteFields }
        let copy = CNMutableContact()
        for (_, _, path) in strings { copy[keyPath: path] = raw[keyPath: path] }
        copy.contactType = raw.contactType
        copy.birthday = raw.birthday
        copy.nonGregorianBirthday = raw.nonGregorianBirthday
        copy.imageData = raw.imageData
        for item in try labeled(raw) { item.append(copy) }
        let descriptor = CNContactVCardSerialization.descriptorForRequiredKeys()
        guard copy.areKeysAvailable([descriptor]) else { throw ContactMergeError.incompleteFields }
        return try CNContactVCardSerialization.data(with: [copy])
    }

    static func decode(_ bytes: Data, id: String, container: String) throws -> ContactCard {
        let parsed = try CNContactVCardSerialization.contacts(with: bytes)
        guard parsed.count == 1, let c = parsed.first?.mutableCopy() as? CNMutableContact
        else { throw ContactMergeError.invalidBackup }
        return try project(c, id: id, container: container)
    }

    /// 从最新原始目标的可变副本出发。只改计划内的字段，已有多值对象、标签和 ID 保持原样。
    static func prepare(_ plan: ContactMergePlan, originals: [String: CNMutableContact]) throws -> CNSaveRequest {
        let result = plan.mergedTarget
        let old = plan.preview.target.card
        guard let c = originals[result.id], c.identifier == old.id,
              try project(c, id: old.id, container: old.containerID) == old
        else { throw ContactMergeError.changed }
        let sources = try plan.preview.sources.map { source -> (ContactCard, CNMutableContact) in
            guard let raw = originals[source.card.id], raw.identifier == source.card.id,
                  try project(raw, id: source.card.id, container: source.card.containerID) == source.card
            else { throw ContactMergeError.changed }
            return (source.card, raw)
        }
        for (field, value) in result.fields where value != old.fields[field] {
            guard let source = sources.first(where: { $0.0.fields[field] == value })?.1
            else { throw ContactMergeError.incompleteFields }
            switch field {
            case .birthday: c.birthday = source.birthday
            case .nonGregorianBirthday: c.nonGregorianBirthday = source.nonGregorianBirthday
            case .image: c.imageData = source.imageData
            case .contactType: c.contactType = source.contactType
            default:
                guard let path = strings.first(where: { $0.0 == field })?.2 else { throw ContactMergeError.incompleteFields }
                c[keyPath: path] = source[keyPath: path]
            }
        }
        let pool = try sources.flatMap { try labeled($0.1) }
        for value in result.values.dropFirst(old.values.count) {
            guard let item = pool.first(where: { $0.value == value }) else { throw ContactMergeError.incompleteFields }
            item.append(c)
        }
        guard try project(c, id: c.identifier, container: old.containerID) == result
        else { throw ContactMergeError.incompleteFields }
        let request = CNSaveRequest()
        request.update(c)
        return request
    }
}
