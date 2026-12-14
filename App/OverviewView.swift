import CleanerCore
import SwiftUI

struct OverviewView: View {
    @EnvironmentObject private var storage: StorageModel
    @EnvironmentObject private var photos: PhotoModel
    @EnvironmentObject private var folders: FolderModel
    @State private var folderNotice: String?

    var body: some View {
        List {
            if let interrupted = photos.interrupted {
                Section("上次相册转换") {
                    Text(interrupted)
                    Button("已核对，关闭提示") { photos.acknowledgeInterruption() }
                }
            }
            Section {
                if let sample = storage.current {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("本机可用空间", systemImage: "internaldrive")
                            .font(.headline)
                        Text("约 " + SpaceFormat.size(sample.availableBytes.magnitude))
                            .font(.largeTitle.bold().monospacedDigit())
                            .foregroundStyle(.teal)
                        Text("总容量约 " + SpaceFormat.size(sample.totalBytes.magnitude))
                        Text(sample.capturedAt.formatted(date: .abbreviated, time: .standard))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                } else if storage.busy {
                    ProgressView("正在读取本机容量…")
                } else {
                    Text("暂时无法读取本机容量。")
                }
                Button(action: storage.refresh) {
                    Label(storage.current == nil ? "重新读取" : "刷新空间", systemImage: "arrow.clockwise")
                }
                .disabled(storage.busy)
            } footer: {
                Text("按本机数据卷估算，可能与“设置 → 通用 → iPhone 储存空间”的统计略有差异。")
            }

            PhotoSummarySection()
            ToolHistorySections()
            if let log = storage.history?.folderLog, !storage.busy {
                Section("上次\(log.start.source.title) · \(log.states.count) 项") {
                    Text(log.start.before.capturedAt.formatted())
                    Text(log.summary)
                    Text("操作中断或记录未结算。请在「文件」中手动核对，状态未知的文件可能已被删除。不会自动续删。")
                    if log.relativePaths != nil {
                        Text("以下路径相对于当时选择的文件夹。控制字符以转义形式显示。").font(.footnote)
                    }
                    FolderLogRows(log: log)
                    Button("已核对，清除中断日志") {
                        Task {
                            if await storage.acknowledge(log) {
                                folders.closeReport(for: log.start.id)
                                folderNotice = "已清除本批中断日志。本次不生成空间记录。"
                            } else {
                                folderNotice = "未能清除中断日志。请检查本机空间和存档，核对后重试。"
                            }
                        }
                    }
                }
            }
            if let log = storage.history?.photoLog, log.requiresAttention {
                Section("上次相册操作 · \(log.start.source.title) \(log.estimate.count) 项") {
                    Text(log.start.before.capturedAt.formatted())
                    Text(log.status == .moved
                         ? "整批已移入「最近删除」，后测不可用，未生成对比。"
                         : "执行中断或结果未能保存，整批完成情况未知。请到系统「照片」核实。")
                    Text("不会自动重试。核对后可关闭这条提示。")
                    Button("已核对，关闭提示") { storage.acknowledge(log) }.disabled(storage.busy)
                }
            }
            MeasurementSection(source: .overview)
            Section {
                NavigationLink {
                    GuideList()
                } label: {
                    Label("查看缓存向导", systemImage: "list.bullet.rectangle")
                }
            }

            Section("最近记录") {
                if let history = storage.history {
                    if let record = history.records.first {
                        RecordRow(record: record)
                    } else {
                        Text("还没有空间测量记录。").foregroundStyle(.secondary)
                    }
                    NavigationLink("查看全部记录") { HistoryView() }
                } else {
                    Text(storage.busy ? "正在载入历史…" : "暂时无法读取历史，请重新载入。")
                }
            }

            Section("能力与权限") {
                Text("相册移入「最近删除」。授权文件夹中的程序删除可能永久丢失。")
                Text("本 App 不能清理其他 App 的缓存。")
            }
        }
        .navigationTitle("空间总览")
        .alert(MeasurementSource.authorizedFiles.title, isPresented: Binding(
            get: { folderNotice != nil }, set: { if !$0 { folderNotice = nil } }
        ), presenting: folderNotice) { _ in
            Button("知道了") { folderNotice = nil }
        } message: { Text($0) }
        .onAppear { storage.refresh() }
    }
}

private struct HistoryView: View {
    @EnvironmentObject private var storage: StorageModel

    var body: some View {
        List {
            if let history = storage.history {
                if history.records.isEmpty {
                    Text("还没有空间测量记录。")
                } else {
                    Section {
                        Text("共 \(history.records.count) 次测量")
                        if let sum = try? history.sumOfChanges() {
                            Text("各次可用空间变化合计约 " + SpaceFormat.change(sum))
                                .font(.headline.monospacedDigit())
                        } else {
                            Text("变化合计超出可显示范围。")
                        }
                    } footer: {
                        Text("只累计各次差值。手动测量与相册或文件操作时段可能重叠，系统也会调整缓存，合计不代表实际释放。")
                    }
                    Section("从新到旧") {
                        ForEach(history.records) { record in
                            RecordRow(record: record)
                        }
                    }
                }
            } else {
                Text("无法读取历史。请返回总览重新载入。")
            }
        }
        .navigationTitle("空间记录")
    }
}

