import CleanerCore
import CryptoKit
import Photos
import SwiftUI

/// 一个 sheet 独占一次操作。图库通知可以清空原列表，但不能撤销已经提交的系统请求。
@MainActor
final class ConversionSession: ObservableObject, Identifiable {
    enum Stage: Equatable {
        case ready, preflight, exporting, checking, writing, reading
        case compare, checkingPair, confirm, second, preparingRemoval, removing, settling, finished
    }

    let id = UUID()
    let selected: PhotoRow
    let limited: Bool
    let live: Bool
    @Published private(set) var stage = Stage.ready
    @Published private(set) var message: String?
    @Published var quality = VideoQuality.balanced
    private(set) var saved: ConversionAsset?
    private(set) var original: ConversionAsset?
    private(set) var copyBytes: UInt64?
    private(set) var plan: DeletionReview?

    private let mode: PhotoMode
    private let scope: ConversionScope
    private let initialRevision: UUID
    private let observer: PhotoObserver
    private let library: any ConversionLibraryAccess
    private let writer: any PhotoWriting
    private let storage: StorageModel
    private let media = ConversionMedia()
    private let files = ConversionFiles.shared
    private var log: ConversionLog
    private var before: SpaceSnapshot?
    private var review: ConversionReview?
    private var confirmationRevision: UUID?
    private var gate: PhotoCommit?
    private var task: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var background = UIBackgroundTaskIdentifier.invalid
    private var interruption: String?
    private var accessChanged = false
    private var active = true

    init(selected: PhotoRow, scan: PhotoScan, observer: PhotoObserver, storage: StorageModel,
         writer: any PhotoWriting, library: any ConversionLibraryAccess = ConversionLibrary()) {
        self.selected = selected
        mode = scan.mode
        limited = scan.limited
        live = scan.mode == .livePhotos
        initialRevision = scan.revision
        scope = ConversionScope(visible: scan.visible, limited: scan.limited, revision: scan.revision)
        self.observer = observer
        self.storage = storage
        self.writer = writer
        self.library = library
        log = ConversionLog(id: id, original: selected.id, live: scan.mode == .livePhotos)
    }

    var canCancel: Bool {
        interruption == nil && [.ready, .preflight, .exporting, .checking].contains(stage) &&
            (review?.canCancel ?? true)
    }

    func scene(_ phase: ScenePhase) {
        active = phase == .active
        if !active {
            // 不能靠回到前台恢复破坏性确认。系统删除框出现时已经提交，只等回执。
            confirmationRevision = nil
            if stage == .confirm || stage == .second { keep("离开前台，删除确认已失效。") }
        }
        if active && PhotoAccess.current != (limited ? .limited : .full) { revokeAccess() }
    }

    func revokeAccess() {
        accessChanged = true
        confirmationRevision = nil
        if canCancel { interrupt("照片权限已变化，已停止。") }
        else if [.compare, .confirm, .second].contains(stage) { keep("照片权限已变化，未删除。") }
    }

    private func requireAccess() throws {
        guard !accessChanged, PhotoAccess.current == (limited ? .limited : .full),
              PHPhotoLibrary.shared().unavailabilityReason == nil else { throw PhotoFailure.changed }
    }

