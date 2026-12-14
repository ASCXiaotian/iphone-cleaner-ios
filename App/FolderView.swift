import CleanerCore
import SwiftUI
import UniformTypeIdentifiers

private struct DirectoryPicker: UIViewControllerRepresentable {
    let finish: (URL?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finish) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let finish: (URL?) -> Void
        init(_ finish: @escaping (URL?) -> Void) { self.finish = finish }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(urls.count == 1 ? urls.first : nil)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(nil) }
    }
}

/// 两个备份工具共用明确的选择与取消回调。等目录页关闭后再进入确认页，
/// 避免 iOS 16 fileImporter 关闭绑定与成功回调的先后顺序影响结果。
struct BackupFolderPicker: View {
    let finish: (URL?) -> Void
    @State private var presented = false
    @State private var selected: URL?

    var body: some View {
        Color.clear.onAppear { presented = true }
            .sheet(isPresented: $presented, onDismiss: { finish(selected) }) {
                DirectoryPicker { url in
                    selected = url
                    presented = false
                }
            }
    }
}

struct FolderView: View {
    @EnvironmentObject private var model: FolderModel
    @EnvironmentObject private var storage: StorageModel
    @State private var duplicates = false

    var body: some View {
        List {
            Section {
                if model.busy {
                    ProgressView("正在核对目录和本机文件…")
                    Button("取消") { model.cancel() }
                } else {
                    Button("选择文件夹") { model.pickerID = UUID() }
                    Button("扫描上次授权的文件夹") { model.scan(nil) }
                }
                if let notice = model.notice { Text(notice).foregroundStyle(.secondary) }
                if !storage.busy && (storage.history == nil || storage.history?.folderLog != nil) {
                    Text("请先到空间总览载入历史或核对上次文件夹操作。")
                }
            } footer: {
                Text("仅扫描所选目录，跳过隐藏项、链接和特殊文件。只在本机比对同大小文件内容。云端占位和信息不全的项目仅展示。")
            }

            if let report = model.report {
                Section("本次操作") {
                    Text(report.result.log.summary)
                    if let change = report.change { Text("本机可用空间变化约 " + SpaceFormat.change(change)) }
                    if report.saveFailed { Text("后测或操作记录未能保存，请到总览核对，勿重复删除。") }
                    DisclosureGroup("按复核顺序查看结果") {
                        FolderLogRows(log: report.result.log)
                    }
                }
            }

            if let catalog = model.catalog {
                Section {
                    Text(verbatim: FolderPath.display(URL(fileURLWithPath: catalog.scope.path, isDirectory: true).lastPathComponent))
                        .font(.headline)
                    if model.needsScan {
                        Text("以下为上次扫描快照，保留未完成的勾选供核对。再次扫描会清空勾选，请重新复核。")
                    } else {
                        Text("已选 \(model.selection.count) / \(DeletionReview.batchLimit) 项 · 大小未知 0 项")
                        if let plan = model.plan { Text("文件共约 " + SpaceFormat.size(plan.bytes)) }
                        Button("复核所选文件") { model.openReview() }
                            .disabled(model.selection.isEmpty || storage.busy || storage.history == nil ||
                                      storage.history?.folderLog != nil)
                    }
                    Picker("列表", selection: $duplicates) {
                        Text("大文件").tag(false)
                        Text("重复文件").tag(true)
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text("两个列表共用勾选。文件大小不等于实际释放量。")
                }

                if duplicates {
                    if catalog.duplicates.isEmpty { Text("没有找到可核实的重复文件。") }
                    ForEach(catalog.duplicates.indices, id: \.self) { index in
                        Section("重复组 \(index + 1) · 大小和 SHA-256 相同") {
                            rows(catalog.duplicates[index])
                        }
                    }
                } else {
                    let local = catalog.files.filter { $0.location != .placeholder }
                    let cloud = catalog.files.filter { $0.location == .placeholder }
                    let unknown = local.filter { $0.bytes == nil }
                    if catalog.files.isEmpty { Text("没有可列出的文件。") }
                    Section("按大小降序") { rows(local.filter { $0.bytes != nil }) }
                    if !unknown.isEmpty { Section("大小未知 · \(unknown.count) 项") { rows(unknown) } }
                    if !cloud.isEmpty { Section("云端 · \(cloud.count) 项，未下载") { rows(cloud) } }
                }
            }
        }
        .navigationTitle(MeasurementSource.authorizedFiles.title)
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            if model.preview == nil { model.cancel() }
        }
        .sheet(isPresented: Binding(get: { model.pickerID != nil }, set: { if !$0 { model.pickerID = nil } })) {
            if let id = model.pickerID {
                DirectoryPicker { chosen in
                    guard model.pickerID == id else { return }
                    model.pickerID = nil
                    if let chosen { model.scan(chosen) }
                }
            }
        }
        .sheet(item: $model.preview) { page in
            FolderReview(page: page)
                .interactiveDismissDisabled(model.busy)
        }
    }

