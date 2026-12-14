import CleanerCore
import Contacts
import CryptoKit
import Foundation
import UIKit

/// 单值冲突可能选择保留目标，合并后两张卡仍不同。只保存加盐的版本摘要对，字段变动后自动失配。
private struct ContactPairs: Codable {
    private var salt = UUID()
    private var pairs = Set<Set<Data>>()

    private func key(_ record: ContactSnapshot) throws -> Data {
        let bytes = try JSONEncoder().encode([salt.uuidString, record.card.containerID, record.card.id, record.version])
        return Data(SHA256.hash(data: bytes))
    }

    static func load() throws -> Self {
        let file = HistoryFile()
        let url = try file.prepareDirectory().appendingPathComponent("ContactPairs.json")
        do {
            let data = try file.files.read(url)
            try file.files.requireProtection(url, sensitive: true)
            let saved = try JSONDecoder().decode(Self.self, from: data)
            guard saved.pairs.allSatisfy({ $0.count == 2 && $0.allSatisfy { $0.count == 32 } })
            else { throw ContactMergeError.changed }
            return saved
        } catch CocoaError.fileReadNoSuchFile { return Self() }
    }

    func matches(in read: ContactRead) throws -> Set<Set<String>> {
        var ids: [Data: String] = [:]
        for record in read.records where record.access.canAttemptWrite { ids[try key(record)] = record.card.id }
        return Set(pairs.compactMap { pair in
            let mapped = Set(pair.compactMap { ids[$0] })
            return mapped.count == 2 ? mapped : nil
        })
    }

    mutating func record(_ plan: ContactMergePlan, after: ContactRead) throws {
        guard let target = after.records.first(where: { $0.card.id == plan.mergedTarget.id })
        else { throw ContactMergeError.changed }
        // 授权收缩、版本变化或记录消失，均不再沿用旧标记。
        let current = try Set(after.records.filter { $0.access.canAttemptWrite }.map(key))
        pairs = pairs.filter { $0.isSubset(of: current) }
        let saved = try key(target)
        for source in plan.preview.sources { pairs.insert([saved, try key(source)]) }
        let file = HistoryFile()
        let url = try file.prepareDirectory().appendingPathComponent("ContactPairs.json")
        try file.files.store(JSONEncoder().encode(self), at: url, sensitive: true)
    }
}

struct ContactCatalog: Sendable {
    let read: ContactRead
    let groups: [ContactCandidate]
    let records: [String: ContactSnapshot]
    let empty: [ContactCard]
    let completed: Set<Set<String>>

    init(_ read: ContactRead) throws {
        self.read = read
        groups = try read.candidates()
        records = Dictionary(uniqueKeysWithValues: read.records.map { ($0.card.id, $0) })
        empty = read.records.filter { $0.projection.missingDetails }.map(\.card)
        completed = try ContactPairs.load().matches(in: read)
    }

    func included(_ ids: Set<String>) -> Bool {
        guard ids.count > 1 else { return false }
        let cards = ids.compactMap { records[$0]?.card }
        return cards.count == ids.count && ContactCard.alreadyMerged(cards, completed: completed)
    }
}

struct ContactBackup: Sendable {
    let directory: BackupDirectory
    let id = UUID()
    var name: String { id.uuidString + ".vcf" }
    let participants: ContactParticipants
    let archive: ContactVCF

    var location: String { directory.location(name) }

    func readBack() throws -> [ContactCard] {
        let data = try directory.read(name)
        let cards = try archive.verify(data, decode: ContactCodec.decode)
        try participants.verify(cards)
        guard try CNContactVCardSerialization.contacts(with: data).count == cards.count
        else { throw ContactMergeError.invalidBackup }
        return cards
    }
}

struct ContactConfirmation: Identifiable, Sendable {
    let id = UUID()
    let plan: ContactMergePlan
    let backup: ContactBackup

    var targetDescription: String {
        let index = backup.participants.members.firstIndex { $0.card.id == plan.mergedTarget.id }
        return index.map { "预览中第 \($0 + 1) 条联系人" } ?? "所选目标联系人"
    }
}

struct ContactReport: Sendable {
    let state: ToolState
    let message: String
}

