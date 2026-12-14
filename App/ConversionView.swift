import CleanerCore
import SwiftUI

struct ConversionView: View {
    @ObservedObject var session: ConversionSession
    let close: () -> Void

    private var title: String { session.live ? "Live Photo 瘦身" : "视频压缩" }
    private var original: String { session.live ? "原 Live Photo" : "原视频" }
    private var copy: String { session.live ? "静态图" : "压缩副本" }

    var body: some View {
        NavigationStack {
            List {
                if session.limited { LimitedNotice() }
                switch session.stage {
                case .ready: setup
                case .preflight: progress("1 预检")
                case .exporting: progress("2 导出")
                case .checking: progress("3 校验")
                case .writing: progress("4 写入相册")
                case .reading: progress("5 回读")
                case .compare: comparison
                case .checkingPair, .preparingRemoval: ProgressView("正在核对原件、副本和授权范围…")
                case .confirm, .second: confirmation
                case .removing: ProgressView("正在等待系统移入结果…")
                case .settling: ProgressView("正在保存操作结果…")
                case .finished:
                    Text(session.message ?? "")
                    Button("完成", action: close)
                }
                if session.stage != .finished, let message = session.message { Text(message) }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder private var setup: some View {
        Section(original) { PhotoDetail(row: session.selected) }
        Section {
            if session.live {
                Text("将当前编辑后的画面另存为一张静态图。这一步只新增静态图，不删除原来的 Live Photo。")
                Text("静态图没有动态画面和声音。若以后删除原件，动态效果和声音将无法恢复。")
                if session.selected.item.isEdited {
                    Text("这条 Live Photo 已编辑。删除原件会丢掉编辑记录。")
                }
            } else {
                Picker("压缩档位", selection: $session.quality) {
                    ForEach(VideoQuality.allCases, id: \.self) { quality in
                        Text(quality.rawValue).tag(quality)
                    }
                }
                Text("有损压缩会降低画质。节省不足 10% 不写入。HDR、杜比视界、慢动作和电影效果会跳过。")
                Text("只新增视频，不删除原件。")
            }
            Text("仅处理本机原件，不从 iCloud 下载。提交写入后不能取消。")
            Button(session.live ? "导出静态图" : "开始压缩") { session.start() }
                .buttonStyle(.borderedProminent)
            Button("取消") { session.cancel(); close() }
        }
    }

    @ViewBuilder private func progress(_ step: String) -> some View {
        Section {
            ProgressView(step)
            if session.stage == .writing || session.stage == .reading {
                Text("已提交写入，无法撤回。核对副本前不会询问删除。")
            }
            Button("取消") { session.cancel() }.disabled(!session.canCancel)
        }
    }

    @ViewBuilder private var comparison: some View {
        if let source = session.original, let saved = session.saved {
            Section(original) { PhotoDetail(row: source.row) }
            Section(copy) {
                PhotoDetail(row: saved.row)
                if let bytes = session.copyBytes { Text("入库前文件约 " + SpaceFormat.size(bytes)) }
            }
            Section {
                Text(session.live
                     ? "静态图已经保存到相册。原 Live Photo 还在。要不要把原 Live Photo 移入「最近删除」？"
                     : "压缩后的副本已经在相册里。原视频还在。要不要把原视频移入「最近删除」？")
                Button("保留原件") { session.keep() }
                    .buttonStyle(.borderedProminent)
                Button("将原件移入最近删除", role: .destructive) { session.openRemoval() }
            }
        }
    }

    @ViewBuilder private var confirmation: some View {
        if let summary = session.plan?.summary, let bytes = summary.knownBytes {
            Section(session.stage == .second ? "再次确认移入 1 项" : "移入前复核 · 1 项") {
                if let source = session.original { PhotoDetail(row: source.row) }
                Text("移入「最近删除」的\(original)约 \(SpaceFormat.size(bytes))。通常保留约 30 天且期间仍占空间，不代为清空、不承诺恢复。")
                if let new = session.copyBytes {
                    let action = session.live ? "导出" : "压缩"
                    Text("与\(action)前相比，预计净省约 \(SpaceFormat.size(bytes - min(bytes, new)))。")
                    Text("\(copy)约 \(SpaceFormat.size(new))，将保留在相册。")
                    if new > bytes { Text("副本更大，实际占用可能增加。") }
                } else {
                    Text("净省无法计算，因为副本大小未知。")
                }
                Text(PhotoNotice.destination)
                if session.live {
                    Text("移入的是整条 Live Photo，包括动态画面、声音和编辑记录。删除原件后，动态效果和声音将无法恢复。")
                }
                if session.selected.item.isEdited { Text("删除原件会丢掉编辑记录。") }
            }
            PhotoProtections(summary: summary)
            Section {
                if session.stage == .confirm && summary.needsBatchConfirmation {
                    Button("下一步 · 再次确认") { session.nextConfirmation() }
                } else {
                    let second = session.stage == .second
                    Button("确认移入", role: .destructive) { session.confirm(second: second) }
                }
                if session.stage == .second {
                    Button("返回") { session.back() }
                } else {
                    Button("取消移入，保留原件") { session.keep("已取消移入。") }
                }
            }
        }
    }
}
