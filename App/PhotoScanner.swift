import CleanerCore
import Photos
import Vision

enum PhotoMode: String, Identifiable {
    case screenshots, recordings, videos, similar, blurry, dark, livePhotos
    var id: Self { self }
    var source: MeasurementSource {
        switch self {
        case .screenshots: return .screenshots
        case .videos: return .largeVideos
        case .recordings: return .screenRecordings
        case .blurry: return .blurryPhotos
        case .dark: return .darkPhotos
        case .similar: return .similarPhotos
        case .livePhotos: return .livePhotos
        }
    }
    var list: DeletionReview.ListKind? {
        switch self {
        case .screenshots: return .screenshots
        case .videos: return .largeVideos
        case .recordings: return .screenRecordings
        case .blurry: return .blurryPhotos
        case .dark: return .darkPhotos
        case .similar: return nil
        case .livePhotos: return .livePhotos
        }
    }
    var isVideo: Bool { list?.mediaKind == .video }
    var filter: PhotoQuality.Filter? {
        switch self {
        case .blurry: return .blurry
        case .dark: return .dark
        default: return nil
        }
    }
    var title: String { source.title }

    // 初次列举、重读和提交前快照使用同一套系统类型检查。
    fileprivate func matches(_ asset: PHAsset) -> Bool {
        guard asset.mediaType == (isVideo ? .video : .image) else { return false }
        switch self {
        case .recordings: return asset.mediaSubtypes.contains(.videoScreenRecording)
        case .screenshots:
            return asset.mediaSubtypes.contains(.photoScreenshot) && !asset.mediaSubtypes.contains(.photoLive)
        case .livePhotos: return asset.mediaSubtypes.contains(.photoLive)
        default: return true
        }
    }
}

enum PhotoFailure: Error { case changed, unavailable, duplicate }

struct PhotoRow: Identifiable, Equatable {
    let item: MediaItem
    let width: Int
    let height: Int
    let duration: TimeInterval
    let quality: PhotoQuality?
    var id: String { item.id }
}

struct PhotoScan {
    let mode: PhotoMode
    let revision: UUID
    let limited: Bool
    let visible: Set<String>
    let orderedIDs: [String]
    var rows: [String: PhotoRow] = [:]
    var groups: [MediaGroup] = []
    var processed = 0
    var skipped = 0
    var excluded = 0
    var partial = false
    var orderedRows: [PhotoRow] = []
    // 命中和未评分各自按拍摄时间排序。未评分项也可手选，保留在同一份复核列表的末尾。
    var unscoredCount = 0
    var matches: ArraySlice<PhotoRow> { orderedRows.dropLast(unscoredCount) }
    var unscored: ArraySlice<PhotoRow> { orderedRows.suffix(unscoredCount) }
    var bySize: [PhotoRow] = []
    var estimate: PhotoEstimate?

    func review(_ ids: Set<String>, at date: Date) throws -> DeletionReview {
        let scope = revision.uuidString + (limited ? "-limited" : "-full")
        guard let list = mode.list else {
            return try DeletionReview(groups: groups, selectedIDs: Array(ids), referenceDate: date,
                                      authorizationRevision: scope)
        }
        // rows 还包含筛掉的输入，只有实际展示的候选能进入计划。复核取重读后的值。
        return try DeletionReview(list: list, items: orderedRows.compactMap { rows[$0.id]?.item },
                                  selectedIDs: Array(ids),
                                  referenceDate: date, authorizationRevision: scope)
    }
}

struct PhotoCheck {
    let visible: Set<String>
    let review: DeletionReview
    let targets: [PHAsset]
}

protocol PhotoReading {
    func scan(_ mode: PhotoMode, revision: UUID, limited: Bool,
              progress: @escaping @MainActor (Int, Int) -> Void) async throws -> PhotoScan
    func check(_ scan: PhotoScan, ids: Set<String>, date: Date) async throws -> PhotoCheck
}

