import CleanerCore
import Foundation

protocol SpaceSampling: Sendable {
    func read() throws -> SpaceSnapshot
}

protocol HistoryStorage: Sendable {
    func load() throws -> SpaceHistory
    func save(_ history: SpaceHistory, replacing previous: SpaceHistory) throws
}

struct HistoryFile: HistoryStorage {
    // 每次启动重新解析沙盒路径。测试可传入独立临时目录。
    var supportDirectory: URL?

    private func directory() throws -> URL {
        let root = try supportDirectory ?? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false
        )
        return root.appendingPathComponent("SpaceMeasurements", isDirectory: true)
    }

    func load() throws -> SpaceHistory {
        let url = try directory().appendingPathComponent("history.json")
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return SpaceHistory()
        }
        return try JSONDecoder().decode(SpaceHistory.self, from: data)
    }

    func save(_ history: SpaceHistory, replacing previous: SpaceHistory) throws {
        // 单进程、单写入者。拒绝覆盖损坏或与本次载入内容不一致的存档。
        guard try load() == previous else { throw SpaceHistory.Failure.invalidArchive }
        var folder = try directory()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(iOS)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        #endif
        try JSONEncoder().encode(history).write(to: folder.appendingPathComponent("history.json"),
                                                options: .atomic)
    }
}

enum MeasurementAction: Sendable {
    case begin(MeasurementSource)
    case finish(PendingMeasurement)
    case abandon(PendingMeasurement)
}

/// 设备读取和存档串行执行，只有原子写入成功才将新状态交还给界面。
actor MeasurementService {
    enum Failure: Error { case unavailable, saveFailed }

    private let meter: any SpaceSampling
    private let storage: any HistoryStorage

    init(meter: any SpaceSampling, storage: any HistoryStorage = HistoryFile()) {
        self.meter = meter
        self.storage = storage
    }

    func load() throws -> SpaceHistory { try storage.load() }

    func read() throws -> SpaceSnapshot {
        do { return try meter.read() }
        catch { throw Failure.unavailable }
    }

    func apply(_ action: MeasurementAction, to history: SpaceHistory) throws -> SpaceHistory {
        var draft = history
        switch action {
        case .begin(let source):
            try draft.begin(source, before: read())
        case .finish(let start):
            try draft.finish(start, after: read())
        case .abandon(let start):
            try draft.abandon(start)
        }
        do { try storage.save(draft, replacing: history) }
        catch { throw Failure.saveFailed }
        return draft
    }
}
