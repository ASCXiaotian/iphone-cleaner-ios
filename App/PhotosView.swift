import CleanerCore
import Photos
import SwiftUI

private extension PhotoMode {
    var pageTitle: String {
        switch self {
        case .blurry, .dark: return "模糊与过暗照片"
        case .livePhotos: return "Live Photo 瘦身"
        default: return title
        }
    }
    var icon: String {
        switch self {
        case .screenshots: return "iphone"
        case .videos: return "video"
        case .recordings: return "record.circle"
        case .blurry, .dark: return "camera.filters"
        case .similar: return "square.on.square"
        case .livePhotos: return "livephoto"
        }
    }
    var empty: String {
        switch self {
        case .screenshots: return "没有发现截图。"
        case .videos: return "没有发现视频。"
        case .recordings: return "没有发现录屏。"
        case .blurry, .dark: return "没有发现模糊或过暗的照片。"
        case .similar: return "没有发现相似照片。"
        case .livePhotos: return "没有发现 Live Photo。"
        }
    }
    var conversionTitle: String? {
        switch self {
        case .videos, .recordings: return "压缩"
        case .livePhotos: return "导出静态图"
        default: return nil
        }
    }
}

private extension PhotoAccess {
    var label: String {
        switch self {
        case .undecided: return "尚未授权"
        case .restricted: return "设备限制访问"
        case .denied: return "未允许访问"
        case .limited: return "部分授权"
        case .full: return "全部允许"
        }
    }
}

struct EstimateLabel: View {
    let estimate: PhotoEstimate

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let known = estimate.knownBytes { Text("已知原件合计约 " + SpaceFormat.size(known)) }
            if estimate.unknownSizeCount > 0 { Text("\(estimate.unknownSizeCount) 项大小未知，未计入体积。") }
            Text("本机 \(estimate.localCount) · 仅云端 \(estimate.cloudCount) · 位置未知 \(estimate.uncertainCount)")
            if let bytes = estimate.localBytes {
                Text("本机预计释放约 " + SpaceFormat.size(bytes))
            } else {
                Text("本机预计释放未知")
            }
            Text("只计入已确认在本机且大小已知的原件。实际可用空间可能不变或减少。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct PhotoSummarySection: View {
    @EnvironmentObject private var photos: PhotoModel

    var body: some View {
        Section("相册估算") {
            if !photos.access.readable {
                Text("允许照片访问后估算相册。")
            } else {
                if photos.access == .limited { LimitedNotice() }
                if let scan = photos.scan, let estimate = scan.estimate {
                    Text("最近扫描 · \(scan.mode.title)可删候选 \(estimate.count) 项")
                    if scan.unscoredCount > 0 {
                        Text("另有 \(scan.unscoredCount) 项未评分，未计入估算。")
                    }
                    if scan.partial { Text("仅含已完成批次") }
                    EstimateLabel(estimate: estimate)
                } else {
                    Text("扫描后显示当前类别的本机估算。")
                }
            }
            PhotoLinks(modes: [.screenshots, .videos, .similar])
        }
    }
}

private struct PhotoLinks: View {
    @EnvironmentObject private var photos: PhotoModel
    let modes: [PhotoMode]

    private func destination(_ entry: PhotoMode) -> PhotoMode {
        if entry.filter != nil, let active = photos.running ?? photos.scan?.mode, active.filter != nil {
            return active
        }
        return entry
    }

