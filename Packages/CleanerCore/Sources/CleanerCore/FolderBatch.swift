import Foundation

/// 按确认顺序预写全批。相对路径只用于人工核对，不提供访问凭据或续跑依据。
public struct FolderLog: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case waiting, unknown, failed, deleted }
    public let start: PendingMeasurement
    public private(set) var states: [State]
    /// 旧版中断日志和已结算的空间记录没有路径。
    public private(set) var relativePaths: [String]?
    public var completed: Int { states.prefix { $0 == .deleted }.count }
    public var remaining: Int { states.filter { $0 == .waiting }.count }
    public var failed: Int { states.contains(.failed) ? 1 : 0 }
    public var unknown: Int { states.contains(.unknown) ? 1 : 0 }

    func validate() throws {
        let tail = states.dropFirst(completed)
        guard start.source == .authorizedFiles, (1...DeletionReview.batchLimit).contains(states.count),
              tail.first != .deleted, tail.dropFirst().allSatisfy({ $0 == .waiting })
        else { throw SpaceHistory.Failure.invalidArchive }
        if let relativePaths {
            guard relativePaths.count == states.count, Set(relativePaths).count == states.count,
                  relativePaths.allSatisfy({ path in
                      !path.utf8.contains(0) && !path.isEmpty &&
                      path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
                          .allSatisfy { !$0.isEmpty && !$0.elementsEqual(".".utf8) && !$0.elementsEqual("..".utf8) }
                  }) else { throw SpaceHistory.Failure.invalidArchive }
        }
    }

    var withoutPaths: FolderLog {
        var copy = self
        copy.relativePaths = nil
        return copy
    }

    fileprivate init(id: UUID, before: SpaceSnapshot, targets: [FolderFile]) {
        start = PendingMeasurement(id: id, source: .authorizedFiles, before: before)
        states = Array(repeating: .waiting, count: targets.count)
        relativePaths = targets.map(\.relativePath)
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
        var log = FolderLog(id: id, before: before, targets: targets)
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
