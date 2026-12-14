import CleanerCore
import Foundation

// 只在新建的临时沙盒操作。替换系统书签、协调回调及摘要算法，使用实际的目录描述符、分块读取、删除和历史适配器。
private final class FakeAccess: FolderAccessing {
    let root: URL
    var started = 0, stopped = 0, writes = 0, chunks = 0
    var stale = false, denied = false, broken = false, hashError = false
    var contentReads: [String] = []
    var before: ((URL, FolderIntent) throws -> URL)?
    var duringHash: (() -> Void)?
    var loseReceipt = false

    init(_ root: URL) { self.root = root }
    func resolve() throws -> (url: URL, stale: Bool) {
        if broken { throw FolderFailure.permission }
        return (root, stale)
    }
    func remember(_ root: URL) throws { precondition(started == stopped + 1) }
    func forget() throws {}
    func start(_ root: URL) -> Bool {
        if denied { return false }
        started += 1
        return true
    }
    func stop(_ root: URL) { stopped += 1 }

    func coordinate(_ url: URL, _ intent: FolderIntent, _ work: (URL) throws -> Void) throws {
        precondition(started == stopped + 1)
        if intent == .delete { writes += 1 }
        if intent == .contents { contentReads.append(url.lastPathComponent) }
        let actual = try before?(url, intent) ?? url
        try work(actual)
        if intent == .delete && loseReceipt { throw FolderFailure.coordination }
    }

    func metadata(_ url: URL, node: FolderNode) throws -> FolderMetadata {
        FolderMetadata(location: url.lastPathComponent == "cloud" ? .placeholder : .local, bytes: node.bytes)
    }

    func hash(_ read: ((Data) -> Void) throws -> UInt64) throws -> (UInt64, Data) {
        if hashError { throw FolderFailure.read }
        var prefix: UInt8?
        let count = try read { chunk in
            precondition(chunk.count <= 256 * 1024)
            chunks += 1
            if prefix == nil { prefix = chunk.first }
            duringHash?()
        }
        return (count, Data(repeating: prefix ?? 0, count: 32))
    }
}

private struct Meter: SpaceSampling {
    func read() throws -> SpaceSnapshot { SpaceSnapshot(totalBytes: 100, availableBytes: 10)! }
}

/// 第二次删除已经发生，模拟写回执前进程中断。核对时也可注入写入失败。
private struct InterruptedStorage: HistoryStorage {
    let file: HistoryFile
    func load() throws -> SpaceHistory? { try file.load() }
    func save(_ history: SpaceHistory, replacing previous: SpaceHistory) throws {
        if history.folderLog?.completed == 2 || history.folderLog == nil { throw FolderFailure.journal }
        try file.save(history, replacing: previous)
    }
    func backup(_ original: DamagedHistory) throws { fatalError("不应重置历史") }
    func initializeAfterBackup() throws { fatalError("不应重置历史") }
}

private func mustFail(_ work: () throws -> Void) {
    do { try work(); fatalError("本应安全拒绝") } catch {}
}

private let manager = FileManager.default

private struct Fixture {
    let root: URL
    let outside: URL
    let access: FakeAccess
    let reader: FolderReader
    let store: HistoryFile

    init(_ temp: URL) throws {
        let parent = temp.appendingPathComponent(UUID().uuidString, isDirectory: true)
        root = parent.appendingPathComponent("foo", isDirectory: true)
        outside = parent.appendingPathComponent("foobar", isDirectory: true)
        for dir in [root, outside] { try manager.createDirectory(at: dir, withIntermediateDirectories: true) }
        access = FakeAccess(root)
        reader = FolderReader(access: access)
        store = HistoryFile(supportDirectory: parent)
    }

    @discardableResult
    func make(_ name: String, _ count: Int = 4, value: UInt8 = 1) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: false)
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: value, count: count).write(to: url)
        return url
    }

    func scan() throws -> FolderCatalog {
        try reader.withScope(picked: root) { try reader.scan(root: $0, revision: UUID()) }
    }

    func execute(_ list: FolderCatalog) throws -> FolderReport {
        let ids = list.files.map(\.id)
        let plan = try FolderPlan(catalog: list, ids: ids, reference: Date())
        return try FolderJob(reader: reader, meter: Meter(), storage: store).execute(
            FolderConfirmation(plan: plan), ids: ids, groups: Set(plan.fullGroups.map { $0[0].id }),
            batchConfirmed: true, history: SpaceHistory()
        )
    }
}

