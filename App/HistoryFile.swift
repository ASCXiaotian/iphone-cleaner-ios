import CleanerCore
import Foundation

protocol HistoryStorage: Sendable {
    func load() throws -> SpaceHistory?
    func save(_ history: SpaceHistory, replacing previous: SpaceHistory) throws
    func backup(_ original: DamagedHistory) throws
    func initializeAfterBackup() throws
}

// 只在存档适配器与 actor 之间传递，界面只接收一次性确认编号。
struct DamagedHistory: Error, Equatable {
    fileprivate let bytes: Data
    fileprivate let fileNumber: UInt64
}

struct HistoryFile: HistoryStorage {
    var supportDirectory: URL?
    var backupID: @Sendable () -> UUID = { UUID() }
    var publish: @Sendable (URL, URL) throws -> Void = {
        try FileManager.default.linkItem(at: $0, to: $1)
    }

    private func directory() throws -> URL {
        let root = try supportDirectory ?? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false
        )
        return root.appendingPathComponent("SpaceMeasurements", isDirectory: true)
    }

    private func prepareDirectory() throws -> URL {
        var folder = try directory()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(iOS)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        #endif
        return folder
    }

    private func fileNumber(_ url: URL) throws -> UInt64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let number = attributes[.systemFileNumber] as? NSNumber
        else { throw HistoryProblem.unreadable }
        return number.uint64Value
    }

    private func hasBackup(in folder: URL) throws -> Bool {
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: folder.path) }
        catch CocoaError.fileReadNoSuchFile { return false }
        let prefix = "history.corrupt-"
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(".json") {
            guard UUID(uuidString: String(name.dropFirst(prefix.count).dropLast(5))) != nil else { continue }
            _ = try fileNumber(folder.appendingPathComponent(name))
            return true
        }
        return false
    }

    func load() throws -> SpaceHistory? {
        let folder = try directory()
        let url = folder.appendingPathComponent("history.json")
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile {
            // 备份后进程可能在创建新存档前被回收。只提示，不在载入时写盘。
            if try hasBackup(in: folder) { throw HistoryProblem.needsInitialization }
            return nil
        }
        do { return try JSONDecoder().decode(SpaceHistory.self, from: data) }
        catch SpaceHistory.Failure.unsupportedVersion { throw HistoryProblem.unsupportedVersion }
        catch is DecodingError, is SpaceHistory.Failure {
            throw DamagedHistory(bytes: data, fileNumber: try fileNumber(url))
        }
    }

    func save(_ history: SpaceHistory, replacing previous: SpaceHistory) throws {
        guard try (load() ?? SpaceHistory()) == previous else { throw SpaceHistory.Failure.invalidArchive }
        let url = try prepareDirectory().appendingPathComponent("history.json")
        var options: Data.WritingOptions = .atomic
        #if os(iOS)
        // 包括中断后其他入口重写同一存档的情况。目录已排除系统备份。
        if history.folderLog != nil { options.insert(.completeFileProtection) }
        #endif
        try JSONEncoder().encode(history).write(to: url, options: options)
    }

    func backup(_ original: DamagedHistory) throws {
        let folder = try prepareDirectory()
        let source = folder.appendingPathComponent("history.json")
        let backup = folder.appendingPathComponent("history.corrupt-\(backupID().uuidString).json")
        do {
            _ = try load()
            throw HistoryProblem.changed
        } catch let current as DamagedHistory {
            guard current == original else { throw HistoryProblem.changed }
        }
        // 同目录改名。moveItem 在目标已存在时失败，不替换已有备份。
        guard !FileManager.default.fileExists(atPath: backup.path) else { throw HistoryProblem.backupFailed }
        do { try FileManager.default.moveItem(at: source, to: backup) }
        catch { throw HistoryProblem.backupFailed }
        guard try fileNumber(backup) == original.fileNumber, try Data(contentsOf: backup) == original.bytes
        else { throw HistoryProblem.changed }
    }

    func initializeAfterBackup() throws {
        let folder = try prepareDirectory()
        guard try hasBackup(in: folder) else { throw HistoryProblem.changed }
        let temporary = folder.appendingPathComponent("empty-\(UUID().uuidString).tmp")
        try JSONEncoder().encode(SpaceHistory()).write(to: temporary, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: temporary) }
        // 在同一卷发布已写完的文件。若 history.json 重新出现，硬链接创建会失败。
        try publish(temporary, folder.appendingPathComponent("history.json"))
    }
}
