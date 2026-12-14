import Foundation

public struct SMSRule: Identifiable, Equatable, Codable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable {
        case allowSender, blockSender, keyword, highRisk, gambling, marketing

        public var isPreset: Bool { preset != nil }

        fileprivate var preset: MessageFilter.Reason? {
            switch self {
            case .highRisk: return .highRisk
            case .gambling: return .gambling
            case .marketing: return .marketing
            default: return nil
            }
        }
    }

    public let id: UUID
    public let kind: Kind
    public let value: String
    public var enabled: Bool

    public init?(kind: Kind, value: String = "", enabled: Bool = true) {
        self.id = UUID()
        self.kind = kind
        self.value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        self.enabled = enabled
        guard key != nil else { return nil }
    }

    // 保存和解码都按匹配器的规范化结果去重，黑白名单可同时存在。
    fileprivate var key: String? {
        guard value.utf8.count <= 512 else { return nil }
        switch kind {
        case .allowSender, .blockSender: return MessageFilter.senderKey(value)
        case .keyword: return MessageFilter.keywordKey(value)
        default: return value.isEmpty ? "" : nil
        }
    }

    public func conflicts(with other: SMSRule) -> Bool {
        kind == other.kind && key == other.key
    }
}

/// 本机草稿和共享快照使用同一格式。空列表是明确的“全部放行”。
public struct SMSRules: Codable, Equatable, Sendable {
    private let version: Int
    public let rules: [SMSRule]
    public let scope: String
    private enum Failure: Error { case invalid }

    public init(_ rules: [SMSRule], scope: String) {
        version = 1
        self.rules = rules
        self.scope = scope
    }

    private func validate() throws {
        guard version == 1, rules.count <= 500 else { throw Failure.invalid }
        var ids = Set<UUID>()
        var seen = [SMSRule.Kind: Set<String>]()
        for rule in rules {
            guard ids.insert(rule.id).inserted, let key = rule.key,
                  seen[rule.kind, default: []].insert(key).inserted else { throw Failure.invalid }
        }
    }

    public func encoded() throws -> Data {
        try validate()
        return try JSONEncoder().encode(self)
    }

    public static func decode(_ data: Data) throws -> Self {
        // 包含 JSON 转义的 500 条受限规则也应小于 2 MiB。
        guard data.count <= 2 * 1024 * 1024 else { throw Failure.invalid }
        let snapshot = try JSONDecoder().decode(Self.self, from: data)
        try snapshot.validate()
        return snapshot
    }

    public static func classify(_ data: Data?, scope: String, sender: String?, body: String?) -> MessageFilter.Decision {
        guard !scope.isEmpty, let data, let snapshot = try? decode(data), snapshot.scope == scope else { return .allow }
        let active = snapshot.rules.filter(\.enabled)
        func values(_ kind: SMSRule.Kind) -> [String] { active.filter { $0.kind == kind }.map(\.value) }
        let filter = MessageFilter(allowedSenders: values(.allowSender), blockedSenders: values(.blockSender),
                                   keywords: values(.keyword), enabledPresets: Set(active.compactMap { $0.kind.preset }))
        return filter.classifyIncomingUnknown(sender: sender, body: body)
    }
}

/// 双端分别核对自己的配置、同包另一端的配置，再向系统请求容器。
public struct SMSChannel: Sendable {
    public static let groupKey = "SMSAppGroupIdentifier"
    public let group: String
    public let scope: String
    private let extensionID: String

    public init?(appGroup: String?, extensionGroup: String?, extensionID: String, appURL: URL) {
        guard let group = appGroup, group == extensionGroup, group.split(separator: ".").first == "group",
              Self.validIdentifier(group), Self.validIdentifier(extensionID) else { return nil }
        self.group = group
        self.extensionID = extensionID
        // 覆盖安装可能更换包目录。新安装必须重新发布，不能复用容器里遗留的拦截规则。
        scope = [group, extensionID, appURL.deletingLastPathComponent().lastPathComponent].joined(separator: "/")
    }

    public static func validIdentifier(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count > 1 && parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    public func file(in container: URL) -> URL {
        container.appendingPathComponent(extensionID, isDirectory: true).appendingPathComponent("rules.json")
    }
}