    private func endBackground() {
        if background != .invalid {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
    }

    private func watch(_ expected: Stage, seconds: UInt64) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) } catch { return }
            guard let self, self.stage == expected else { return }
            if expected == .writing || expected == .removing {
                // 超时不等于失败。系统仍可能正在移动文件，禁止清扫、重试和提前结算。
                self.message = self.log.notice + "仍在等待系统回执，请勿重复操作。"
            } else {
                self.interrupt("处理超时，已停止。")
            }
        }
    }

    private func interrupt(_ text: String) {
        if stage == .ready { finish(text); return }
        guard canCancel || stage == .reading else { return }
        interruption = text
        message = "正在停止…"
        if review?.canCancel == true { try? review?.cancel() }
        task?.cancel()
    }

    func cancel() {
        guard canCancel else { return }
        interrupt("已取消。")
    }

    func start() {
        guard stage == .ready, active else { return }
        stage = .preflight
        background = UIApplication.shared.beginBackgroundTask(withName: "保存相册副本") { [weak self] in
            self?.interrupt("系统中断了处理。")
            self?.endBackground()
        }
        guard background != .invalid else { finish("无法申请后台时间，未开始。"); return }
        watch(.preflight, seconds: 300)
        task = Task {
            do { try await exportAndSubmit() }
            catch { finish(interruption ?? errorText(error)) }
        }
    }

    private func validateScope(copyID: String? = nil) async throws -> Set<String> {
        try requireAccess()
        let visible = try await library.visibleIDs()
        try requireAccess()
        try scope.validate(visible: visible, limited: PhotoAccess.current == .limited,
                           original: selected.id, saved: copyID)
        return visible
    }

    private func currentOriginal() throws -> ConversionAsset {
        let asset = try library.fetch(selected.id, mode: mode, location: .local)
        guard let original, asset.sameVersion(as: original) else { throw PhotoFailure.changed }
        return asset
    }

    private func exportAndSubmit() async throws {
        try requireAccess()
        guard initialRevision == observer.current else { throw PhotoFailure.changed }
        let source = try library.fetch(selected.id, mode: mode, location: selected.item.location)
        guard source.row == selected else { throw PhotoFailure.changed }
        guard let bytes = selected.item.sizeBytes.flatMap(Int64.init(exactly:)), bytes > 0 else {
            throw ConversionReview.Failure.invalidInput
        }
        try await media.requireLocal(source.asset)
        let input = try await media.prepare(source.asset)
        try Task.checkCancellation()
        let sample = try DataVolume().read()
        before = sample
        review = try ConversionReview(original: selected.identity(), media: input.media, features: input.features,
                                      originalBytes: bytes, location: .local, shouldMoveFile: true,
                                      availableBytes: sample.availableBytes, expected: input.geometry,
                                      authorizationRevision: scope.revision)
        try requireAccess()
        guard initialRevision == observer.current else { throw PhotoFailure.changed }
        original = try library.fetch(selected.id, mode: mode, location: .local)
        guard try library.fetch(selected.id, mode: mode, location: selected.item.location).row == selected
        else { throw PhotoFailure.changed }
        let url = try files.begin(log)
        stage = .exporting
        watch(.exporting, seconds: 1_800)
        try await media.export(input, to: url, quality: quality)
        try Task.checkCancellation()
        stage = .checking
        watch(.checking, seconds: 300)
        let output = try await media.inspect(url, live: live)
        try Task.checkCancellation()
        guard output.bytes > 0, var checked = review else { throw ConversionReview.Failure.invalidExport }
        try checked.checkExport(output.evidence, videoGeometry: live ? nil : output.geometry)
        review = checked
        copyBytes = UInt64(output.bytes)
        try await media.requireLocal(currentOriginal().asset)
        _ = try await validateScope()
        try Task.checkCancellation()
        log.stage = .writing
        try files.save(log)
        try observer.ifCurrent(initialRevision) {
            try requireAccess()
            let fresh = try currentOriginal()
            try Task.checkCancellation()
            guard canCancel, var gate = review else { throw PhotoFailure.changed }
            // #7 P2：从 submitWrite 到 performChanges 不挂起、不排队。回调只能在主线程消费。
            try gate.submitWrite()
            library.save(url, original: fresh.asset, move: gate.shouldMoveFile) { result, reason in
                Task { @MainActor in self.written(result, reason: reason) }
            }
            review = gate
            stage = .writing
        }
        watch(.writing, seconds: 90)
    }

    private func written(_ result: ConversionReview.WriteResult, reason: String?) {
        guard stage == .writing, var gate = review else { return }
        do { try gate.recordWrite(result) } catch { return }
        review = gate
        stage = .settling
        message = nil
        switch result {
        case .failed: finish("写入失败。" + (reason ?? "系统未完成请求。"))
        case .unknown: finish(log.notice)
        case .saved(let placeholder):
            log.stage = .saved
            log.copy = placeholder
            do { try files.save(log) }
            catch { finish("副本已写入，但日志保存失败。"); return }
            stage = .reading
            watch(.reading, seconds: 300)
            task = Task {
                do { try await verify(placeholder) }
                catch { finish(interruption ?? "回读未通过。") }
            }
        }
    }

    private func currentCopy(_ id: String) throws -> ConversionAsset {
        try library.fetch(id, mode: live ? nil : .videos, location: .local)
    }

    private func verify(_ placeholder: String?) async throws {
        try requireAccess()
        guard let placeholder, !placeholder.isEmpty, placeholder != selected.id else {
            throw ConversionReview.Failure.invalidCopy
        }
        let candidate = try currentCopy(placeholder)
        let decoded = try await media.readBack(candidate.asset, live: live)
        _ = try await validateScope(copyID: placeholder)
        try Task.checkCancellation()
        let source = try currentOriginal()
        let fresh = try currentCopy(placeholder)
        guard candidate.sameVersion(as: fresh), var gate = review else { throw PhotoFailure.changed }
        try gate.verifySaved(metadataPreserved: fresh.preservesMetadata(of: source.asset),
                             reloaded: fresh.row.identity(), type: decoded.media,
                             decodable: true, geometry: decoded.geometry)
        review = gate
        saved = fresh
        endBackground()
        deadline?.cancel()
        stage = .compare
    }

    func keep(_ text: String = "") {
        guard [.compare, .confirm, .second].contains(stage) else { return }
        finish(text)
    }

    private func pair() throws -> (ConversionAsset, ConversionAsset) {
        try requireAccess()
        guard active, UIApplication.shared.applicationState == .active, let saved else { throw PhotoFailure.changed }
        let original = try currentOriginal()
        let copy = try currentCopy(saved.row.id)
        guard copy.sameVersion(as: saved), copy.preservesMetadata(of: original.asset)
        else { throw PhotoFailure.changed }
        return (original, copy)
    }

    private func deletion(_ source: ConversionAsset, at date: Date) throws -> DeletionReview {
        guard let list = mode.list else { throw PhotoFailure.changed }
        return try DeletionReview(list: list, items: [source.row.item], selectedIDs: [selected.id],
                                  referenceDate: date, authorizationRevision: scope.revision)
    }

    func openRemoval() {
        guard stage == .compare, active, saved != nil else { return }
        stage = .checkingPair
        task = Task {
            do {
                let (source, copy) = try pair()
                try await media.requireLocal(source.asset)
                // 自身新增可能先于或迟于回执。只在尚未出确认页时采纳通过全范围及双版本复核的新代次。
                let revision = observer.current
                _ = try await validateScope(copyID: copy.row.id)
                let (fresh, _) = try pair()
                guard revision == observer.current else { throw PhotoFailure.changed }
                plan = try deletion(fresh, at: Date())
                confirmationRevision = revision
                stage = .confirm
            } catch { finish("无法核实两份资产或授权范围，未提交删除。") }
        }
    }

    func nextConfirmation() {
        guard stage == .confirm, plan?.summary.needsBatchConfirmation == true else { return }
        stage = .second
    }

    func confirm(second: Bool) {
        guard let plan, second == plan.summary.needsBatchConfirmation,
              stage == (second ? .second : .confirm) else { return }
        stage = .preparingRemoval
        task = Task {
            do { try await prepareRemoval(plan, second: second) }
            catch { finish("删除复核或操作日志保存失败，未提交删除。请到总览核对。") }
        }
    }

    func back() {
        if stage == .second { stage = .confirm }
    }

    private func prepareRemoval(_ plan: DeletionReview, second: Bool) async throws {
        guard let stamp = confirmationRevision, stamp == observer.current, let saved,
              let before, let copyBytes else { throw PhotoFailure.changed }
        let (source, copy) = try pair()
        let ids = try await validateScope(copyID: copy.row.id)
        var commit = try PhotoCommit(id: id, confirmed: plan, groups: [], visibleIDs: ids, batchConfirmed: second)
        let net = try PhotoEstimate([source.row.item], subtractingCopy: copyBytes)
        let hash = Data(SHA256.hash(data: Data((id.uuidString + selected.id).utf8))).base64EncodedString()
        try await storage.preparePhoto(id: id, source: live ? .livePhotos : .videoCompression,
                                       estimate: net, targets: [hash], before: before)
        do {
            try await media.requireLocal(source.asset)
            // 最后再离线读取副本，防止已失去可用副本时移走原件。
            let decoded = try await media.readBack(saved.asset, live: live)
            let visible = try await validateScope(copyID: copy.row.id)
            log.stage = .removing
            try files.save(log)
            try observer.ifCurrent(stamp) {
                guard confirmationRevision == stamp, var checked = review else { throw PhotoFailure.changed }
                let (fresh, stillSaved) = try pair()
                let latest = try deletion(fresh, at: plan.referenceDate)
                try checked.removeOriginal(gate: &commit, current: latest, visible: visible,
                                           original: fresh.row.identity(), copy: stillSaved.row.identity(),
                                           decoded: decoded,
                                           writable: fresh.asset.canPerform(.delete)) {
                    writer.move([fresh.asset]) { status, text in
                        Task { @MainActor in await self.removed(status, text: text) }
                    }
                }
                review = checked
                gate = commit
                stage = .removing
            }
            watch(.removing, seconds: 90)
        } catch {
            let note = await storage.settlePhoto(id: id, status: .cancelled)
            finish("复核或日志未通过，确认已失效，未提交删除。" + note)
        }
    }

    private func removed(_ status: PhotoLog.Status, text: String) async {
        guard stage == .removing, gate?.consumeCompletion(id: id) == true else { return }
        stage = .settling
        deadline?.cancel()
        let moved = status == .moved
        log.stage = moved ? .moved : .saved
        var note = ""
        do { try files.save(log) } catch { note = "转换结果日志保存失败。" }
        note += await storage.settlePhoto(id: id, status: status)
        finish((moved ? "" : text) + note, moved: moved)
    }

    private func finish(_ text: String, moved: Bool? = nil) {
        guard ![.writing, .removing, .finished].contains(stage) else { return }
        deadline?.cancel()
        endBackground()
        let (cleanup, issue) = files.finish(log)
        let outcome = try? review?.finish(systemMoved: moved, cleanup: cleanup)
        var lines = [text]
        switch outcome?.original {
        case .movedToRecentlyDeleted: lines += ["原件已移入「最近删除」。", PhotoNotice.destination]
        case .unknown: lines.append("原件移入回执未知，请到系统「照片」核对。")
        case .retained, nil:
            switch outcome?.copy {
            case .verified: lines.append("副本已在相册，原件还在。")
            case .retainedUnverified:
                lines.append("原件已保留。" + (live ? "静态图" : "副本") + "可能有问题，可在照片里自行删除。")
            case .unknown: lines.append("原件已保留。请到系统「照片」核对写入结果。")
            case .notWritten, nil: lines.append("原件已保留。")
            }
        }
        if case let .failed(reason) = cleanup { lines.append("临时文件清理失败：" + reason) }
        lines.append(issue)
        message = lines.filter { !$0.isEmpty }.joined(separator: "\n")
        stage = .finished
        task = nil
    }

    private func errorText(_ error: Error) -> String {
        switch error {
        case ConversionReview.Failure.originalNotLocal:
            return "原件不在这台手机上，这一版不下载原件来" + (live ? "导出静态图。" : "压缩。") + "原件没有改动。"
        case ConversionReview.Failure.insufficientSavings:
            return "压缩收益不足。新文件没有比原件至少小 10%，所以没有写入相册。原件没有改动。"
        case ConversionReview.Failure.unsupportedFeatures:
            return "这支视频带有 HDR、杜比视界、慢动作或电影效果。这一版无法保留这些效果，已跳过压缩。原件没有改动。"
        case ConversionReview.Failure.insufficientSpace:
            return "可用空间不够，还不能" + (live ? "导出静态图。" : "压缩。") + "需要至少原件大小的 1.5 倍，再加 200MB。原件没有改动。"
        case ConversionReview.Failure.invalidInput:
            return live ? "无法核实 Live Photo 的原件大小或尺寸。" : "读不到这支视频的大小，不能压缩，也无法确认能省下多少空间。原件没有改动。"
        case is PhotoFailure, is DeletionReview.Rejection: return "图库、照片权限或原件有变化，请重新扫描。"
        default: return "未写入相册。导出、校验或日志保存失败。" + error.localizedDescription
        }
    }
}
