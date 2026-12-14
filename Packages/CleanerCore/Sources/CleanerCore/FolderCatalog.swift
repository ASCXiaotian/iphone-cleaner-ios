import Foundation

public enum FolderFailure: Error {
    case permission, unsafePath, invalidSelection, changed, contentsChanged, unconfirmed, sizeOverflow
    case coordination, read, deletion, journal, cancelled
}

/// 按原始 UTF-8 组件比较。不能让 URL 的标准化或 Swift 的 Unicode 等价比较合并不同名称。
public enum FolderPath {
    /// 保留原值用于比对和落盘。显示时消除换行、双向控制符和字面转义之间的歧义。
    public static func display(_ path: String) -> String {
        var result = ""
        for scalar in path.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator:
                result += "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
            default:
                if scalar == "\\" { result += "\\" }
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    public static func components(_ path: String) throws -> [String] {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw FolderFailure.unsafePath }
        var parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.last == "" { parts.removeLast() }
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
        else { throw FolderFailure.unsafePath }
        return parts
    }

    public static func relative(_ path: String, to root: String) throws -> [String] {
        let base = try components(root)
        let child = try components(path)
        guard child.count > base.count,
              zip(base, child).allSatisfy({ $0.utf8.elementsEqual($1.utf8) })
        else { throw FolderFailure.unsafePath }
        return Array(child.dropFirst(base.count))
    }

    public static func same(_ a: String, _ b: String) throws -> Bool {
        let first = try components(a)
        let second = try components(b)
        return first.count == second.count && zip(first, second).allSatisfy { $0.utf8.elementsEqual($1.utf8) }
    }
}

/// 只有逐级无链接检查及规范化都通过，平台层才可签发本次扫描的目录身份。
public struct FolderScope: Equatable, Sendable {
    public let path: String
    public let identity: String
    public let revision: UUID
    private let raw: Data

    public init(path: String, resolved: String, identity: String, noLinks: Bool?, revision: UUID) throws {
        try validateIDs([identity])
        guard noLinks == true, try FolderPath.same(path, resolved) else { throw FolderFailure.unsafePath }
        // 选择器与书签解析可能仅在目录的末尾斜杠上不同。
        self.path = path.hasSuffix("/") ? String(path.dropLast()) : path
        self.identity = identity
        self.revision = revision
        raw = Data(self.path.utf8)
    }
}

public struct FolderFile: Equatable, Identifiable, Sendable {
    public enum Location: Sendable { case local, iCloud, placeholder, uncertain }

    public let scope: FolderScope
    public let id: String
    public let path: String
    public let relativePath: String
    public let bytes: UInt64?
    public let modified: Date?
    public let location: Location
    private let raw: Data
    private let parents: [String]
    private let version: String?

    /// parents 从授权根开始，每个目录须提供已证实非链接的稳定身份，缺一不可。
    public init(scope: FolderScope, path: String, resolved: String, parents: [String?],
                regularNonLink: Bool?, identity: String, version: String?,
                bytes: UInt64?, modified: Date?, location: Location) throws {
        let relative = try FolderPath.relative(path, to: scope.path)
        let chain = parents.compactMap { $0 }
        try validateIDs(chain + [identity])
        guard try FolderPath.same(path, resolved), !path.hasSuffix("/"),
              chain.count == parents.count, chain.count == relative.count,
              chain.first == scope.identity, regularNonLink == true else { throw FolderFailure.unsafePath }
        self.scope = scope
        self.path = path
        raw = Data(path.utf8)
        relativePath = relative.joined(separator: "/")
        self.parents = chain
        id = identity
        self.version = version
        self.bytes = bytes
        self.modified = modified
        self.location = location
    }

    public var eligible: Bool {
        (location == .local || location == .iCloud) && bytes != nil &&
        modified?.timeIntervalSinceReferenceDate.isFinite == true &&
        version?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    public func verify(_ fresh: FolderFile) throws {
        guard eligible, self == fresh else { throw FolderFailure.changed }
    }
}

/// 读前与读后必须指向同一普通文件和版本。失败或不完整的读不能产生摘要。
public struct FolderDigest: Equatable, Sendable {
    fileprivate let file: FolderFile
    fileprivate let sha256: Data