    var body: some View {
        ForEach(modes) { mode in
            let target = destination(mode)
            NavigationLink {
                PhotoPage(mode: target)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Label(mode.pageTitle, systemImage: mode.icon).font(.headline)
                    Text(photos.running == target ? "正在扫描…" : photos.access.label)
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct PhotosView: View {
    @EnvironmentObject private var photos: PhotoModel

    var body: some View {
        List {
            if photos.access == .limited { LimitedNotice() }
            Section("选择扫描范围") {
                PhotoLinks(modes: [.screenshots, .recordings, .videos, .similar, .blurry, .livePhotos])
            }
            Text("只在本机分析，不下载 iCloud 原件。推荐保留项仅供参考，列表默认不勾选。")
                .foregroundStyle(.secondary)
        }
        .navigationTitle("相册清理")
    }
}

struct LimitedNotice: View {
    var body: some View {
        Label(PhotoNotice.limited, systemImage: "lock.shield")
            .font(.subheadline)
    }
}

private struct PhotoPermission: View {
    @EnvironmentObject private var photos: PhotoModel
    @Environment(\.openURL) private var openURL
    @State private var failed = false

    var body: some View {
        Section {
            switch photos.access {
            case .undecided:
                Text("需要读写权限来扫描照片和视频。压缩视频或导出 Live Photo 静态图会在相册新增副本。移入「最近删除」需要另行确认。照片不会上传。")
                Button("允许访问照片") { photos.authorize() }.disabled(photos.requesting)
            case .restricted, .denied:
                Text(photos.access == .denied ? "未允许访问，无法列出照片。" : "当前设备限制了照片访问，无法列出照片。")
                Button("打开本 App 设置") {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { failed = true; return }
                    openURL(url) { failed = !$0 }
                }
                if failed { Text("请到系统设置里允许照片访问。") }
            case .limited:
                LimitedNotice()
                if photos.limitedEmpty { Text("还没有允许任何照片。") }
                Button("管理所选照片") { photos.manageLimited() }
                    .disabled(photos.requesting || photos.executing)
            case .full: EmptyView()
            }
            if photos.requesting { ProgressView("正在等待授权…") }
        }
    }
}

private struct PhotoPage: View {
    @EnvironmentObject private var photos: PhotoModel
    @EnvironmentObject private var storage: StorageModel
    @State private var sizeFirst = false
    @State private var mode: PhotoMode

    init(mode: PhotoMode) {
        _mode = State(initialValue: mode)
    }

    var body: some View {
        List {
            if mode.filter != nil { qualityControls }
            PhotoPermission()
            if let message = photos.message {
                Section {
                    Text(message).font(.headline)
                    if photos.moved { Text(PhotoNotice.destination) }
                }
            }
            if photos.executing {
                ProgressView("正在核对候选或等待系统结果，请勿重复操作…")
            } else if photos.access.readable {
                controls
                if let scan = photos.scan, scan.mode == mode {
                    results(scan)
                }
            }
        }
        .refreshable {
            if photos.access.readable && (mode != .similar || photos.scan?.mode == mode) {
                photos.start(mode)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if photos.scan?.mode == mode && !photos.executing {
                selectionBar
            }
        }
        .navigationTitle(mode.pageTitle)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var qualityControls: some View {
        Section {
            Picker("筛选照片", selection: Binding(
                get: { mode },
                set: { next in
                    guard next != mode else { return }
                    mode = next
                    // 与重新扫描一致，换代、取消上一段任务并清空旧勾选。
                    photos.start(next)
                }
            )) {
                Text("模糊").tag(PhotoMode.blurry)
                Text("过暗").tag(PhotoMode.dark)
            }
            .pickerStyle(.segmented)
            .disabled(!photos.access.readable || photos.limitedEmpty || photos.requesting || photos.executing)
            Text("这里只根据已经在这台手机上的缩略图打分，帮你筛选可能模糊或过暗的照片。它不是专业鉴定，也不会为了打分去下载 iCloud 原图。列表默认不勾选。")
            Text("按拍摄时间从新到旧排列。纯色、夜景或深色模式截图也可能入选。切换时会重新扫描并清空勾选。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var controls: some View {
        Section {
            if let running = photos.running {
                if photos.total > 0 {
                    ProgressView(value: Double(photos.completed), total: Double(photos.total)) {
                        Text("\(running.title) · \(photos.completed) / \(photos.total)")
                    }
                } else {
                    ProgressView("正在读取\(running.title)列表…")
                }
                Button("停止扫描") { photos.stop() }
            } else if !photos.limitedEmpty {
                if photos.scan?.mode != mode { Text("还没有扫描。") }
                if let last = photos.scan, last.mode != mode {
                    Text("开始后将替换「\(last.mode.title)」的结果和勾选。")
                }
                Button(photos.scan?.mode == mode ? "重新扫描" : "开始扫描") { photos.start(mode) }
                    .disabled(photos.requesting)
            }
            if mode == .similar {
                Text("Vision 仅比较按拍摄时间相邻的每批最多 32 张本机缩略图。跨批可能漏分，相似不代表相同。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if mode.isVideo {
                Text("大视频包含录屏，两处体积不能相加。录屏仅列系统标记的视频，导入或转码后可能漏检。按体积排序时，大小未知的项目排在最后。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let action = mode.conversionTitle {
                Text("点「\(action)」单独另存一份。勾选只用于移入「最近删除」。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func results(_ scan: PhotoScan) -> some View {
        Section {
            if scan.partial { Text("扫描未完成，仅显示已完成的批次。") }
            if scan.excluded > 0 { Text("已排除 \(scan.excluded) 项不可删、共享相簿或来源不符的项目。") }
            if scan.skipped > 0 { Text("\(scan.skipped) 项缩略图、特征或比较不可用，包括可能仅在云端的照片。") }
            if !scan.partial && !photos.limitedEmpty && (mode == .similar ? scan.groups.isEmpty : scan.orderedRows.isEmpty) {
                Text(mode.empty)
            }
            if (mode == .screenshots || mode == .recordings) && !scan.orderedRows.isEmpty {
                Picker("排序", selection: $sizeFirst) {
                    Text("最新拍摄").tag(false)
                    Text("体积最大").tag(true)
                }
                .pickerStyle(.segmented)
            }
            if mode == .screenshots && !scan.rows.isEmpty {
                Button(photos.selection.count == scan.rows.count ? "取消全选" : "全选截图") {
                    photos.select(photos.selection.count == scan.rows.count ? [] : Set(scan.rows.keys))
                }
            } else if !photos.selection.isEmpty {
                Button("清除勾选") { photos.select([]) }
            }
        }
        if mode == .similar {
            ForEach(scan.groups, id: \.recommendedID) { group in
                Section("相似照片 · \(group.items.count) 张") {
                    ForEach(group.items, id: \.id) { item in
                        if let row = scan.rows[item.id] {
                            selectable(row, recommended: item.id == group.recommendedID)
                        }
                    }
                }
            }
        } else if mode.filter != nil {
            if !scan.matches.isEmpty {
                Section(mode == .blurry ? "可能模糊" : "可能过暗") {
                    ForEach(scan.matches) { row in selectable(row, recommended: false) }
                }
            }
            if !scan.unscored.isEmpty {
                Section("未在本机，未评分") {
                    Text("无法取得缩略图时，原件仍可能在本机。请逐项核对原件位置。")
                        .font(.footnote).foregroundStyle(.secondary)
                    ForEach(scan.unscored) { row in selectable(row, recommended: false) }
                }
            }
        } else {
            ForEach(mode == .videos || sizeFirst ? scan.bySize : scan.orderedRows) { row in
                selectable(row, recommended: false)
            }
        }
    }

    private func selectable(_ row: PhotoRow, recommended: Bool) -> some View {
        let selected = photos.selection.contains(row.id)
        let rowMode = mode
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                guard photos.scan?.mode == rowMode, photos.scan?.rows[row.id] == row else { return }
                var next = photos.selection
                if !next.insert(row.id).inserted { next.remove(row.id) }
                photos.select(next)
            } label: {
                HStack {
                    PhotoDetail(row: row, recommended: recommended)
                    Spacer(minLength: 2)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title2).foregroundStyle(.teal)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(selected ? "已选" : "未选")
            .accessibilityHint("勾选用于移入「最近删除」。")

            if let action = rowMode.conversionTitle {
                Button(action) {
                    guard photos.scan?.mode == rowMode, photos.scan?.rows[row.id] == row else { return }
                    photos.openConversion(row, storage: storage)
                }
                .buttonStyle(.bordered)
                .disabled(photos.executing || photos.requesting || storage.busy)
            }
        }
    }

    private var selectionBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            let count = photos.selection.count
            if count > DeletionReview.batchLimit {
                Text("每批最多 500 项，请减少勾选并逐批确认。")
            } else if storage.history == nil || storage.history?.photoLog?.requiresAttention == true {
                Text("请先到总览检查历史与未完成日志。")
            }
            let value = photos.estimate?.localBytes.map(SpaceFormat.size) ?? "未知"
            Text("已选 \(count) 项 · 本机预计释放 " + (count == 0 ? "0 B" : value == "未知" ? value : "约 " + value))
                .font(.subheadline)
            Button("复核并移入最近删除") { photos.openReview() }
                .buttonStyle(.borderedProminent)
                .disabled(count == 0 || count > DeletionReview.batchLimit || storage.busy ||
                          storage.history == nil || storage.history?.photoLog?.requiresAttention == true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal).padding(.vertical, 8)
        .background(.regularMaterial)
    }
}

struct PhotoDetail: View {
    let row: PhotoRow
    var recommended = false
    @State private var thumbnail: UIImage?
    @Environment(\.dynamicTypeSize) private var fontSize

    var body: some View {
        let layout = fontSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        layout {
            Group {
                if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFit()
                } else {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                        .accessibilityLabel("本机预览不可用")
                }
            }
            .frame(width: 92, height: 92)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 4) {
                if recommended { Label("建议保留", systemImage: "bookmark.fill").foregroundStyle(.teal) }
                if row.item.isFavorite { Label("已收藏", systemImage: "heart.fill") }
                Text(row.item.creationDate?.formatted(date: .abbreviated, time: .standard) ?? "日期未知")
                Text(row.item.sizeBytes.map { "约 " + SpaceFormat.size($0) } ?? "大小未知")
                switch row.item.location {
                case .local: Text("原件在本机")
                case .cloud: Text("仅在 iCloud · 未在本机")
                case .unknown: Text("原件位置未知")
                }
                Text("\(row.width) × \(row.height)").foregroundStyle(.secondary)
                if row.item.kind == .video {
                    Text("时长 " + PhotoFacts.duration(row.duration))
                }
            }
            .font(.subheadline)
        }
        .task(id: row.item) {
            thumbnail = nil
            let key = row.id
            guard PhotoAccess.current.readable,
                  let asset = await Task.detached(priority: .utility, operation: {
                PHAsset.fetchAssets(withLocalIdentifiers: [key], options: nil).firstObject
            }).value, !Task.isCancelled else { return }
            let image = await OfflineMedia.thumbnail(asset)
            if !Task.isCancelled { thumbnail = image }
        }
        .onDisappear { thumbnail = nil }
    }
}
