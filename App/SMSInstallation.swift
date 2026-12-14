import CleanerCore
import Foundation

struct SMSDraft {
    fileprivate let local: Data?
    let rules: [SMSRule]
    let published: Bool
    var hasSavedRules: Bool { local != nil }
}

struct SMSInstallation {
    private let local: URL?
    private let shared: URL?
    private let scope: String
    var hasContainer: Bool { shared != nil }
    var files = ProtectedFiles()

    #if os(iOS)
    static let current = detect(
        appURL: Bundle.main.bundleURL, info: Bundle.main.infoDictionary,
        plugins: Bundle.main.builtInPlugInsURL,
        support: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
        container: { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
    )
    #endif

    // 只认安装包内的可执行扩展，不读取偏好设置，不加载扩展代码。
    static func detect(appURL: URL, info: [String: Any]?, plugins: URL?, support: URL?,
                       container: (String) -> URL?) -> Self? {
        let manager = FileManager.default
        guard let plugins, let appID = info?["CFBundleIdentifier"] as? String,
              SMSChannel.validIdentifier(appID),
              let items = try? manager.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil)
        else { return nil }
        for plugin in items where plugin.pathExtension == "appex" {
            let binary = plugin.appendingPathComponent("SMSFilter")
            guard let data = try? Data(contentsOf: plugin.appendingPathComponent("Info.plist")),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let id = plist["CFBundleIdentifier"] as? String, id.hasPrefix(appID + "."),
                  SMSChannel.validIdentifier(id), plist["CFBundlePackageType"] as? String == "XPC!",
                  let ext = plist["NSExtension"] as? [String: Any],
                  ext["NSExtensionPointIdentifier"] as? String == "com.apple.identitylookup.message-filter",
                  ext["NSExtensionPrincipalClass"] as? String == "SMSFilter.MessageFilterExtension",
                  plist["CFBundleExecutable"] as? String == "SMSFilter",
                  let attributes = try? manager.attributesOfItem(atPath: binary.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let mode = attributes[.posixPermissions] as? NSNumber, mode.intValue & 0o111 != 0,
                  let size = attributes[.size] as? NSNumber, size.intValue > 0
            else { continue }

            let key = SMSChannel.groupKey
            let channel = SMSChannel(appGroup: info?[key] as? String, extensionGroup: plist[key] as? String,
                                     extensionID: id, appURL: appURL)
            let shared = channel.flatMap { channel in container(channel.group).map(channel.file(in:)) }
            return Self(local: support?.appendingPathComponent("SMSFilter/rules.json"),
                        shared: shared, scope: channel?.scope ?? "")
        }
        return nil
    }

    private func read(_ url: URL) throws -> Data? {
        do {
            return try files.read(url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    func load() throws -> SMSDraft {
        guard let local else { throw CocoaError(.fileNoSuchFile) }
        guard let data = try read(local) else {
            if let shared, let existing = try read(shared), try SMSRules.decode(existing).scope == scope {
                throw HistoryProblem.changed
            }
            return SMSDraft(local: nil, rules: [], published: false)
        }
        let snapshot = try SMSRules.decode(data)
        let published = snapshot.scope == scope && shared.flatMap { try? files.read($0) } == data
        return SMSDraft(local: data, rules: snapshot.rules, published: published)
    }

    private func write(_ data: Data, to url: URL, sensitive: Bool) throws {
        var directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        #endif
        try files.store(data, at: url, sensitive: sensitive)
    }

    /// 唯一写入者为主 App。先撤回旧快照，避免本机已停用、发布中断后仍拦截。
    func save(_ rules: [SMSRule], replacing previous: SMSDraft) throws -> SMSDraft {
        guard let local, try read(local) == previous.local else { throw HistoryProblem.changed }
        let data = try SMSRules(rules, scope: scope).encoded()
        if let shared, let existing = try read(shared) {
            let old = try SMSRules.decode(existing)
            guard old.scope != scope || existing == previous.local else { throw HistoryProblem.changed }
            try FileManager.default.removeItem(at: shared)
        }
        try write(data, to: local, sensitive: true)
        var published = false
        if let shared {
            do {
                // 锁屏收信也需可读；设备重启后首次解锁前安全放行。
                try write(data, to: shared, sensitive: false)
                published = true
            } catch {
                // 本机草稿仍然有效，但不能报告共享成功。
            }
        }
        return SMSDraft(local: data, rules: rules, published: published)
    }
}
