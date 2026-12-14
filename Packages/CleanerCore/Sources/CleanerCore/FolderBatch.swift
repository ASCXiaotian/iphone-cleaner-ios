import Foundation

/// 次序与用户确认页一致。仅存匿名序号和批号，未收到回执的当项不能推断成功或失败。
public struct FolderLog: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case waiting, unknown, failed, deleted }
    public let start: PendingMeasurement
    public private(set) var states: [State]
    public var completed: Int { states.prefix { $0 == .deleted }.count }
    public var remaining: Int { states.filter { $0 == .waiting }.count }
    public var failed: Int { states.contains(.failed) ? 1 : 0 }
    public var unknown: Int { states.contains(.unknown) ? 1 : 0 }

    func validate() throws {
        let tail = states.dropFirst(completed)
        guard start.source == .authorizedFiles, (1...DeletionReview.batchLimit).contains(states.count),
              tail.first != .deleted, tail.dropFirst().allSatisfy({ $0 == .waiting })
        else { throw SpaceHistory.Failure.invalidArchive }
    }

    fileprivate init(id: UUID, before: SpaceSnapshot, count: Int) {
        start = PendingMeasurement(id: id, source: .authorizedFiles, before: before)
        states = Array(repeating: .waiting, count: count)
    }

    fileprivate mutating func mark(_ index: Int, _ state: State) {
        states[index] = state
    }
}

public struct FolderResult: Sendable {
    public let log: FolderLog
    public let failure: FolderFailure?
}

/// 预检整批后才生成。平台以同一顺序协调，只有实际 URL 复验通过才能进入非递归删除。
public struct FolderBatch: Sendable {
    private let targets: [FolderFile]

    public init(plan: FolderPlan, fresh: FolderCatalog, ids: [String],
                approvedGroups: Set<String>, batchConfirmed: Bool) throws {
        try plan.check(against: fresh, ids: ids, approvedGroups: approvedGroups, batchConfirmed: batchConfirmed)
        targets = plan.selected
    }

    public enum Receipt { case deleted, deletedThenCoordinationFailed, unknown }

    public func run(id: UUID, before: SpaceSnapshot, cancelled: () -> Bool,
                    persist: (FolderLog) throws -> Void,
                    remove: (FolderFile) throws -> Receipt) -> FolderResult {
        var log = FolderLog(id: id, before: before, count: targets.count)
        var failure: FolderFailure?
        do {
            try persist(log)
            for (index, file) in targets.enumerated() {
                if cancelled() {
                    failure = .cancelled
                    break
                }
                log.mark(index, .unknown)
                do { try persist(log) }
                catch {
                    log.mark(index, .waiting)
                    throw error
                }
                do {
                    switch try remove(file) {
                    case .deleted: log.mark(index, .deleted)
                    case .deletedThenCoordinationFailed:
                        log.mark(index, .deleted)
                        failure = .coordination
                    case .unknown: failure = .deletion
                    }
                } catch {
                    failure = error as? FolderFailure ?? .deletion
                    log.mark(index, failure == .cancelled ? .waiting : .failed)
                }
                try persist(log)
                if failure != nil { break }
            }
        } catch {
            failure = .journal
        }
        return FolderResult(log: log, failure: failure)
    }
}