actor ContactWorker {
    private var sequence: UInt64 = 0
    private let makeStore: @Sendable () -> any ContactStoreAccess

    init(makeStore: @escaping @Sendable () -> any ContactStoreAccess = { DeviceContactStore() }) {
        self.makeStore = makeStore
    }

    private func fetch(_ store: any ContactStoreAccess, members: [ContactSnapshot] = [],
                       cancellable: Bool = true) throws -> ContactFetch {
        sequence += 1
        return try store.fetch(sequence: sequence, keeping: Set(members.map(\.card.id)), cancellable: cancellable)
    }

    func scan() throws -> ContactCatalog {
        try ContactCatalog(fetch(makeStore()).read)
    }

    func export(_ participants: ContactParticipants, to directory: BackupDirectory) throws -> ContactBackup {
        let store = makeStore()
        let latest = try fetch(store, members: participants.members)
        try participants.validate(latest.read)
        let archive = try ContactVCF(cards: participants.members.map(\.card)) { card in
            try Task.checkCancellation()
            guard let c = latest.originals[card.id] else { throw ContactMergeError.changed }
            return try ContactCodec.serialize(c)
        }
        let backup = ContactBackup(directory: directory, participants: participants, archive: archive)
        guard let target = participants.members.first?.card else { throw ContactMergeError.invalidGroup }
        try store.checkScope(latest.read, target: target)
        try directory.write(archive.data, named: backup.name)
        _ = try backup.readBack()
        try store.checkScope(latest.read, target: target)
        return backup
    }

    func confirm(_ plan: ContactMergePlan, backup: ContactBackup) throws -> ContactConfirmation {
        guard backup.location == plan.userSelectedVCF, backup.participants == plan.preview.participants
        else { throw ContactMergeError.invalidBackup }
        _ = try backup.readBack()
        try backup.participants.validate(fetch(makeStore()).read)
        return ContactConfirmation(plan: plan, backup: backup)
    }

    private func foreground() async throws {
        let active = await MainActor.run {
            UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable
        }
        try Task.checkCancellation()
        guard active else { throw ContactMergeError.notReady }
    }

    func execute(_ page: ContactConfirmation) async -> ContactReport {
        let journal = ToolJournal()
        let plan = page.plan
        let sources = plan.preview.sources.map(\.card.id)
        guard let index = page.backup.participants.members.firstIndex(of: plan.preview.target)
        else { return ContactReport(state: .failed, message: "目标与备份不符，未提交写入。") }
        let item = ToolItem.contact(target: plan.mergedTarget.id, sources: sources, fields: plan.changedFields,
                                    backupID: page.backup.id, targetNumber: index + 1)
        do {
            try journal.begin(id: page.id, items: [item])
        } catch {
            return ContactReport(state: .failed, message: "无法建立日志，请到空间总览核对未完成的操作。没有提交写入。")
        }
        var report: ContactReport
        do {
            report = try await submit(page, journal: journal)
        } catch {
            report = ContactReport(state: .failed, message: Task.isCancelled ? "已取消，未提交写入。" :
                "已取消。授权、记录、备份或日志未通过复核，未提交写入。请重新扫描。")
        }
        do {
            try journal.update(id: page.id, states: [report.state])
            try journal.finish(id: page.id)
            return report
        } catch {
            return ContactReport(state: .unknown, message: report.message + "日志未能结算，请到空间总览核对，不要重试。")
        }
    }

    /// 抛出只表示提交前中止。提交以后即使被取消也尝试重读，永远不根据回读推测系统回执。
    private func submit(_ page: ContactConfirmation, journal: ToolJournal) async throws -> ContactReport {
        let plan = page.plan
        let backup = page.backup
        let session = ContactMergeSession()
        let store = makeStore()
        try await foreground()
        _ = try session.beginExport(plan, reloaded: fetch(store).read)
        let cards = try backup.readBack()
        try session.verifyBackup(savedTo: backup.location, readFrom: backup.location, cards: cards)
        let fresh = try fetch(store, members: backup.participants.members)
        try backup.participants.validate(fresh.read)
        let request = try ContactCodec.prepare(plan, originals: fresh.originals)
        var pairs = try ContactPairs.load()
        try journal.update(id: page.id, states: [.unknown])
        try await foreground()
        let write = try session.submit(confirmed: plan, reloaded: fresh.read, inForeground: true, journaled: true)
        // 最后一次协调读取，阻止在原位置替换、改写、移动或删除已核对文件。
        guard try backup.directory.read(backup.name) == backup.archive.data else { throw ContactMergeError.invalidBackup }
        try store.checkScope(fresh.read, target: write.target)
        try await foreground()
        try Task.checkCancellation()
        let saved: Bool
        do {
            try store.save(request)
            saved = true
        } catch { saved = false }

        let after = try? fetch(makeStore(), cancellable: false).read
        let outcome = try? session.finish(write, result: saved ? .saved : .failed, readBack: after)
        if !saved, !Task.isCancelled, let after, (try? backup.participants.validate(after)) != nil {
            return ContactReport(state: .failed, message: "写入被拒绝或已取消。重读确认参与的记录未变，已保留选择，不会自动重试。")
        }
        guard !Task.isCancelled, outcome == .verified, let after else {
            let reason = saved ? "系统已接受目标写入，但复核未完成或回执已过期。" : "系统返回错误，无法确认目标状态。"
            return ContactReport(state: .unknown, message: reason + "本次只向\(page.targetDescription)提交修改。请核对目标和来源。不会自动重试，也无法撤销已经提交的修改。")
        }
        do {
            try pairs.record(plan, after: after)
            return ContactReport(state: .completed, message: "已写入并核对 1 个目标，\(plan.preview.sources.count) 个来源均已保留。")
        } catch {
            return ContactReport(state: .unknown, message: "目标已写入并核对，来源均已保留。合并标记未保存，请手动核对，不要重复写入。")
        }
    }
}
