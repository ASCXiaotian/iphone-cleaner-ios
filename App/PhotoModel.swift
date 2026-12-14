import CleanerCore
import CryptoKit
import Photos
import PhotosUI
import SwiftUI

struct PhotoPreview: Identifiable {
    let id = UUID()
    let scan: PhotoScan
    let review: DeletionReview
}

@MainActor
final class PhotoModel: ObservableObject {
    @Published private(set) var access = PhotoAccess.current
    @Published private(set) var limitedEmpty = false
    @Published private(set) var requesting = false
    @Published private(set) var scan: PhotoScan?
    @Published private(set) var running: PhotoMode?
    @Published private(set) var completed = 0
    @Published private(set) var total = 0
    @Published private(set) var selection = Set<String>()
    @Published private(set) var estimate: PhotoEstimate?
    @Published private(set) var message: String?
    @Published private(set) var moved = false
    @Published private(set) var executing = false
    @Published private(set) var conversion: ConversionSession?
    @Published private(set) var interrupted: String?
    @Published var preview: PhotoPreview? {
        didSet {
            if oldValue != nil, preview == nil, !executing, message == nil {
                message = "已取消，保留原勾选。"
            }
        }
    }

    private let reader: any PhotoReading
    private let writer: any PhotoWriting
    private var observer: PhotoObserver?
    private var scanID = UUID()
    private var work: Task<Void, Never>?
    private var check: Task<PhotoCheck, Error>?
    private var commit: PhotoCommit?
    private var submitted = false
    private var active = true
    private var refreshMode: PhotoMode?
    private var retryIDs = Set<String>()

    init(reader: any PhotoReading = PhotoScanner(), writer: any PhotoWriting = PhotoWriter()) {
        self.reader = reader
        self.writer = writer
        interrupted = ConversionFiles.shared.recover()
    }

    deinit { observer?.stop() }

    func scene(_ phase: ScenePhase) {
        conversion?.scene(phase)
        active = phase == .active
        if active {
            refreshAccess()
            refreshIfNeeded()
        } else if phase == .background || (preview != nil && !submitted) {
            invalidate()
        }
    }

    private func refreshAccess() {
        let new = PhotoAccess.current
        if access != new {
            conversion?.revokeAccess()
            retryIDs = []
            access = new
            invalidate()
        }
        if new.readable, observer == nil {
            observer = PhotoObserver { [weak self] in
                guard let self else { return }
                self.invalidate()
                self.refreshAccess()
                self.refreshIfNeeded()
            }
        } else if !new.readable {
            observer?.stop()
            observer = nil
            refreshMode = nil
        }
        limitedEmpty = false
        if new == .limited {
            let stamp = observer?.current
            Task {
                let empty = await Task.detached(priority: .utility) {
                    let options = PHFetchOptions()
                    options.fetchLimit = 1
                    return PHAsset.fetchAssets(with: options).count == 0
                }.value
                if stamp == observer?.current, access == .limited { limitedEmpty = empty }
            }
        }
    }

    func authorize() {
        guard !requesting, PhotoAccess.current == .undecided else { refreshAccess(); return }
        requesting = true
        Task {
            _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            requesting = false
            refreshAccess()
        }
    }

