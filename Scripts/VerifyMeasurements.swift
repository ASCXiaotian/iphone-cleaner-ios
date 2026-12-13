import CleanerCore
import Foundation

private struct Meter: SpaceSampling {
    let sample: SpaceSnapshot?

    func read() throws -> SpaceSnapshot {
        guard let sample else { throw SpaceHistory.Failure.invalidSample }
        return sample
    }
}

private struct ReadOnly: HistoryStorage {
    let saved: SpaceHistory
    func load() throws -> SpaceHistory { saved }
    func save(_ history: SpaceHistory, replacing previous: SpaceHistory) throws {
        throw CocoaError(.fileWriteNoPermission)
    }
}

/// I-07 / GEN-05/07：在独立目录运行实际存档代码，不代替真机覆盖安装。
@main
struct VerifyMeasurements {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = HistoryFile(supportDirectory: root)
        let before = Meter(sample: SpaceSnapshot(totalBytes: 100, availableBytes: 70,
                                                 capturedAt: Date(timeIntervalSince1970: 1)))
        let after = Meter(sample: SpaceSnapshot(totalBytes: 100, availableBytes: 50,
                                                capturedAt: Date(timeIntervalSince1970: 2)))
        let service = MeasurementService(meter: before, storage: file)
        let empty = try await service.load()
        precondition(empty == SpaceHistory())
        let begun = try await service.apply(.begin(.wechat), to: empty)
        guard let start = begun.pending else { fatalError("缺少前快照") }

        let restarted = MeasurementService(meter: after, storage: HistoryFile(supportDirectory: root))
        let restored = try await restarted.load()
        precondition(restored == begun && restored.records.isEmpty)
        let failing = MeasurementService(meter: Meter(sample: nil), storage: file)
        do {
            _ = try await failing.apply(.finish(start), to: restored)
            fatalError("读取失败却完成测量")
        } catch MeasurementService.Failure.unavailable {}
        let readOnly = MeasurementService(meter: after, storage: ReadOnly(saved: restored))
        do {
            _ = try await readOnly.apply(.finish(start), to: restored)
            fatalError("保存失败却完成测量")
        } catch MeasurementService.Failure.saveFailed {}

        let done = try await restarted.apply(.finish(start), to: restored)
        precondition(done.records.count == 1 && done.records.first?.change == -20 && done.pending == nil)
        do {
            _ = try await restarted.apply(.finish(start), to: restored)
            fatalError("旧快照重复写入")
        } catch MeasurementService.Failure.saveFailed {}
        let again = try await service.load()
        precondition(again == done && again.records.first?.start.source == .wechat)
        let another = try await restarted.apply(.begin(.qq), to: again)
        guard let qq = another.pending else { fatalError("缺少待放弃的快照") }
        let abandoned = try await restarted.apply(.abandon(qq), to: another)
        let reopened = try file.load()
        precondition(abandoned == done && reopened == done)

        let path = root.appendingPathComponent("SpaceMeasurements/history.json")
        let corrupt = Data("{".utf8)
        try corrupt.write(to: path)
        do {
            _ = try file.load()
            fatalError("损坏文件被当作空存档")
        } catch is DecodingError {}
        do {
            _ = try await restarted.apply(.begin(.qq), to: done)
            fatalError("不应覆盖损坏文件")
        } catch MeasurementService.Failure.saveFailed {}
        let bytes = try Data(contentsOf: path)
        precondition(bytes == corrupt)
        try FileManager.default.removeItem(at: path)
        do {
            try file.save(empty, replacing: done)
            fatalError("丢失存档时不应覆盖")
        } catch SpaceHistory.Failure.invalidArchive {}
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        do {
            _ = try file.load()
            fatalError("读取失败被当作空历史")
        } catch is CocoaError {}
        print("App Swift 语法解析通过。测量适配器临时目录验证通过，含重启、取消、重复、损坏、丢失及读写失败。")
    }
}