@main
private enum VerifyFolders {
    static func main() async throws {
        let temp = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: temp) }
        try accessTests(temp)
        try scanTests(temp)
        try preflightTests(temp)
        try coordinationTests(temp)
        try progressTests(temp)
        try test_P0_GEN_01_changedCatalogStopsBeforeAnyWrite(temp)
        try await test_P0_GEN_05_restartAndAcknowledge(temp)
        try test_P0_GEN_05_migrationAndLockedSettlement(temp)
        try verifyToolStorage(temp)
        try await Task {
            let fixture = try Fixture(temp)
            try fixture.make("a", 300_000)
            try fixture.make("b", 300_000)
            fixture.access.duringHash = { withUnsafeCurrentTask { $0?.cancel() } }
            mustFail { _ = try fixture.scan() }
            precondition(fixture.access.chunks == 1 && fixture.access.stopped == 1)
        }.value
        print("FS-01…07 通过：临时目录、授权配对、撤权、云端不读、分块取消、换件/软链/改址、501 零写、部分完成与历史")
    }

    static func accessTests(_ temp: URL) throws {
        let f = try Fixture(temp)
        for condition in [\FakeAccess.denied, \.stale, \.broken] {
            f.access[keyPath: condition] = true
            mustFail { try f.reader.withScope(picked: nil) { _ in fatalError("无权访问") } }
            f.access[keyPath: condition] = false
        }
        precondition(f.access.started == 0 && f.access.stopped == 0)
        mustFail { try f.reader.withScope(picked: nil) { _ in throw FolderFailure.read } }
        precondition(f.access.started == 1 && f.access.stopped == 1)
    }

    static func scanTests(_ temp: URL) throws {
        let f = try Fixture(temp)
        try f.make("a", 300_000)
        try f.make("sub/b", 300_000)
        try f.make("c", 300_000, value: 2)
        try f.make("cloud", 300_000)
        try f.make("unique")
        try manager.createSymbolicLink(at: f.root.appendingPathComponent("link"), withDestinationURL: f.outside)
        let list = try f.scan()
        precondition(list.files.count == 5 && list.duplicates.count == 1 && list.duplicates[0].count == 2)
        precondition(Set(f.access.contentReads) == ["a", "b", "c"] && f.access.chunks == 6)
        f.access.hashError = true
        mustFail { _ = try f.scan() }
        f.access.hashError = false
        f.access.duringHash = { try? Data([3]).write(to: f.root.appendingPathComponent("a")) }
        mustFail { _ = try f.scan() }
        precondition(f.access.started == f.access.stopped && f.access.writes == 0)
    }

    static func preflightTests(_ temp: URL) throws {
        let f = try Fixture(temp)
        let a = try f.make("a")
        try f.make("b", 5)
        let list = try f.scan()
        try Data([0]).write(to: a)
        mustFail { _ = try f.execute(list) }
        let large = try Fixture(temp)
        for i in 0...500 { try large.make("item-\(i)") }
        let many = try large.scan()
        mustFail { _ = try large.execute(many) }
        precondition(many.files.count == 501 && large.access.writes == 0 && f.access.writes == 0)
        let history = try f.store.load()
        precondition(history == nil)
    }

    static func test_P0_GEN_01_changedCatalogStopsBeforeAnyWrite(_ temp: URL) throws {
        for edited in ["chosen", "other"] {
            let f = try Fixture(temp)
            let chosen = try f.make("chosen", 6)
            try f.make("other", 4)
            let list = try f.scan()
            let ids = [list.files[0].id]
            let plan = try FolderPlan(catalog: list, ids: ids, reference: Date())
            try f.make(edited, 3)
            let job = FolderJob(reader: f.reader, meter: Meter(), storage: f.store)
            do {
                _ = try job.execute(FolderConfirmation(plan: plan), ids: ids, groups: [],
                                    batchConfirmed: false, history: SpaceHistory())
                fatalError("文件变化后旧确认仍生效")
            } catch FolderFailure.contentsChanged {}
            let persisted = try f.store.load()
            precondition(persisted == nil && f.access.writes == 0 && manager.fileExists(atPath: chosen.path))
        }
        let changed = FolderJob.preflightNotice(FolderFailure.contentsChanged)
        precondition(changed.contains("所选文件夹内容已变化，原确认已失效，请重新扫描并确认"))
        for error: Error in [FolderFailure.permission, FolderFailure.coordination, FolderFailure.journal,
                             CocoaError(.fileReadNoPermission), CancellationError()] {
            precondition(!FolderJob.preflightNotice(error).contains("内容已变化"))
        }
        print("GEN-01 通过：选中或未选内容变化均零写入，权限错误和确认失效提示分离。")
    }

    static func test_P0_GEN_05_restartAndAcknowledge(_ temp: URL) async throws {
        let f = try Fixture(temp)
        let paths = ["one/same.txt", "two/same.txt", "three/line\nbreak.txt"]
        for (index, path) in paths.enumerated() { try f.make(path, 3 - index) }
        let list = try f.scan()
        let ids = list.files.reversed().map(\.id)
        let page = FolderConfirmation(plan: try FolderPlan(catalog: list, ids: ids, reference: Date()))
        f.access.before = { url, intent in
            if intent == .delete {
                let saved = try f.store.load()?.folderLog
                precondition(saved?.relativePaths == paths)
                precondition(saved?.states[f.access.writes - 1] == .unknown)
            }
            return url
        }
        let failing = InterruptedStorage(file: f.store)
        defer { f.access.before = nil }
        let job = FolderJob(reader: f.reader, meter: Meter(), storage: failing)
        let report = try job.execute(page, ids: ids, groups: [], batchConfirmed: false, history: SpaceHistory())
        precondition(report.saveFailed && report.result.failure == .journal && f.access.writes == 2)
        precondition(!manager.fileExists(atPath: f.root.appendingPathComponent(paths[1]).path))

        // 只从磁盘重建，不拿旧计划或书签还原项目。未知项即使实际已删仍应显示未知。
        f.access.denied = true
        let starts = f.access.started
        let file = HistoryFile(supportDirectory: f.store.supportDirectory)
        let restart = MeasurementService(meter: Meter(), storage: file)
        let history = try await restart.load()
        guard let log = history.folderLog else { fatalError("丢失中断日志") }
        precondition(log.relativePaths == paths && log.states == [.deleted, .unknown, .waiting])
        precondition(log.completed == 1 && history.records.isEmpty)
        do {
            _ = try job.execute(page, ids: ids, groups: [], batchConfirmed: false, history: history)
            fatalError("中断日志未核对时放行了新操作")
        } catch FolderFailure.journal {}
        let unavailable = MeasurementService(meter: Meter(), storage: failing)
        do {
            _ = try await unavailable.acknowledge(log, in: history)
            fatalError("清除失败不应报告成功")
        } catch FolderFailure.journal {}
        let retained = try file.load()
        precondition(retained == history)
        let cleared = try await restart.acknowledge(log, in: history)
        let reloaded = try file.load()
        precondition(reloaded == cleared && cleared.folderLog == nil && cleared.records.isEmpty)
        precondition(f.access.started == starts && f.access.writes == 2)
        print("GEN-05 通过：同名相对路径、逐项预写、重启恢复、核对失败保留、成功清除且不补记。")
    }

    static func test_P0_GEN_05_migrationAndLockedSettlement(_ temp: URL) throws {
        let f = try Fixture(temp)
        try f.make("sample-subfolder/test-only.txt")
        let list = try f.scan()
        let ids = list.files.map(\.id)
        let plan = try FolderPlan(catalog: list, ids: ids, reference: Date())
        let batch = try FolderBatch(plan: plan, fresh: list, ids: ids, approvedGroups: [], batchConfirmed: true)
        var legacy = SpaceHistory()
        let result = batch.run(id: UUID(), before: try Meter().read(), cancelled: { false },
                               persist: { try legacy.recordProgress($0) }, remove: { _ in .unknown })
        let folder = try f.store.prepareDirectory()
        let main = folder.appendingPathComponent("history.json")
        let side = folder.appendingPathComponent("folder.json")
        let original = try JSONEncoder().encode(legacy)
        try original.write(to: main)
        var locked = f.store
        locked.files.read = { _ in throw CocoaError(.fileReadNoPermission) }
        do { _ = try locked.load(); fatalError("锁定中的旧存档被当作空白或可重置") }
        catch CocoaError.fileReadNoPermission {}
        mustFail { try locked.save(SpaceHistory(), replacing: SpaceHistory()) }

        for failure in [side, main] {
            var interrupted = f.store
            interrupted.files.write = { data, url, options in
                if url == failure { throw CocoaError(.fileWriteOutOfSpace) }
                try data.write(to: url, options: options)
            }
            mustFail { _ = try interrupted.load() }
            let stillThere = try Data(contentsOf: main)
            precondition(stillThere == original)
        }
        let sensitive = try Data(contentsOf: side)
        try Data([0]).write(to: side)
        mustFail { _ = try f.store.load() }
        let unchanged = try Data(contentsOf: main)
        precondition(unchanged == original)
        try sensitive.write(to: side)
        let migrated = try f.store.load()
        precondition(migrated == legacy && migrated?.folderLog?.states == [.unknown])
        let index = try Data(contentsOf: main)
        precondition(!String(decoding: index, as: UTF8.self).contains("sample-subfolder"))
        try manager.removeItem(at: side)
        mustFail { _ = try f.store.load() }
        try sensitive.write(to: side)

        locked.files.read = { url in
            if url == side { throw CocoaError(.fileReadNoPermission) }
            return try Data(contentsOf: url)
        }
        mustFail { _ = try locked.load() }
        var history = legacy
        for source: MeasurementSource in [.videoCompression, .livePhotos] {
            let id = UUID()
            let item = MediaItem(id: "synthetic", sizeBytes: 40, location: .local)
            let estimate = try PhotoEstimate([item], subtractingCopy: 10)
            var draft = history
            try draft.preparePhoto(id: id, source: source, estimate: estimate, targets: ["test"], before: Meter().read())
            try f.store.save(draft, replacing: history)
            history = draft
            try draft.settlePhoto(id: id, status: .moved, after: Meter().read())
            try locked.save(draft, replacing: history)
            history = draft
        }
        let recovered = try f.store.load()
        let afterLock = try Data(contentsOf: side)
        precondition(afterLock == sensitive && recovered == history && history.records.count == 2)
        var cleared = history
        try cleared.closeFolderLog(result.log, after: nil)
        mustFail { try locked.save(cleared, replacing: history) }
        try f.store.save(cleared, replacing: history)
        let final = try f.store.load()
        precondition(final == cleared && final?.records.count == 2 && !manager.fileExists(atPath: side.path))
        print("GEN-05 / H-01 通过：模拟锁定、旧存档拆分两处失败、保留未知日志、视频与 Live Photo 独立结算。")
    }

    static func coordinationTests(_ temp: URL) throws {
        for attack in 0...6 {
            let f = try Fixture(temp)
            let target = try f.make("sub/leaf")
            let sibling = f.outside.appendingPathComponent("leaf")
            try Data([1,1,1,1]).write(to: sibling)
            let list = try f.scan()
            f.access.before = { url, intent in
                guard intent == .delete else { return url }
                let saved = f.root.appendingPathComponent("saved")
                switch attack {
                case 0: return sibling
                case 1:
                    let attributes = try manager.attributesOfItem(atPath: target.path)
                    try manager.moveItem(at: target, to: saved)
                    try f.make("sub/leaf", value: 2)
                    try manager.setAttributes([.modificationDate: attributes[.modificationDate]!], ofItemAtPath: target.path)
                case 2:
                    try manager.moveItem(at: target, to: saved)
                    try manager.createSymbolicLink(at: target, withDestinationURL: sibling)
                case 3:
                    let parent = target.deletingLastPathComponent()
                    try manager.moveItem(at: parent, to: saved)
                    try manager.createSymbolicLink(at: parent, withDestinationURL: f.outside)
                case 4:
                    try manager.moveItem(at: target, to: saved)
                    try f.make("sub/leaf/child")
                case 5:
                    let moved = f.outside.appendingPathComponent("saved")
                    try manager.moveItem(at: f.root, to: moved)
                    try manager.createSymbolicLink(at: f.root, withDestinationURL: moved)
                default: throw FolderFailure.coordination
                }
                return url
            }
            let report = try f.execute(list)
            precondition(report.result.log.failed == 1 && report.result.log.completed == 0)
            precondition(manager.fileExists(atPath: target.path) && manager.fileExists(atPath: sibling.path))
            let history = try f.store.load()
            precondition(history?.records.isEmpty == true && f.access.started == f.access.stopped)
        }
    }

    static func progressTests(_ temp: URL) throws {
        let f = try Fixture(temp)
        for i in 1...4 { try f.make("\(i)", i) }
        let list = try f.scan()
        f.access.before = { url, intent in
            if intent == .delete && f.access.writes == 3 { throw FolderFailure.permission }
            return url
        }
        let report = try f.execute(list)
        let history = try f.store.load()
        precondition(report.result.log.states == [.deleted, .deleted, .failed, .waiting])
        precondition(report.change == 0 && history?.records.first?.files?.states == report.result.log.states)
        precondition(history?.folderLog == nil && history?.records.first?.files?.relativePaths == nil)
        precondition(f.access.writes == 3 && f.access.started == f.access.stopped)
        precondition(list.files.map { manager.fileExists(atPath: $0.path) } == [false, false, true, true])
        let second = try Fixture(temp)
        try second.make("a")
        try second.make("b")
        second.access.loseReceipt = true
        let partial = try second.execute(second.scan())
        precondition(partial.result.log.states == [.deleted, .waiting] && partial.result.failure == .coordination)
    }
}
