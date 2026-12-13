import CleanerCore
import SwiftUI

struct OverviewView: View {
    @EnvironmentObject private var storage: StorageModel

    var body: some View {
        List {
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
                        Text("还没有清理记录。").foregroundStyle(.secondary)
                    }
                    NavigationLink("查看全部记录") { HistoryView() }
                } else {
                    Text(storage.busy ? "正在载入历史…" : "暂时无法读取历史，请重新载入。")
                }
            }

            Section("能力与权限") {
                Text("尚未接入相册，未估算相册体积。")
                Text("删除只会进入「最近删除」。")
                Text("本 App 不能清理其他 App 的缓存。")
            }
        }
        .navigationTitle("空间总览")
        .onAppear { storage.refresh() }
    }
}

private struct HistoryView: View {
    @EnvironmentObject private var storage: StorageModel

    var body: some View {
        List {
            if let history = storage.history {
                if history.records.isEmpty {
                    Text("还没有清理记录。")
                } else {
                    Section {
                        Text("共 \(history.records.count) 次手动测量")
                        if let sum = try? history.sumOfChanges() {
                            Text("各次可用空间变化合计约 " + SpaceFormat.change(sum))
                                .font(.headline.monospacedDigit())
                        } else {
                            Text("变化合计超出可显示范围。")
                        }
                    } footer: {
                        Text("只累计每次操作前后的差值，不包括两次操作之间的变化。系统也会调整缓存，差值不能全部归因于清理。")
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
            Text(record.start.source.title).font(.headline)
            Text("可用空间变化约 " + SpaceFormat.change(record.change))
                .font(.title3.bold().monospacedDigit())
            SampleLabel(title: "清理前", sample: record.start.before)
            SampleLabel(title: "清理后", sample: record.after)
            Text("手动测量，无法统计删除项数或预计释放量。")
                .font(.footnote)
                .foregroundStyle(.secondary)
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
            if let problem = storage.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
            } else if let notice = storage.notice {
                Label(notice, systemImage: "checkmark.circle")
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
                Text("历史未载入，暂时不能记录。已有文件不会被覆盖。")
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
