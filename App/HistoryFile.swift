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

/// 拆分后主文件仍是版本 1，只额外保存待核对批次的 UUID。旧格式可读，迁移后不含路径。
private struct HistoryIndex: Codable, Equatable {
    private enum Key: CodingKey { case folderBatch }
    let history: SpaceHistory
    let folderBatch: UUID?

    init(_ original: SpaceHistory) throws {
        var copy = original
        if let log = original.folderLog { try copy.closeFolderLog(log, after: nil) }
        history = copy
        folderBatch = original.folderLog?.start.id
    }

    init(from decoder: Decoder) throws {
        history = try SpaceHistory(from: decoder)
        folderBatch = try decoder.container(keyedBy: Key.self).decodeIfPresent(UUID.self, forKey: .folderBatch)
    }

    func encode(to encoder: Encoder) throws {
        try history.encode(to: encoder)
        var fields = encoder.container(keyedBy: Key.self)
        try fields.encodeIfPresent(folderBatch, forKey: .folderBatch)
    }
}

/// 两类数据都在排除备份的目录。仅匿名历史允许首次解锁后继续后台读写。
struct ProtectedFiles: Sendable {
    var read: @Sendable (URL) throws -> Data = { try Data(contentsOf: $0) }
    var write: @Sendable (Data, URL, Data.WritingOptions) throws -> Void = { try $0.write(to: $1, options: $2) }

    func requireProtection(_ url: URL, sensitive: Bool) throws {
        #if os(iOS)
        let expected: FileProtectionType = sensitive ? .complete : .completeUntilFirstUserAuthentication
        let manager = FileManager.default
        func matches() throws -> Bool {
            let value = try manager.attributesOfItem(atPath: url.path)[.protectionKey]
            return value as? FileProtectionType == expected || value as? String == expected.rawValue
        }
        if try !matches() {
            try manager.setAttributes([.protectionKey: expected], ofItemAtPath: url.path)
            guard try matches() else { throw HistoryProblem.permission }
        }
        #endif
    }

    func store(_ data: Data, at url: URL, sensitive: Bool, atomic: Bool = true) throws {
        var options: Data.WritingOptions = atomic ? .atomic : .withoutOverwriting
        #if os(iOS)
        options.insert(sensitive ? .completeFileProtection : .completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try write(data, url, options)
        try requireProtection(url, sensitive: sensitive)
        guard try read(url) == data else { throw HistoryProblem.changed }
    }
}

struct HistoryFile: HistoryStorage {
    var supportDirectory: URL?
    var backupID: @Sendable () -> UUID = { UUID() }
    var publish: @Sendable (URL, URL) throws -> Void = {
        try FileManager.default.linkItem(at: $0, to: $1)
    }
    var files = ProtectedFiles()

    private func directory() throws -> URL {
        let root = try supportDirectory ?? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false
        )
        return root.appendingPathComponent("SpaceMeasurements", isDirectory: true)
    }

