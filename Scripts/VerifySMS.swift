import CleanerCore
import Foundation

/// M-01/02/03：用临时安装目录和真实文件操作模拟重签、容器不可用和发布中断。
@main
struct VerifySMS {
    private static func mustFail<T>(_ work: () throws -> T) {
        do {
            _ = try work()
            fatalError("未拒绝失效的操作")
        } catch {}
    }

    static func main() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        let support = root.appendingPathComponent("local")
        let container = root.appendingPathComponent("shared")
        let app = root.appendingPathComponent("Test.app")
        let plugins = app.appendingPathComponent("PlugIns")
        let plugin = plugins.appendingPathComponent("SMSFilter.appex")
        let plist = plugin.appendingPathComponent("Info.plist")
        let binary = plugin.appendingPathComponent("SMSFilter")
        let group = ["group", "fixture", "test"].joined(separator: ".")
        let key = SMSChannel.groupKey
        let host = "com.example.test"
        let id = host + ".filter"
        let point = "com.apple.identitylookup.message-filter"
        func configure(_ value: String, identifier: String, extensionPoint: String) throws {
            let info: [String: Any] = [
                key: value, "CFBundleIdentifier": identifier, "CFBundleExecutable": "SMSFilter",
                "CFBundlePackageType": "XPC!", "NSExtension": [
                    "NSExtensionPointIdentifier": extensionPoint,
                    "NSExtensionPrincipalClass": "SMSFilter.MessageFilterExtension"
                ]
            ]
            try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0).write(to: plist)
        }
        func installed(_ grant: Bool) -> SMSInstallation? {
            SMSInstallation.detect(appURL: app, info: [key: group, "CFBundleIdentifier": host],
                                   plugins: plugins, support: support, container: {
                precondition($0 == group)
                return grant ? container : nil
            })
        }

        precondition(installed(true) == nil)
        try manager.createDirectory(at: plugin, withIntermediateDirectories: true)
        try configure(group, identifier: id, extensionPoint: point)
        precondition(installed(true) == nil)
        try Data([1]).write(to: binary)
        try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: binary.path)
        precondition(installed(true) == nil)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        try configure(group, identifier: host + "x.filter", extensionPoint: point)
        precondition(installed(true) == nil)
        try configure(group, identifier: id, extensionPoint: "other")
        precondition(installed(true) == nil)
        try configure(group + "2", identifier: id, extensionPoint: point)
        precondition(installed(true)?.hasContainer == false)
        try configure(group, identifier: id, extensionPoint: point)
        guard let offline = installed(false), let online = installed(true),
              let channel = SMSChannel(appGroup: group, extensionGroup: group, extensionID: id, appURL: app),
              let rule = SMSRule(kind: .keyword, value: "fixture") else { fatalError("缺少测试安装") }
        let local = support.appendingPathComponent("SMSFilter/rules.json")
        let shared = channel.file(in: container)
        let first = try offline.load()
        precondition(!offline.hasContainer && online.hasContainer && first.rules.isEmpty)
        let pending = try offline.save([rule], replacing: first)
        precondition(!pending.published && !manager.fileExists(atPath: shared.path))
        mustFail { try online.save([], replacing: first) }
        let saved = try online.save(pending.rules, replacing: pending)
        let checked = try online.load()
        let data = try Data(contentsOf: shared)
        precondition(saved.published && checked.published && checked.rules == [rule])
        precondition(SMSRules.classify(data, scope: channel.scope, sender: nil, body: "fixture") == .junk(.customKeyword))
        try manager.removeItem(at: local)
        mustFail { try online.load() }
        try data.write(to: local)

        var failing = online
        failing.files.write = { bytes, url, options in
            guard url != shared else { throw CocoaError(.fileWriteNoPermission) }
            try bytes.write(to: url, options: options)
        }
        let empty = try failing.save([], replacing: saved)
        precondition(!empty.published && !manager.fileExists(atPath: shared.path))
        let retry = try online.save([], replacing: empty)
        let snapshot = try SMSRules.decode(Data(contentsOf: shared))
        precondition(retry.published && snapshot.rules.isEmpty)
        failing.files.write = { _, _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        mustFail { try failing.save([rule], replacing: retry) }
        let original = try online.load()
        precondition(original.rules.isEmpty && !original.published)
        let corrupt = Data([0])
        try corrupt.write(to: local)
        mustFail { try online.load() }
        mustFail { try online.save([rule], replacing: original) }
        let untouched = try Data(contentsOf: local)
        precondition(untouched == corrupt)
        try data.write(to: local)
        try corrupt.write(to: shared)
        mustFail { try online.save([], replacing: online.load()) }
        let unchanged = try Data(contentsOf: shared)
        precondition(unchanged == corrupt)
        try data.write(to: shared)

        // 读者只能看到完整快照，或撤回旧规则后的短暂缺失。绝不接受半份 JSON。
        let reader = Task.detached {
            for _ in 0..<1000 {
                do {
                    let bytes = try Data(contentsOf: shared)
                    let current = try SMSRules.decode(bytes)
                    precondition(current.scope == channel.scope && (current.rules == [rule] || current.rules.isEmpty))
                } catch CocoaError.fileReadNoSuchFile {
                    continue
                }
            }
        }
        var draft = try online.load()
        for step in 0..<100 {
            draft = try online.save(step.isMultiple(of: 2) ? [] : [rule], replacing: draft)
            precondition(draft.published)
        }
        try await reader.value
        try manager.removeItem(at: plugin)
        precondition(installed(true) == nil)
        let restored = try SMSRules.decode(Data(contentsOf: local))
        precondition(restored.rules == [rule])
        print("M-01/02/03 通过：移除扩展隐藏入口、错配及无容器降级、本机草稿、读回、拒绝覆盖、写入失败、空规则与并发原子读写。")
    }
}