    private func rows(_ files: [FolderFile]) -> some View {
        ForEach(files) { file in
            Button { model.toggle(file) } label: {
                HStack {
                    Image(systemName: model.selection.contains(file.id) ? "checkmark.circle.fill" : "circle")
                    FileLabel(file: file)
                }
            }
            .disabled(model.needsScan || model.busy || !file.eligible)
        }
    }
}

struct FolderLogRows: View {
    let log: FolderLog

    var body: some View {
        ForEach(log.states.indices, id: \.self) { index in
            VStack(alignment: .leading, spacing: 4) {
                Text("第 \(index + 1) 项 · \(log.states[index].title)").font(.headline)
                if let paths = log.relativePaths {
                    Text(verbatim: FolderPath.display(paths[index]))
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .privacySensitive()
                } else {
                    Text("旧版日志未保存路径，无法还原文件名。").foregroundStyle(.secondary)
                }
            }
        }
    }
}

private extension FolderLog.State {
    var title: String {
        switch self {
        case .deleted: return "已删除"
        case .failed: return "失败"
        case .unknown: return "状态未知"
        case .waiting: return "未尝试"
        }
    }
}

private struct FileLabel: View {
    let file: FolderFile
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: FolderPath.display(file.relativePath))
            Text(file.bytes.map(SpaceFormat.size) ?? "大小未知").monospacedDigit()
            if let date = file.modified { Text("最近修改 " + date.formatted()) }
            if file.location == .placeholder {
                Text("云端")
            } else if !file.eligible {
                Text("无法核实本机状态")
            } else if file.location == .iCloud {
                Text("iCloud Drive")
            }
        }
        .font(.subheadline)
        .padding(.vertical, 4)
    }
}

private struct FolderReview: View {
    @EnvironmentObject private var model: FolderModel
    @EnvironmentObject private var storage: StorageModel
    @State private var approvals = Set<String>()
    @State private var secondPage = false
    let page: FolderConfirmation
    private var plan: FolderPlan { page.plan }

    var body: some View {
        NavigationStack {
            List {
                totals
                ForEach(plan.fullGroups.indices, id: \.self) { index in
                    let group = plan.fullGroups[index]
                    Section("这一组会一个不剩") {
                        ForEach(group) { FileLabel(file: $0) }
                        if approvals.contains(group[0].id) {
                            Label("已确认整组删除", systemImage: "checkmark.circle")
                        } else {
                            Button("仍然全部删除", role: .destructive) { approvals.insert(group[0].id) }
                        }
                    }
                }
                Section("删除顺序") {
                    ForEach(plan.selected.indices, id: \.self) { index in
                        HStack {
                            Text("\(index + 1)").monospacedDigit()
                            FileLabel(file: plan.selected[index])
                        }
                    }
                }
                Section {
                    if plan.needsBatchConfirmation {
                        Button("下一步 · 批量确认") { secondPage = true }
                    } else {
                        submit
                    }
                }
                .disabled(approvals.count != plan.fullGroups.count || storage.busy)
            }
            .navigationTitle("文件删除前复核")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { model.preview = nil }
                }
            }
            .navigationDestination(isPresented: $secondPage) {
                List {
                    totals
                    submit
                    Button("返回") { secondPage = false }
                }
                .navigationTitle("再次确认批量删除")
                .navigationBarBackButtonHidden(model.busy)
            }
        }
        .disabled(model.busy)
        .overlay {
            if model.busy {
                VStack(spacing: 16) {
                    ProgressView("正在复核并逐项删除…")
                    Button("停止后续操作") { model.cancel() }
                }
                .padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private var totals: some View {
        Section {
            Text("文件夹 · " + FolderPath.display(URL(fileURLWithPath: plan.catalog.scope.path, isDirectory: true).lastPathComponent))
            Text("将删除 \(plan.selected.count) 项，预计最多释放约 " + SpaceFormat.size(plan.bytes)).font(.headline)
            Text("大小未知 0 项 · 近 7 天修改 \(plan.recent) 项。相册收藏和共享图库分类不适用于文件。")
            Text("程序删除可能永久丢失。文件不一定进入「最近删除」，请先自行备份。")
            Text("若位于 iCloud Drive，删除会同步移除所有设备上的副本。")
            Text("已完成的删除不能撤销。实际可用空间可能增加、减少或不变。")
        }
    }

    private var submit: some View {
        Button("确认删除", role: .destructive) {
            model.execute(page, groups: approvals, batchConfirmed: secondPage, storage: storage)
        }
        .disabled(storage.busy)
    }
}