    func manageLimited() {
        guard !requesting, !executing, PhotoAccess.current == .limited,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
              let controller = scene.windows.first(where: \.isKeyWindow)?.rootViewController else {
            message = "无法打开照片选择器，请在系统设置里管理所选照片。"
            return
        }
        requesting = true
        invalidate()
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: controller) { [weak self] _ in
            Task { @MainActor in
                self?.requesting = false
                self?.refreshAccess()
                self?.refreshIfNeeded()
            }
        }
    }

    private func invalidate() {
        if !submitted {
            if preview != nil || executing {
                message = "图库或权限已变化，确认已失效。请重新勾选并确认。"
                retryIDs = []
            }
            preview = nil
            commit?.invalidate()
            check?.cancel()
        }
        refreshMode = scan?.mode ?? running ?? refreshMode
        scanID = UUID()
        work?.cancel()
        work = nil
        running = nil
        scan = nil
        selection = []
        estimate = nil
    }

    private func refreshIfNeeded() {
        guard active, conversion == nil, !executing, !requesting, access.readable, let mode = refreshMode else { return }
        start(mode, keepNotice: true)
    }

    func start(_ mode: PhotoMode, keepNotice: Bool = false) {
        guard active, conversion == nil, !requesting, !executing else { return }
        refreshAccess()
        guard access.readable, let stamp = observer?.current else { return }
        invalidate()
        refreshMode = nil
        if !keepNotice { message = nil; moved = false; retryIDs = [] }
        completed = 0
        total = 0
        running = mode
        let token = scanID
        let limited = access == .limited
        work = Task { [self] in
            defer {
                if token == scanID { running = nil; work = nil }
            }
            do {
                let result = try await reader.scan(mode, revision: stamp, limited: limited) { [weak self] n, count in
                    guard let self, token == self.scanID else { return }
                    self.completed = n
                    self.total = count
                }
                guard token == scanID, stamp == observer?.current else { return }
                guard PhotoAccess.current == access else { refreshAccess(); return }
                scan = result
                let selectable = mode == .similar ? Set(result.groups.flatMap { $0.items.map(\.id) })
                    : Set(result.orderedRows.map(\.id))
                retryIDs.formIntersection(selectable)
                setSelection(retryIDs)
                if result.partial { message = "已停止。仅保留完成的批次，请按需重新扫描。" }
                if limited { limitedEmpty = result.visible.isEmpty }
            } catch {
                guard token == scanID else { return }
                if !keepNotice { message = Task.isCancelled ? "已取消扫描。" : "无法完成扫描，请检查权限并重试。" }
                else { message = (message ?? "") + "列表刷新未完成，请重试。" }
                refreshAccess()
            }
        }
    }

    func stop() { work?.cancel() }

    func acknowledgeInterruption() {
        guard conversion == nil, interrupted != nil else { return }
        do {
            try ConversionFiles.shared.acknowledge()
            interrupted = nil
        } catch { interrupted = "无法清除转换日志，请解锁设备并核对系统「照片」后重试。" }
    }

    func openConversion(_ row: PhotoRow, storage: StorageModel) {
        guard active, conversion == nil, preview == nil, !executing, !requesting, !storage.busy else { return }
        guard storage.history != nil, storage.history?.photoLog?.requiresAttention != true, interrupted == nil else {
            message = "请先到总览检查历史与未完成日志。"
            return
        }
        guard let scan, let observer, scan.revision == observer.current,
              access == PhotoAccess.current, access.readable,
              (scan.mode.isVideo || scan.mode == .livePhotos), scan.rows[row.id] == row else {
            message = "图库或权限已变化，请重新扫描。"
            return
        }
        moved = false
        message = nil
        conversion = ConversionSession(selected: row, scan: scan, observer: observer, storage: storage, writer: writer)
    }

    func closeConversion() {
        guard let conversion, conversion.stage == .finished else { return }
        message = conversion.message
        self.conversion = nil
        refreshAccess()
        refreshIfNeeded()
    }

    func cancelCheck() {
        guard executing, !submitted else { return }
        preview = nil
        commit?.invalidate()
        check?.cancel()
    }

    private func setSelection(_ ids: Set<String>) {
        selection = ids
        estimate = try? PhotoEstimate(ids.compactMap { scan?.rows[$0]?.item })
    }

    func select(_ ids: Set<String>) {
        guard !executing else { return }
        preview = nil
        retryIDs = []
        message = nil
        moved = false
        setSelection(ids)
    }

    func openReview() {
        guard !executing, conversion == nil else { return }
        guard let scan, scan.revision == observer?.current, access == PhotoAccess.current else {
            invalidate()
            message = "图库或权限已变化，请重新勾选并确认。"
            refreshAccess()
            refreshIfNeeded()
            return
        }
        do {
            let review = try scan.review(selection, at: Date())
            message = nil
            preview = PhotoPreview(scan: scan, review: review)
        } catch { message = "选择无效、项目超过 500 或体积合计溢出，请分批重新选择。" }
    }

    func execute(_ page: PhotoPreview, groups: [DeletionReview.FullGroupConfirmation],
                 batchConfirmed: Bool, storage: StorageModel) {
        guard !executing, preview?.id == page.id, active, let observer else { return }
        do {
            commit = try PhotoCommit(id: page.id, confirmed: page.review, groups: groups, visibleIDs: page.scan.visible,
                                     batchConfirmed: batchConfirmed)
        } catch {
            preview = nil
            message = "确认不完整，请重新复核。"
            return
        }
        executing = true
        retryIDs = []
        Task {
            let ids = page.review.selectedIDs
            let id = page.id
            let mode = page.scan.mode
            let targets = ids.sorted().map {
                Data(SHA256.hash(data: Data((page.id.uuidString + $0).utf8))).base64EncodedString()
            }
            do {
                let source: MeasurementSource = mode.filter == nil ? mode.source : .qualityPhotos
                try await storage.preparePhoto(id: page.id, source: source,
                                               estimate: page.review.summary.estimate, targets: targets)
            } catch {
                finish("前测或计划日志保存失败，未提交。请到总览检查历史与未完成日志。")
                return
            }
            do {
                guard preview?.id == page.id else { throw PhotoFailure.changed }
                let task = Task { try await reader.check(page.scan, ids: ids, date: page.review.referenceDate) }
                check = task
                let fresh = try await task.value
                check = nil
                guard active, UIApplication.shared.applicationState == .active,
                      preview?.id == page.id, selection == ids, self.observer === observer,
                      var gate = commit else { throw PhotoFailure.changed }
                try observer.ifCurrent(page.scan.revision) {
                    let writable = PhotoAccess.current == (page.scan.limited ? .limited : .full) &&
                        PHPhotoLibrary.shared().unavailabilityReason == nil &&
                        fresh.targets.allSatisfy { $0.sourceType == .typeUserLibrary && $0.canPerform(.delete) }
                    try gate.submit(current: fresh.review, visibleIDs: fresh.visible, writable: writable,
                                    targetIDs: fresh.targets.map(\.localIdentifier)) {
                        writer.move(fresh.targets) { status, text in
                            Task { @MainActor in
                                await self.complete(status, text: text, id: id, mode: mode, ids: ids, storage: storage)
                            }
                        }
                    }
                }
                commit = gate
                submitted = true
                preview = nil
            } catch {
                check = nil
                let cancelled = scan?.revision == observer.current && preview == nil && selection == ids
                if !cancelled { invalidate() }
                let note = await storage.settlePhoto(id: page.id, status: .cancelled)
                finish((cancelled ? "已取消，未提交。" : "候选、权限或图库发生变化，未提交。请重新勾选并确认。") + note)
            }
        }
    }

    private func complete(_ status: PhotoLog.Status, text: String, id: UUID, mode: PhotoMode, ids: Set<String>,
                          storage: StorageModel) async {
        guard commit?.consumeCompletion(id: id) == true else { return }
        let note = await storage.settlePhoto(id: id, status: status)
        moved = status == .moved
        if moved {
            invalidate()
            refreshMode = mode
        } else if PhotoAccess.current.readable {
            retryIDs = status.retrySelection(ids)
            if scan == nil { refreshMode = mode }
        }
        finish(text + note)
    }

    private func finish(_ text: String) {
        commit = nil
        submitted = false
        preview = nil
        executing = false
        message = text
        refreshAccess()
        refreshIfNeeded()
    }
}