private struct RecordRow: View {
    let record: SpaceRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(record.start.source == .overview ? "总览" : record.start.source.title).font(.headline)
            Text("可用空间变化约 " + SpaceFormat.change(record.change))
                .font(.title3.bold().monospacedDigit())
            SampleLabel(title: "清理前", sample: record.start.before)
            SampleLabel(title: "清理后", sample: record.after)
            if let estimate = record.photo {
                Text("\(estimate.count) 项已移入「最近删除」，期间仍可能占用空间。")
                if let copy = estimate.copyBytes, let original = estimate.knownBytes, let net = estimate.localBytes {
                    Text("原件约 " + SpaceFormat.size(original) + " · 副本约 " + SpaceFormat.size(copy))
                    Text("预计净省约 " + SpaceFormat.size(net))
                    if copy > original { Text("副本更大，净省按 0 记录。") }
                } else {
                    EstimateLabel(estimate: estimate)
                }
            } else if let files = record.files {
                Text(files.summary)
            } else {
                Text("手动测量，无法统计删除项数或预计释放量。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }
}

private struct SampleLabel: View {
    let title: String
    let sample: SpaceSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title + "可用约 " + SpaceFormat.size(sample.availableBytes.magnitude))
                .monospacedDigit()
            Text(sample.capturedAt.formatted(date: .abbreviated, time: .standard))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

struct MeasurementSection: View {
    @EnvironmentObject private var storage: StorageModel
    @State private var discard: PendingMeasurement?
    let source: MeasurementSource

    var body: some View {
        Section {
            if let notice = storage.notice { Text(notice) }
            if let feedback = storage.feedback, feedback.visible(in: source) {
                Label(feedback.message, systemImage: feedback.isError ? "exclamationmark.triangle" : "checkmark.circle")
            }
            if storage.recovered {
                Label("已保留损坏文件的本机备份，现可重新记录。", systemImage: "checkmark.circle")
            }
            if storage.busy {
                ProgressView("正在处理…")
            } else if let history = storage.history {
                if let start = history.pending {
                    Text("测量中 · " + start.source.title).font(.headline)
                    SampleLabel(title: "清理前", sample: start.before)
                    if start.source == source {
                        Text("请自行清理，完成后返回并点按下方按钮。")
                        Button("记录当前可用空间") { storage.perform(.finish(start)) }
                        Button("放弃本次测量", role: .destructive) { discard = start }
                    } else if source == .overview,
                              let guide = CleanupGuide.all.first(where: { $0.source == start.source }) {
                        NavigationLink("继续\(guide.app)向导") { GuideDetail(guide: guide) }
                    } else {
                        Text("请先回到「\(start.source.title)」完成或放弃这次测量。")
                    }
                } else {
                    Button("记录清理前空间") { storage.perform(.begin(source)) }
                }
            } else {
                HistoryIssueView(issue: storage.historyIssue)
                Button("重新载入") { storage.refresh() }
            }
        } header: {
            Text("手动测量")
        } footer: {
            Text("记录仅保存在本机。系统缓存也会变化，可用空间可能增加、减少或保持不变。")
        }
        .confirmationDialog("放弃这次测量？", isPresented: Binding(
            get: { discard != nil }, set: { if !$0 { discard = nil } }
        ), titleVisibility: .visible, presenting: discard) { start in
            Button("放弃测量", role: .destructive) { storage.perform(.abandon(start)) }
            Button("继续测量", role: .cancel) {}
        } message: { start in
            Text("将移除「\(start.source.title)」的清理前快照，已有历史保持不变。")
        }
    }
}

private struct HistoryIssueView: View {
    @EnvironmentObject private var storage: StorageModel
    @State private var requested: UUID?
    let issue: HistoryProblem?

    var body: some View {
        switch issue {
        case .corrupt(let token):
            Text("历史文件已损坏，无法显示原有记录或继续测量。可以先重新载入，原文件会保留。")
            Button("备份损坏文件并重新开始") {
                storage.recoveryPrompt = token
                requested = token
            }
                .alert("备份并重新开始？", isPresented: Binding(
                    get: { requested != nil }, set: { if !$0 { requested = nil } }
                ), presenting: requested) { id in
                    Button("备份并重新开始", role: .destructive) { storage.recover(.corrupt(id)) }
                    Button("取消", role: .cancel) {
                        storage.recoveryPrompt = nil
                        storage.refresh()
                    }
                } message: { _ in
                    Text("原文件将改名保存在本机。新历史会从空白开始，旧记录和未完成的测量不会导入。备份失败会停止操作。")
                }
        case .needsInitialization:
            Text("本机已保留备份，但空历史尚未建好。请检查可用空间，重试时不会覆盖新出现的文件。")
            Button("重试创建空历史") { storage.recover(.needsInitialization) }
        case .backupFailed:
            Text("未能备份原文件，已停止操作，没有创建空历史。请检查本机空间后重新载入。")
        case .unsupportedVersion:
            Text("本版本不支持这份历史文件，请使用兼容版本打开。文件已保留。")
        case .permission:
            Text("没有权限读取本机历史，请解锁设备后重试。")
        case .missing:
            Text("找不到之前的历史文件，请确认文件仍在本机后重新载入。")
        case .changed:
            Text("历史文件已变化，本次确认已失效。请重新载入。")
        case .unreadable, nil:
            Text("历史未载入，暂时不能记录。请重试，已有文件不会被覆盖。")
        }
    }
}