    public init(before: FolderFile, after: FolderFile, bytesRead: UInt64, sha256: Data) throws {
        try before.verify(after)
        guard before.bytes == bytesRead, sha256.count == 32 else { throw FolderFailure.read }
        file = before
        self.sha256 = sha256
    }
}

public struct FolderCatalog: Equatable, Sendable {
    public let scope: FolderScope
    public let files: [FolderFile]
    public let duplicates: [[FolderFile]]
    private let hashes: [String: Data]

    public static func requiringHash(_ files: [FolderFile]) -> [FolderFile] {
        let local = files.filter(\.eligible)
        let sizes = Dictionary(grouping: local, by: \.bytes)
        let repeated = Set(sizes.filter { $0.value.count > 1 }.keys)
        return local.filter { repeated.contains($0.bytes) }
    }

    public init(scope: FolderScope, files: [FolderFile], digests: [FolderDigest]) throws {
        try validateIDs(files.map(\.id))
        try validateIDs(digests.map(\.file.id))
        guard files.allSatisfy({ $0.scope == scope }), Set(files.map(\.path)).count == files.count
        else { throw FolderFailure.changed }

        let ordered = files.sorted {
            if $0.bytes != $1.bytes { return ($0.bytes ?? 0) > ($1.bytes ?? 0) || $1.bytes == nil }
            return $0.path.utf8.lexicographicallyPrecedes($1.path.utf8)
        }
        let byID = Dictionary(uniqueKeysWithValues: digests.map { ($0.file.id, $0) })
        let hashed = ordered.filter { byID[$0.id]?.file == $0 }
        let values = byID.mapValues(\.sha256)
        // 同一字节数内再按完整摘要分组，按列表首项排序，避免字典迭代顺序影响确认。
        let groups = Dictionary(grouping: hashed, by: \.bytes).values.flatMap { bucket in
            Dictionary(grouping: bucket) { values[$0.id] }.values.filter { $0.count > 1 }
        }
        self.scope = scope
        self.files = ordered
        self.hashes = values
        duplicates = groups.sorted { $0[0].path < $1[0].path }
    }
}

public struct FolderPlan: Equatable, Sendable {
    public static let initialSelection: Set<String> = []
    public let catalog: FolderCatalog
    public let selected: [FolderFile]
    public let fullGroups: [[FolderFile]]
    public let bytes: UInt64
    public let recent: Int
    public let reference: Date

    public var needsBatchConfirmation: Bool { selected.count >= 20 || bytes >= 500_000_000 }

    public init(catalog: FolderCatalog, ids: [String], reference: Date) throws {
        try validateIDs(ids)
        let chosen = Set(ids)
        let targets = catalog.files.filter { chosen.contains($0.id) }
        guard reference.timeIntervalSinceReferenceDate.isFinite,
              (1...DeletionReview.batchLimit).contains(ids.count), targets.count == ids.count
        else { throw FolderFailure.invalidSelection }
        var sum: UInt64 = 0
        for target in targets {
            guard target.eligible, let size = target.bytes else { throw FolderFailure.invalidSelection }
            let (total, overflow) = sum.addingReportingOverflow(size)
            guard !overflow else { throw FolderFailure.sizeOverflow }
            sum = total
        }
        self.catalog = catalog
        self.reference = reference
        selected = targets
        bytes = sum
        recent = targets.compactMap(\.modified).filter { (0...604_800).contains(reference.timeIntervalSince($0)) }.count
        fullGroups = catalog.duplicates.filter { $0.allSatisfy { chosen.contains($0.id) } }
    }

    public func check(against fresh: FolderCatalog, ids: [String], approvedGroups: Set<String>,
                      batchConfirmed: Bool) throws {
        // 先区分授权变化与目录内容变化。被选文件消失时重建计划也会失败。
        guard fresh.scope == catalog.scope else { throw FolderFailure.changed }
        guard fresh == catalog else { throw FolderFailure.contentsChanged }
        guard try self == FolderPlan(catalog: fresh, ids: ids, reference: reference)
        else { throw FolderFailure.changed }
        guard approvedGroups == Set(fullGroups.map { $0[0].id }), !needsBatchConfirmation || batchConfirmed
        else { throw FolderFailure.unconfirmed }
    }
}