    func prepareDirectory() throws -> URL {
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

    private func index() throws -> HistoryIndex? {
        let folder = try directory()
        let url = folder.appendingPathComponent("history.json")
        let data: Data
        do { data = try files.read(url) }
        catch CocoaError.fileReadNoSuchFile {
            // 备份后进程可能在创建新存档前被回收。只提示，不在载入时写盘。
            if try hasBackup(in: folder) { throw HistoryProblem.needsInitialization }
            return nil
        }
        do { return try JSONDecoder().decode(HistoryIndex.self, from: data) }
        catch SpaceHistory.Failure.unsupportedVersion { throw HistoryProblem.unsupportedVersion }
        catch is DecodingError, is SpaceHistory.Failure {
            throw DamagedHistory(bytes: data, fileNumber: try fileNumber(url))
        }
    }

    private func sidecar() throws -> FolderLog? {
        let url = try directory().appendingPathComponent("folder.json")
        let data: Data
        do { data = try files.read(url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        try files.requireProtection(url, sensitive: true)
        let log = try JSONDecoder().decode(FolderLog.self, from: data)
        var validation = SpaceHistory()
        try validation.restoreFolderLog(log)
        return log
    }

    private func writeIndex(_ history: SpaceHistory) throws {
        let url = try prepareDirectory().appendingPathComponent("history.json")
        try files.store(JSONEncoder().encode(HistoryIndex(history)), at: url, sensitive: false)
    }

    private func writeLog(_ log: FolderLog) throws {
        let url = try prepareDirectory().appendingPathComponent("folder.json")
        try files.store(JSONEncoder().encode(log), at: url, sensitive: true)
        guard try sidecar() == log else { throw HistoryProblem.changed }
    }

    func load() throws -> SpaceHistory? {
        let disk = try index()
        let log = try sidecar()
        guard let disk else {
            guard log == nil else { throw HistoryProblem.missing }
            return nil
        }
        var history = disk.history
        if let legacy = history.folderLog {
            // 进程可能停在两次原子写之间。两份完全相同时才继续拆分，绝不以一份覆盖另一份。
            guard disk.folderBatch == nil, log == nil || log == legacy else { throw HistoryProblem.changed }
            if log == nil { try writeLog(legacy) }
            guard try index() == disk else { throw HistoryProblem.changed }
            try writeIndex(history)
            return history
        }
        // 旧版本在结算后也可能保留完整保护。只有成功读取、解码且确认无内嵌日志才调整。
        let folder = try prepareDirectory()
        try files.requireProtection(folder.appendingPathComponent("history.json"), sensitive: false)
        if let expected = disk.folderBatch {
            guard log?.start.id == expected else { throw HistoryProblem.missing }
        }
        if let log {
            if disk.folderBatch == nil, let record = history.records.first(where: { $0.id == log.start.id }) {
                // 已保存真实结算、尚未清除文件。核对匿名回执相同后才清理，不重复入账。
                guard record.start == log.start, record.files?.states == log.states else { throw HistoryProblem.changed }
                try FileManager.default.removeItem(at: folder.appendingPathComponent("folder.json"))
            } else {
                try history.restoreFolderLog(log)
                if disk.folderBatch == nil { try writeIndex(history) }
            }
        }
        return history
    }

    func save(_ history: SpaceHistory, replacing previous: SpaceHistory) throws {
        if previous.folderLog == history.folderLog {
            // 锁屏时相册回执只对比并更新主文件。不能触碰完整保护的日志，或从内存把路径写回。
            let current = try index() ?? HistoryIndex(SpaceHistory())
            guard current == (try HistoryIndex(previous)) else { throw SpaceHistory.Failure.invalidArchive }
            try writeIndex(history)
            return
        }
        let existing = try load()
        guard (existing ?? SpaceHistory()) == previous else { throw SpaceHistory.Failure.invalidArchive }
        if let log = history.folderLog {
            if existing == nil { try writeIndex(previous) }
            try writeLog(log)
            if previous.folderLog == nil { try writeIndex(history) }
        } else {
            try writeIndex(history)
            try FileManager.default.removeItem(at: directory().appendingPathComponent("folder.json"))
        }
    }

    func backup(_ original: DamagedHistory) throws {
        guard try sidecar() == nil else { throw HistoryProblem.changed }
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
        try files.requireProtection(source, sensitive: true)
        guard !FileManager.default.fileExists(atPath: backup.path) else { throw HistoryProblem.backupFailed }
        do { try FileManager.default.moveItem(at: source, to: backup) }
        catch { throw HistoryProblem.backupFailed }
        guard try fileNumber(backup) == original.fileNumber, try Data(contentsOf: backup) == original.bytes
        else { throw HistoryProblem.changed }
    }

    func initializeAfterBackup() throws {
        guard try sidecar() == nil else { throw HistoryProblem.changed }
        let folder = try prepareDirectory()
        guard try hasBackup(in: folder) else { throw HistoryProblem.changed }
        let temporary = folder.appendingPathComponent("empty-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try files.store(JSONEncoder().encode(SpaceHistory()), at: temporary, sensitive: false, atomic: false)
        // 在同一卷发布已写完的文件。若 history.json 重新出现，硬链接创建会失败。
        try publish(temporary, folder.appendingPathComponent("history.json"))
    }
}
