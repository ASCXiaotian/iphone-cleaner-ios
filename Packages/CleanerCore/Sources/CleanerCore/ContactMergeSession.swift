import Foundation

/// 在原始目标记录上更新可保全字段，禁止用匹配投影重建记录。没有来源写入或删除操作。
public final class ContactTargetWrite {
    public let target: ContactCard
    public let originalVersion: String

    fileprivate init(_ plan: ContactMergePlan) {
        target = plan.mergedTarget
        originalVersion = plan.preview.target.version
    }
}

/// 串行处理候选。平台负责真实重读、用户交互、落盘和系统调用。失败须重新预览，不能续写。
public final class ContactMergeSession {
    public enum WriteResult { case cancelled, failed, unknown, saved }
    public enum Outcome { case cancelled, failed, unknown, savedUnverified, verified }

    private enum Phase {
        case idle, exporting(ContactMergePlan), backedUp(ContactMergePlan)
        case submitted(ContactMergePlan, ContactTargetWrite), closed
    }

    private var phase = Phase.idle
    private var lastRead: UInt64 = 0

    public init() {}

    public func cancel() throws {
        switch phase {
        case .idle, .exporting, .backedUp: phase = .closed
        case .submitted, .closed: throw ContactMergeError.wrongStep
        }
    }

    // 乱序请求作废本轮证据，已提交的操作仍须等待原回执。
    private func takeStep() -> Phase {
        let current = phase
        if case .submitted = current { return current }
        phase = .closed
        return current
    }

    private func revalidate(_ plan: ContactMergePlan, _ read: ContactRead?) throws {
        let preview = plan.preview
        guard let read, read.sequence > lastRead, read.sequence > preview.sequence
        else { throw ContactMergeError.staleRead }
        let current = try ContactMergePreview(read: read, selectedIDs: plan.cards.map(\.id),
                                              targetID: preview.target.card.id)
        guard preview.authorization == current.authorization, preview.target == current.target,
              preview.sources == current.sources else { throw ContactMergeError.changed }
        lastRead = read.sequence
    }

    /// 每个候选单独重读。前一次写入可能改变重叠候选，旧预览不能沿用。
    public func beginExport(_ plan: ContactMergePlan, reloaded: ContactRead?) throws -> [ContactCard] {
        guard case .idle = takeStep() else { throw ContactMergeError.wrongStep }
        guard plan.preview.sequence >= lastRead else { throw ContactMergeError.staleRead }
        try revalidate(plan, reloaded)
        phase = .exporting(plan)
        return plan.cards
    }

    /// 导出失败传 nil。必须从用户选定的实际文件独立解码，无法证明身份时传 nil，禁止按下标猜测。
    public func verifyBackup(savedTo: String?, readFrom: String?, cards: [ContactCard]?) throws {
        guard case let .exporting(plan) = takeStep() else { throw ContactMergeError.wrongStep }
        guard savedTo == plan.userSelectedVCF, readFrom == savedTo, let cards,
              cards.count == plan.participantCount,
              cards.sorted(by: { $0.id < $1.id }) == plan.cards.sorted(by: { $0.id < $1.id })
        else { throw ContactMergeError.invalidBackup }
        phase = .backedUp(plan)
    }

    /// 只接受用户刚确认的同一份预览及备份。平台预写无私人字段的操作日志后立即复核并提交。
    public func submit(confirmed: ContactMergePlan?, reloaded: ContactRead?,
                       inForeground: Bool, journaled: Bool) throws -> ContactTargetWrite {
        guard case let .backedUp(plan) = takeStep() else { throw ContactMergeError.wrongStep }
        guard confirmed == plan else { throw ContactMergeError.notConfirmed }
        guard inForeground, journaled else { throw ContactMergeError.notReady }
        try revalidate(plan, reloaded)
        let write = ContactTargetWrite(plan)
        phase = .submitted(plan, write)
        return write
    }

    /// 写入回执与写后重读缺一不可。验证失败不推断写入已撤销，不放行下一候选。
    public func finish(_ write: ContactTargetWrite, result: WriteResult, readBack: ContactRead?) throws -> Outcome {
        guard case let .submitted(plan, pending) = phase, pending === write else { throw ContactMergeError.wrongStep }
        phase = .closed
        switch result {
        case .cancelled: return .cancelled
        case .failed: return .failed
        case .unknown: return .unknown
        case .saved:
            guard let readBack, readBack.sequence > lastRead, readBack.authorization == plan.preview.authorization,
                  let members = try? readBack.members(Set(plan.cards.map(\.id))),
                  let target = members.first(where: { $0.card.id == write.target.id }),
                  target.canPreserveAllFields, target.version != write.originalVersion, target.card == write.target,
                  members.filter({ $0.card.id != write.target.id }) == plan.preview.sources
            else { return .savedUnverified }
            lastRead = readBack.sequence
            phase = .idle
            return .verified
        }
    }
}

private extension ContactMergePlan {
    var cards: [ContactCard] { [preview.target.card] + preview.sources.map(\.card) }
}