struct PhotoScanner: PhotoReading {
    private struct Catalog {
        let visible: Set<String>
        let result: PHFetchResult<PHAsset>
        let ids: [String]
        let indexes: [String: Int]

        func asset(_ id: String) throws -> PHAsset {
            guard let index = indexes[id] else { throw PhotoFailure.changed }
            return result.object(at: index)
        }
    }

    private func catalog(_ mode: PhotoMode, limited: Bool) throws -> Catalog {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == (limited ? .limited : .authorized) else { throw PhotoFailure.changed }
        guard PHPhotoLibrary.shared().unavailabilityReason == nil else { throw PhotoFailure.unavailable }
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        let all = PHAsset.fetchAssets(with: options)
        var visible = Set<String>()
        for index in 0..<all.count {
            try Task.checkCancellation()
            visible.insert(autoreleasepool { all.object(at: index).localIdentifier })
        }
        let result: PHFetchResult<PHAsset>
        if mode == .screenshots {
            let albums = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumScreenshots,
                                                                   options: nil)
            if let album = albums.firstObject {
                result = PHAsset.fetchAssets(in: album, options: options)
            } else {
                // 有限访问可能不返回智能相簿。回退仍须系统截图子类型，不靠文件名猜测。
                result = PHAsset.fetchAssets(with: .image, options: options)
            }
        } else {
            result = PHAsset.fetchAssets(with: mode.isVideo ? .video : .image, options: options)
        }
        var indexes: [String: Int] = [:]
        var keys: [MediaItem] = []
        for index in 0..<result.count {
            try Task.checkCancellation()
            try autoreleasepool {
                let asset = result.object(at: index)
                guard mode.matches(asset), asset.creationDate?.timeIntervalSinceReferenceDate.isFinite != false
                else { return }
                let id = asset.localIdentifier
                guard visible.contains(id) else { throw PhotoFailure.changed }
                guard indexes.updateValue(index, forKey: id) == nil else { throw PhotoFailure.duplicate }
                keys.append(MediaItem(id: id, creationDate: asset.creationDate))
            }
        }
        return Catalog(visible: visible, result: result, ids: keys.sorted(by: PhotoFacts.newer).map(\.id),
                       indexes: indexes)
    }

    static func role(_ resource: PHAssetResource) -> PhotoFacts.Resource {
        switch resource.type {
        case .photo: return .photo
        case .video: return .video
        case .alternatePhoto: return .alternate
        case .pairedVideo: return .paired
        case .adjustmentBasePhoto, .adjustmentBaseVideo, .adjustmentBasePairedVideo, .adjustmentData,
             .fullSizePhoto, .fullSizeVideo, .fullSizePairedVideo: return .derivative
        default: return .unsupported
        }
    }

    private struct Source {
        let asset: PHAsset
        let mode: PhotoMode?
        let resources: [PHAssetResource]
        let indexes: [Int]?

        // nil 只供全尺寸静态副本复验，不冒充截图、分段候选或 Live Photo。
        init?(_ asset: PHAsset, mode: PhotoMode?) {
            let matches = mode?.matches(asset) ?? (asset.mediaType == .image && !asset.mediaSubtypes.contains(.photoLive))
            guard matches, asset.sourceType == .typeUserLibrary,
                  !asset.isHidden, asset.canPerform(.delete),
                  asset.creationDate?.timeIntervalSinceReferenceDate.isFinite != false,
                  asset.modificationDate?.timeIntervalSinceReferenceDate.isFinite != false,
                  asset.duration.isFinite, asset.duration >= 0 else { return nil }
            self.asset = asset
            self.mode = mode
            resources = PHAssetResource.assetResources(for: asset)
            indexes = PhotoFacts.originals(resources.map(PhotoScanner.role), video: asset.mediaType == .video,
                                           live: asset.mediaSubtypes.contains(.photoLive))
        }
    }

    private func row(_ asset: PHAsset, mode: PhotoMode) async -> PhotoRow? {
        guard let source = Source(asset, mode: mode) else { return nil }
        // 取不到缩略图不能推断原件仅在云端。未评分项也要独立核实位置，供删除复核。
        let location = await OfflineMedia.location(asset, singleOriginal: source.indexes?.count == 1)
        guard !Task.isCancelled else { return nil }
        let quality = mode.filter == nil || location == .cloud ? nil : await OfflineMedia.quality(asset)
        return snapshot(source, location: location, quality: quality)
    }

    func snapshot(_ asset: PHAsset, mode: PhotoMode?, location: MediaItem.Location,
                  quality: PhotoQuality? = nil) -> PhotoRow? {
        guard let source = Source(asset, mode: mode) else { return nil }
        return snapshot(source, location: location, quality: quality)
    }

    private func snapshot(_ source: Source, location: MediaItem.Location, quality: PhotoQuality?) -> PhotoRow? {
        let asset = source.asset
        let mode = source.mode
        let resources = source.resources
        let sizes = resources.map { PhotoFacts.bytes(CleanerResourceSize($0)) }
        let bytes = source.indexes.flatMap { values in PhotoFacts.total(values.map { sizes[$0] }) }
        // 公开元数据组成可重读版本。保留每个资源的角色及缺失位，不能只比总字节。
        let parts = resources.indices.map { i -> String in
            let r = resources[i]
            let size = sizes[i].map { String($0) } ?? "?"
            return "\(r.type.rawValue):\(r.pixelWidth)x\(r.pixelHeight):\(size):\(r.uniformTypeIdentifier)"
        }.sorted().joined(separator: "|")
        // 元数据变化也会更新修改时间，仅对确有调整的项目用它近似编辑时间。
        let edit = asset.hasAdjustments ? asset.modificationDate : nil
        let modified = asset.modificationDate.map { String($0.timeIntervalSinceReferenceDate.bitPattern) } ?? "?"
        let version = "\(modified):\(asset.mediaSubtypes.rawValue):\(asset.pixelWidth)x\(asset.pixelHeight)" +
            ":\(asset.duration.bitPattern):\(asset.burstIdentifier ?? "-"):\(parts)"
        let (pixels, overflow) = UInt64(clamping: asset.pixelWidth)
            .multipliedReportingOverflow(by: UInt64(clamping: asset.pixelHeight))
        guard !overflow else { return nil }
        let item = MediaItem(id: asset.localIdentifier, kind: asset.mediaType == .video ? .video : .photo,
                             isFavorite: asset.isFavorite, isEdited: asset.hasAdjustments,
                             editDate: edit, creationDate: asset.creationDate,
                             pixelCount: pixels,
                             source: .unclassifiedLibrary, canDelete: true, version: version,
                             sizeBytes: bytes, location: location, visionCandidate: mode == .similar)
        return PhotoRow(item: item, width: asset.pixelWidth, height: asset.pixelHeight,
                        duration: asset.duration, quality: quality)
    }

    func scan(_ mode: PhotoMode, revision: UUID, limited: Bool,
              progress: @escaping @MainActor (Int, Int) -> Void) async throws -> PhotoScan {
        let catalog = try catalog(mode, limited: limited)
        let ids = catalog.ids
        var scan = PhotoScan(mode: mode, revision: revision, limited: limited,
                             visible: catalog.visible, orderedIDs: ids)
        await progress(0, ids.count)
        let limit = MediaGrouping.visionBatchLimit
        // 按拍摄时间和 ID 固定批次。每次只保留这一批的特征，取消只发布完整批。
        batches: for offset in stride(from: 0, to: ids.count, by: limit) {
            let batch = ids[offset..<min(offset + limit, ids.count)]
            var prints: [String: VNFeaturePrintObservation] = [:]
            var rows: [PhotoRow] = []
            var skipped = 0
            for (offsetInBatch, id) in batch.enumerated() {
                if Task.isCancelled { scan.partial = true; break batches }
                let asset = try catalog.asset(id)
                if let candidate = await row(asset, mode: mode) {
                    rows.append(candidate)
                    if mode == .similar {
                        if let feature = await OfflineMedia.feature(asset) { prints[id] = feature }
                        else { skipped += 1 }
                    }
                }
                if Task.isCancelled { scan.partial = true; break batches }
                if (offsetInBatch + 1).isMultiple(of: 4) {
                    await progress(scan.processed + offsetInBatch + 1, ids.count)
                }
            }
            if mode == .similar {
                var failed = Set<String>()
                let groups = try MediaGrouping.visionGroups(rows.map(\.item)) { a, b in
                    guard let lhs = prints[a], let rhs = prints[b] else { return nil }
                    var distance: Float = 0
                    do { try lhs.computeDistance(&distance, to: rhs); return distance }
                    catch { failed.insert(a); failed.insert(b); return nil }
                }
                scan.groups += groups
                scan.skipped += skipped + failed.count
            }
            for row in rows { scan.rows[row.id] = row }
            scan.processed += batch.count
            scan.excluded += batch.count - rows.count
            await progress(scan.processed, ids.count)
        }
        if let filter = mode.filter {
            let measured = scan.rows.compactMapValues(\.quality)
            // 阈值仍由 Core 判定。展示沿用目录的新旧顺序，不按分数排序。
            let hits = Set(try filter.candidates(scan.rows.values.map(\.item), measured: measured).map(\.id))
            scan.orderedRows = ids.compactMap { hits.contains($0) ? scan.rows[$0] : nil }
            for id in ids {
                if let row = scan.rows[id], row.quality == nil {
                    scan.orderedRows.append(row)
                    scan.unscoredCount += 1
                }
            }
        } else {
            scan.orderedRows = ids.compactMap { scan.rows[$0] }
            if mode.isVideo || mode == .screenshots {
                scan.bySize = scan.orderedRows.sorted { PhotoFacts.larger($0.item, $1.item) }
            }
        }
        scan.estimate = try? PhotoEstimate(scan.matches.map(\.item))
        return scan
    }

    func check(_ scan: PhotoScan, ids: Set<String>, date: Date) async throws -> PhotoCheck {
        // 复查所有候选的原件位置，包括未选中项。耗时请求结束后再取最新元数据与提交对象。
        let candidates = try scan.review(ids, at: date).candidates
        // 缩略图可用性也会变化。重算所有已处理的合格输入，防止漏掉新入选项。
        let inputs = scan.mode.filter == nil ? candidates.map(\.id) : Array(scan.rows.keys)
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        let current = PHAsset.fetchAssets(withLocalIdentifiers: inputs, options: options)
        guard current.count == inputs.count else { throw PhotoFailure.changed }
        for index in 0..<current.count {
            try Task.checkCancellation()
            let asset = current.object(at: index)
            guard let fresh = await row(asset, mode: scan.mode), fresh == scan.rows[fresh.id]
            else { throw PhotoFailure.changed }
        }
        let latest = try catalog(scan.mode, limited: scan.limited)
        guard latest.visible == scan.visible, latest.ids == scan.orderedIDs else { throw PhotoFailure.changed }
        var targets: [PHAsset] = []
        var refreshed = scan
        for id in latest.ids.prefix(scan.processed) {
            try Task.checkCancellation()
            let asset = try latest.asset(id)
            let prior = scan.rows[id]
            let fresh = snapshot(asset, mode: scan.mode, location: prior?.item.location ?? .unknown,
                                 quality: prior?.quality)
            guard fresh == prior else { throw PhotoFailure.changed }
            refreshed.rows[id] = fresh
            if ids.contains(id), fresh != nil { targets.append(asset) }
        }
        // 每一批的输入、版本和顺序均相同才能复用 Vision 的分组，绝不展平。
        return try PhotoCheck(visible: latest.visible, review: refreshed.review(ids, at: date), targets: targets)
    }
}
