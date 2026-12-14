import CleanerCore
import Contacts
import Foundation
import SwiftUI

@MainActor
final class ContactModel: ObservableObject {
    enum Job: String {
        case access = "等待通讯录授权"
        case scan = "正在读取原始记录"
        case backup = "正在导出并逐张核对"
        case confirm = "正在复核备份和联系人"
        case write = "正在复核、提交并重读"
    }

    @Published private(set) var permission = ContactPermission.prompt
    @Published private(set) var catalog: ContactCatalog?
    @Published private(set) var group: Int?
    @Published private(set) var selected = Set<String>()
    @Published private(set) var backup: ContactBackup?
    @Published private(set) var preview: ContactMergePreview?
    @Published private(set) var choices: [ContactCard.Field: String] = [:]
    @Published private(set) var decisions: [Int: ContactMergePreview.Decision] = [:]
    @Published private(set) var job: Job?
    @Published private(set) var notice: String?
    @Published var confirmation: ContactConfirmation?
    @Published private(set) var pickerID: UUID?

    private let worker = ContactWorker()
    private var operation: Task<Void, Never>?
    private var changedDuringWrite = false

    var busy: Bool { job != nil }
    var editable: Bool { !busy && confirmation == nil && pickerID == nil }

    var participants: ContactParticipants? {
        guard let catalog, let group, catalog.groups.indices.contains(group), !catalog.included(selected)
        else { return nil }
        let groupIDs = Set(catalog.groups[group].records.map(\.id))
        return try? ContactParticipants(read: catalog.read, selectedIDs: Array(selected), groupIDs: groupIDs)
    }

    var plan: ContactMergePlan? {
        guard let backup, let preview else { return nil }
        return try? preview.plan(choices: choices, decisions: decisions, userSelectedVCF: backup.location)
    }

    func checkPermission() {
        let current = ContactPermission.current
        if permission != current { invalidate() }
        permission = current
    }

    private func run(_ kind: Job, perform: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        notice = nil
        job = kind
        operation = Task {
            defer {
                operation = nil
                job = nil
                permission = .current
                if !permission.allowed { invalidate() }
            }
            do {
                try await perform()
            } catch {
                if Task.isCancelled || error is CancellationError {
                    notice = "已取消，没有提交写入。"
                } else if kind == .backup || kind == .confirm {
                    notice = "备份读写、字段或联系人复核失败。没有提交写入，请检查目录授权并重新扫描。"
                } else {
                    notice = "无法读取或核对通讯录，请检查授权和设备限制。"
                }
                if error is ContactMergeError, kind != .backup { invalidate() }
            }
        }
    }

    func scan() {
        guard editable else { return }
        checkPermission()
        guard permission == .prompt || permission.allowed else { return }
        run(permission == .prompt ? .access : .scan) {
            if ContactPermission.current == .prompt {
                _ = try await CNContactStore().requestAccess(for: .contacts)
                try Task.checkCancellation()
                self.permission = .current
                guard self.permission.allowed else { throw ContactMergeError.notAuthorized }
                self.job = .scan
            }
            let result = try await self.worker.scan()
            try Task.checkCancellation()
            self.clearSelection()
            self.catalog = result
        }
    }

    func cancel() { operation?.cancel() }

    func leaveForeground() {
        confirmation = nil
        pickerID = nil
        if job != .access { cancel() }
    }

    func invalidate() {
        confirmation = nil
        pickerID = nil
        if job == .write { changedDuringWrite = true }
        else if job != .access { cancel() }
        if catalog != nil && !busy { notice = "访问范围或通讯录可能已变化。请重新扫描并确认。" }
        catalog = nil
        // 只保留内存中的勾选标识供提示。旧授权下读取的内容不再展示。
        resetPreview()
    }

    private func resetPreview() {
        backup = nil
        preview = nil
        choices = [:]
        decisions = [:]
    }

    private func clearSelection() {
        selected = []
        group = nil
        resetPreview()
    }

    func toggle(_ id: String, in index: Int) {
        guard editable, let catalog, catalog.groups.indices.contains(index),
              catalog.groups[index].records.contains(where: { $0.id == id }) else { return }
        guard group == nil || group == index else {
            notice = "一次只处理一组，请先取消当前组的勾选。"
            return
        }
        if selected.remove(id) == nil {
            guard selected.count < DeletionReview.batchLimit else {
                notice = "每批最多 500 人，请分批勾选并分别确认。"
                return
            }
            selected.insert(id)
        }
        group = selected.isEmpty ? nil : index
        notice = nil
        resetPreview()
    }

    func chooseDirectory() {
        guard editable, participants != nil else { return }
        resetPreview()
        notice = nil
        pickerID = UUID()
    }

    func closePicker(_ id: UUID, url: URL?) {
        guard pickerID == id, !busy else { return }
        pickerID = nil
        guard let url, let participants else {
            notice = "已取消或无法打开备份文件夹，未写入联系人。"
            return
        }
        run(.backup) {
            let saved = try await self.worker.export(participants, to: BackupDirectory(url: url))
            try Task.checkCancellation()
            self.backup = saved
        }
    }

    func chooseTarget(_ id: String) {
        guard editable, let backup, let catalog else { return }
        preview = try? ContactMergePreview(read: catalog.read, selectedIDs: Array(selected),
                                           targetID: id, groupIDs: backup.participants.groupIDs)
        choices = [:]
        decisions = [:]
        notice = preview == nil ? "无法核对参与人，请重新扫描。" : nil
    }

    func choose(_ field: ContactCard.Field, _ value: String) {
        guard editable, preview?.options[field]?.contains(value) == true else { return }
        choices[field] = value
    }

    func decide(_ index: Int, _ decision: ContactMergePreview.Decision) {
        guard editable, preview?.additions.indices.contains(index) == true else { return }
        decisions[index] = decision
    }

    func review() {
        guard editable, let plan, let backup else { return }
        run(.confirm) {
            let page = try await self.worker.confirm(plan, backup: backup)
            try Task.checkCancellation()
            guard UIApplication.shared.applicationState == .active,
                  UIApplication.shared.isProtectedDataAvailable else { throw ContactMergeError.notReady }
            self.confirmation = page
        }
    }

    func execute(_ page: ContactConfirmation, storage: StorageModel) {
        guard !busy, confirmation?.id == page.id, plan == page.plan,
              UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable else { return }
        confirmation = nil
        changedDuringWrite = false
        run(.write) {
            defer { storage.refresh() }
            let report = await self.worker.execute(page)
            self.notice = report.message
            if report.state == .completed {
                self.clearSelection()
                self.catalog = nil
            } else if report.state == .unknown || self.changedDuringWrite {
                self.invalidate()
            }
        }
    }
}
