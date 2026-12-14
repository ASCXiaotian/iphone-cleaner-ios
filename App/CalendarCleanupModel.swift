import CleanerCore
import EventKit
import SwiftUI

@MainActor
final class CalendarCleanupModel: ObservableObject {
    enum Work { case permission, scan, deletion }

    @Published private(set) var permission = CalendarPermission.current
    @Published private(set) var age = CalendarWindow.Age.ninetyDays
    @Published private(set) var listing: CalendarListing?
    @Published private(set) var selected = Set<String>()
    @Published private(set) var invited = Set<String>()
    @Published private(set) var work: Work?
    @Published private(set) var stale = false
    @Published private(set) var notice: String?
    @Published private(set) var result: (page: CalendarConfirmation, receipt: CalendarReceipt)?
    @Published private(set) var pickerID: UUID?
    @Published var preview: CalendarConfirmation?

    private let worker = CalendarWorker()
    private var monitor: EKEventStore?
    private var task: Task<Void, Never>?
    private var operationID: UUID?

    var count: Int { selected.count + invited.count }
    private var scan: CalendarScan? { listing?.scan }
    var busy: Bool { work != nil || pickerID != nil || preview != nil }
    private var active: Bool {
        UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable
    }

    func refreshPermission() {
        let current = CalendarPermission.current
        if permission != current {
            invalidate()
            permission = current
            monitor = nil
        }
    }

    func requestAccess() {
        guard active, !busy, CalendarPermission.undecided else { return }
        work = .permission
        notice = nil
        task = Task {
            defer { endWork() }
            do {
                let granted = try await CalendarPermission.request()
                refreshPermission()
                if !granted || !permission.canReadAndDelete { notice = "未获得查看和删除日程的权限。" }
            } catch {
                refreshPermission()
                notice = "日历授权请求失败，请检查系统设置。"
            }
        }
    }

    func load(_ filter: CalendarWindow.Age) {
        refreshPermission()
        guard !busy, permission.canReadAndDelete, active else { return }
        let id = UUID()
        operationID = id
        pickerID = nil
        work = .scan
        notice = nil
        if monitor == nil { monitor = EKEventStore() }
        task = Task {
            defer { endWork() }
            do {
                let fresh = try await worker.scan(filter)
                try Task.checkCancellation()
                refreshPermission()
                guard operationID == id, active, fresh.scan.access == permission else { throw CancellationError() }
                age = filter
                listing = fresh
                selected.removeAll()
                invited.removeAll()
                result = nil
                stale = false
            } catch {
                refreshPermission()
                notice = CalendarReceipt.explanation(error)
            }
        }
    }

    func toggle(_ event: CalendarEvent) {
        guard !busy, !stale, active, permission.canReadAndDelete else { return }
        pickerID = nil
        notice = nil
        if event.isInvitation {
            if invited.remove(event.id) != nil { return }
        } else if selected.remove(event.id) != nil { return }
        guard count < DeletionReview.batchLimit else {
            notice = "每批最多 500 项，请分批勾选并分别确认。"
            return
        }
        if event.isInvitation { invited.insert(event.id) } else { selected.insert(event.id) }
    }

    private func review() throws -> CalendarReview {
        guard let scan, !stale, active, permission == CalendarPermission.current, scan.access == permission,
              scan.window.age == age else { throw CalendarReview.Rejection.changedSinceConfirmation }
        let review = try CalendarReview(scan: scan, selectedIDs: Array(selected), manualInvitationIDs: Array(invited))
        try review.validateWindow(now: Date(), timeZone: .current)
        return review
    }

    func chooseFolder() {
        guard !busy else { return }
        do {
            _ = try review()
            notice = nil
            pickerID = UUID()
        } catch { invalidate() }
    }

    func closePicker(_ id: UUID, url: URL?) {
        guard id == pickerID, work == nil, preview == nil else { return }
        pickerID = nil
        guard let url, url.isFileURL else {
            notice = "未能选择备份文件夹，已取消。"
            return
        }
        do {
            preview = CalendarConfirmation(review: try review(), directory: BackupDirectory(url: url))
        } catch { invalidate() }
    }

    func execute(_ page: CalendarConfirmation, storage: StorageModel) {
        guard preview?.id == page.id, pickerID == nil, work == nil else { return }
        guard (try? review()) == page.review else { invalidate(); return }
        preview = nil
        work = .deletion
        operationID = page.id
        result = nil
        notice = nil
        task = Task {
            defer {
                endWork()
                refreshPermission()
                storage.refresh()
            }
            do {
                let receipt = try await worker.execute(page)
                guard operationID == page.id, receipt.id == page.id else {
                    notice = "回执不匹配，状态未知。请到空间总览核对。"
                    stale = true
                    return
                }
                result = (page, receipt)
                for (event, state) in zip(page.review.selected, receipt.states) where state == .completed {
                    selected.remove(event.id)
                    invited.remove(event.id)
                }
                stale = true
                notice = nil
            } catch {
                stale = true
                notice = CalendarReceipt.explanation(error)
            }
        }
    }

    func cancel() {
        task?.cancel()
    }

    func leaveForeground() {
        if preview != nil { notice = "确认已失效，请重新确认。" }
        preview = nil
        pickerID = nil
        if work != .permission { cancel() }
    }

    func invalidate() {
        guard (scan != nil && !stale) || work == .scan else { return }
        leaveForeground()
        stale = true
        notice = "数据或权限发生变化，请重新扫描并确认。"
    }

    private func endWork() {
        task = nil
        operationID = nil
        work = nil
    }
}
