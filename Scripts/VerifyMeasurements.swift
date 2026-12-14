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
    func load() throws -> SpaceHistory? { throw CocoaError(.fileReadNoPermission) }
    func save(_ history: SpaceHistory, replacing previous: SpaceHistory) throws {
        throw CocoaError(.fileWriteNoPermission)
    }
    func backup(_ original: DamagedHistory) throws { fatalError("无权读取时不能备份") }
    func initializeAfterBackup() throws { fatalError("无权读取时不能初始化") }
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
        let readOnly = MeasurementService(meter: after, storage: ReadOnly())
        do {
            _ = try await readOnly.load()
            fatalError("读取权限错误被误判")
        } catch HistoryProblem.permission {}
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

        // 使用真实 perform 返回值，模拟完成前已切换到另一份向导。
        let invalid = await service.perform(.begin(.wechat), to: done, current: after.sample)
        precondition(invalid.history == done && invalid.current == before.sample)
        precondition(invalid.feedback?.isError == true && invalid.feedback?.visible(in: .wechat) == true)
        precondition(invalid.feedback?.visible(in: .qq) == false && invalid.feedback?.visible(in: .overview) == false)
        let noSpace = await readOnly.perform(.begin(.overview), to: empty, current: before.sample)
        precondition(noSpace.current == after.sample && noSpace.history == nil)
        precondition(noSpace.feedback?.visible(in: .overview) == true && noSpace.feedback?.visible(in: .qq) == false)
        let noSample = await failing.perform(.begin(.qq), to: empty, current: before.sample)
        precondition(noSample.current == nil && noSample.feedback?.visible(in: .qq) == true)
        let other = Meter(sample: SpaceSnapshot(totalBytes: 110, availableBytes: 55,
                                                capturedAt: Date(timeIntervalSince1970: 3)))
        let changed = await MeasurementService(meter: other, storage: file)
            .perform(.finish(start), to: restored, current: before.sample)
        precondition(changed.current == other.sample && changed.history == restored)
        precondition(changed.feedback?.isError == true && changed.feedback?.visible(in: .wechat) == true)

        let path = root.appendingPathComponent("SpaceMeasurements/history.json")
        let corrupt = Data("{".utf8)
        try corrupt.write(to: path)
        do {
            _ = try file.load()
            fatalError("损坏文件被当作空存档")
        } catch is DamagedHistory {}
        do {
            _ = try await restarted.apply(.begin(.qq), to: done)
            fatalError("不应覆盖损坏文件")
        } catch MeasurementService.Failure.saveFailed {}
        let bytes = try Data(contentsOf: path)
        precondition(bytes == corrupt)
        try FileManager.default.removeItem(at: path)
        do {
            _ = try await restarted.load()
            fatalError("已知存档丢失不应重置")
        } catch HistoryProblem.missing {}
        do {
            try file.save(empty, replacing: done)
            fatalError("丢失存档时不应覆盖")
        } catch SpaceHistory.Failure.invalidArchive {}
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        do {
            _ = try await restarted.load()
            fatalError("读取失败被当作空历史")
        } catch HistoryProblem.unreadable {}
        try FileManager.default.removeItem(at: path)
        try await verifyRecovery(root: root, path: path, before: before, after: after)
        try await verifyPhotos(root: root.appendingPathComponent("photos"), before: before, after: after)
        await verifyOnce()
        try verifyConversions(root: root.appendingPathComponent("conversions"))
        print("App Swift 语法解析通过。测量适配器临时目录验证通过，含重启、取消、重复、损坏、丢失及读写失败。")
    }

    @MainActor
    private static func verifyConversions(root: URL) throws {
        let manager = FileManager.default
        let files = ConversionFiles(support: root, temporary: root)
        precondition(files.recover() == nil)
        var log = ConversionLog(id: UUID(), original: "asset-A", live: false)
        let path = try files.begin(log)
        try Data([1]).write(to: path)
        let other = path.deletingLastPathComponent().appendingPathComponent("other.mov")
        try Data([2]).write(to: other)
        let still = ConversionLog(id: UUID(), original: "asset-B", live: true)
        do {
            _ = try files.begin(still)
            fatalError("VC-01 不能覆盖活跃任务")
        } catch SpaceHistory.Failure.alreadyStarted {}
        precondition(files.recover() == nil && manager.fileExists(atPath: path.path))
        precondition(files.finish(still).0 == .complete && manager.fileExists(atPath: path.path))
        // 模拟进程消失，再用新实例启动。不访问相册，不恢复执行。
        let restarted = ConversionFiles(support: root, temporary: root)
        precondition(restarted.recover() == log.notice + "不会自动重试。")
        precondition(!manager.fileExists(atPath: path.path) && manager.fileExists(atPath: other.path))
        do {
            _ = try restarted.begin(still)
            fatalError("不应覆盖未核对的恢复日志")
        } catch SpaceHistory.Failure.alreadyStarted {}
        try restarted.acknowledge()
        for (stage, needle): (ConversionLog.Stage, String) in [
            (.writing, "写入回执未知"), (.saved, "副本已在相册，原件还在"),
            (.removing, "移入原件的回执未知"), (.moved, "原件已移入")
        ] {
            let instance = ConversionFiles(support: root, temporary: root)
            precondition(instance.recover() == nil)
            log.stage = .exporting
            _ = try instance.begin(log)
            log.stage = stage
            log.copy = stage == .writing ? nil : "new-placeholder"
            try instance.save(log)
            let next = ConversionFiles(support: root, temporary: root)
            precondition(next.recover()?.contains(needle) == true)
            try next.acknowledge()
        }
        let jpg = try restarted.begin(still)
        precondition(jpg.pathExtension == "jpg")
        try Data([3]).write(to: jpg)
        try manager.removeItem(at: jpg)
        precondition(restarted.finish(still).0 == .complete)
        _ = try restarted.begin(still)
        try manager.createSymbolicLink(at: jpg, withDestinationURL: other)
        guard case .failed = restarted.finish(still).0 else { fatalError("VC-03 清扫不得跟随链接") }
        precondition(manager.fileExists(atPath: other.path))
        let unusable = ConversionFiles(support: other, temporary: root)
        _ = unusable.recover()
        do {
            _ = try unusable.begin(still)
            fatalError("日志不可写却允许导出")
        } catch {}
        print("GEN-05 / VC-01 / VC-03 转换日志重启、无回执、清扫隔离、移动后缺文件与落盘失败验证通过。")
    }

    private static func verifyOnce() async {
        let early = await OnceRequest<Int>().run { finish in
            finish(1)
            finish(2)
            return { fatalError("正常完成不应取消") }
        }
        precondition(early == 1)
        let late = await OnceRequest<Int>().run(timeout: 0.01) { finish in
            return { finish(2) }
        }
        precondition(late == nil)
        let cancelled = Task {
            await OnceRequest<Int>().run { finish in
                return { finish(3) }
            }
        }
        cancelled.cancel()
        let value = await cancelled.value
        precondition(value == nil)
        print("离线请求验证通过，含同步多次回调、超时、任务取消及迟到的结果。")
    }

    private static func verifyPhotos(root: URL, before: Meter, after: Meter) async throws {
        let file = HistoryFile(supportDirectory: root)
        let service = MeasurementService(meter: before, storage: file)
        let end = MeasurementService(meter: after, storage: file)
        let failing = MeasurementService(meter: Meter(sample: nil), storage: file)
        let readOnly = MeasurementService(meter: after, storage: ReadOnly())
        let estimate = try PhotoEstimate([MediaItem(id: "private", location: .unknown)])
        var current = try await service.apply(.begin(.wechat), to: SpaceHistory())
        let pending = current.pending
        do {
            _ = try await readOnly.preparePhoto(UUID(), source: .screenshots, estimate: estimate,
                                               targets: ["hash"], in: current)
            fatalError("预写失败应阻止提交")
        } catch CocoaError.fileWriteNoPermission {}
        for status: PhotoLog.Status in [.cancelled, .failed, .moved] {
            let id = UUID()
            current = try await service.preparePhoto(id, source: .screenshots, estimate: estimate,
                                                     targets: ["hash"], in: current)
            let restarted = try await end.load()
            precondition(restarted == current && restarted.photoLog?.requiresAttention == true)
            do {
                _ = try await readOnly.settlePhoto(id, status: status, in: current)
                fatalError("结果保存失败不应报告成功")
            } catch MeasurementService.Failure.saveFailed {}
            current = try await end.settlePhoto(id, status: status, in: current)
            precondition(current.records.count == (status == .moved ? 1 : 0) && current.pending == pending)
            do {
                _ = try await end.settlePhoto(id, status: status, in: restarted)
                fatalError("重复回调不应覆盖记录")
            } catch MeasurementService.Failure.saveFailed {}
        }
        precondition(current.records.first?.change == -20)
        let id = UUID()
        current = try await end.preparePhoto(id, source: .largeVideos, estimate: estimate,
                                             targets: ["hash"], in: current)
        let doubleFailure = MeasurementService(meter: Meter(sample: nil), storage: ReadOnly())
        do {
            _ = try await doubleFailure.settlePhoto(id, status: .moved, in: current)
            fatalError("后测与保存同时失败必须分别提示")
        } catch MeasurementService.Failure.missingSampleAndSaveFailed {}
        let missing = try await failing.settlePhoto(id, status: .moved, in: current)
        guard let log = missing.photoLog, log.status == .moved else { fatalError("后测失败丢失结果") }
        let closed = try await end.acknowledge(log, in: missing)
        precondition(closed.pending == pending && closed.photoLog == nil && closed.records.count == 1)
        print("GEN-05/07 相册实际存档验证通过，含中断、拒绝、落盘失败、后测失败、并存向导和重复回调。")
    }

    private static func confirmation(_ service: MeasurementService) async throws -> UUID {
        do {
            _ = try await service.load()
            fatalError("应识别为损坏")
        } catch HistoryProblem.corrupt(let token) { return token }
    }

    private static func verifyRecovery(root: URL, path: URL, before: Meter, after: Meter) async throws {
        let folder = path.deletingLastPathComponent()
        let file = HistoryFile(supportDirectory: root)
        let service = MeasurementService(meter: before, storage: file)
        let future = Data(#"{"version":9}"#.utf8)
        try future.write(to: path)
        do {
            _ = try await service.load()
            fatalError("不能重置未支持的版本")
        } catch HistoryProblem.unsupportedVersion {}
        try checkBytes(future, at: path)
        let corrupt = Data([0x7b, 0x0a, 0xff, 0x00])
        try corrupt.write(to: path)
        let canceled = try await confirmation(service)
        let stale = try await confirmation(service) // 与取消、刷新相同，重新载入使旧确认失效
        do {
            _ = try await service.recover(confirmed: canceled)
            fatalError("取消后确认仍有效")
        } catch HistoryProblem.changed {}
        try checkBytes(corrupt, at: path)
        let unchanged = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        precondition(unchanged == ["history.json"])
        try corrupt.write(to: path, options: .atomic) // 相同字节但已换文件
        do {
            _ = try await service.recover(confirmed: stale)
            fatalError("相同字节的新文件被备份")
        } catch HistoryProblem.changed {}
        let modified = try await confirmation(service)
        let invalid = Data(#"{"version":1,"records":[]}"#.utf8)
        try invalid.write(to: path)
        do {
            _ = try await service.recover(confirmed: modified)
            fatalError("另一份损坏文件被备份")
        } catch HistoryProblem.changed {}
        let replaced = try await confirmation(service)
        let valid = try JSONEncoder().encode(SpaceHistory())
        try valid.write(to: path)
        do {
            _ = try await service.recover(confirmed: replaced)
            fatalError("有效存档被重置")
        } catch HistoryProblem.changed {}
        try checkBytes(valid, at: path)

        let fixed = UUID()
        let backup = folder.appendingPathComponent("history.corrupt-\(fixed.uuidString).json")
        let collision = HistoryFile(supportDirectory: root, backupID: { fixed })
        try corrupt.write(to: path)
        try future.write(to: backup)
        let blocked = MeasurementService(meter: before, storage: collision)
        let token = try await confirmation(blocked)
        do {
            _ = try await blocked.recover(confirmed: token)
            fatalError("不能覆盖已有备份")
        } catch HistoryProblem.backupFailed {}
        try checkBytes(future, at: backup)
        try checkBytes(corrupt, at: path)
        try FileManager.default.removeItem(at: backup)

        let broken = HistoryFile(supportDirectory: root, backupID: { fixed },
                                 publish: { _, _ in throw CocoaError(.fileWriteOutOfSpace) })
        let failing = MeasurementService(meter: before, storage: broken)
        let confirmed = try await confirmation(failing)
        do {
            _ = try await failing.recover(confirmed: confirmed)
            fatalError("初始化失败却报成功")
        } catch HistoryProblem.needsInitialization {}
        try checkBytes(corrupt, at: backup)
        precondition(!FileManager.default.fileExists(atPath: path.path))
        do {
            _ = try await service.load()
            fatalError("重启后丢失初始化失败状态")
        } catch HistoryProblem.needsInitialization {}
        try valid.write(to: path)
        do {
            _ = try await service.retryInitialization()
            fatalError("重试覆盖了新存档")
        } catch HistoryProblem.needsInitialization {}
        try checkBytes(valid, at: path)
        try FileManager.default.removeItem(at: path)
        let retry = try await service.retryInitialization()
        precondition(retry == SpaceHistory())
        try checkBytes(corrupt, at: backup)

        try invalid.write(to: path)
        let final = try await confirmation(service)
        let reset = try await service.recover(confirmed: final)
        precondition(reset == SpaceHistory())
        do {
            _ = try await service.recover(confirmed: final)
            fatalError("重复确认被接受")
        } catch HistoryProblem.changed {}
        let entries = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let remaining = entries.filter {
            $0.lastPathComponent != backup.lastPathComponent && $0.lastPathComponent != "history.json"
        }
        precondition(remaining.count == 1 && remaining[0].lastPathComponent.hasPrefix("history.corrupt-"))
        try checkBytes(invalid, at: remaining[0])
        try checkBytes(corrupt, at: backup)
        let restarted = MeasurementService(meter: after, storage: file)
        let empty = try await restarted.load()
        precondition(empty == SpaceHistory())
        let begun = try await service.apply(.begin(.wechat), to: empty)
        guard let start = begun.pending else { fatalError("恢复后未能开始") }
        let result = await restarted.perform(.finish(start), to: begun, current: before.sample)
        precondition(result.history?.records.count == 1 && result.feedback?.isError == false)
        precondition(result.feedback?.visible(in: .wechat) == true && result.feedback?.visible(in: .qq) == false)
        precondition(result.feedback?.visible(in: .overview) == false)
        print("损坏恢复验证通过：未确认、陈旧确认、原件与备份字节、备份冲突、初始化失败和重试。")
        print("测量状态验证通过：采样失败、时间与容量变化、保存失败、跨来源提示隔离和恢复后重新记录。")
    }

    private static func checkBytes(_ expected: Data, at url: URL) throws {
        let actual = try Data(contentsOf: url)
        precondition(expected == actual)
    }
}
