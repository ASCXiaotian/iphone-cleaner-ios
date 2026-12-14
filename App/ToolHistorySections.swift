import CleanerCore
import SwiftUI

private extension ToolKind {
    var title: String { self == .contacts ? "通讯录" : "日历" }
}

private extension ToolState {
    var title: String {
        switch self {
        case .pending: return "未尝试"
        case .unknown: return "状态未知，可能已提交"
        case .failed: return "未完成"
        case .completed: return "已核实完成"
        }
    }
}

struct ToolHistorySections: View {
    @EnvironmentObject private var storage: StorageModel

    var body: some View {
        if let notice = storage.toolNotice {
            Text(notice).font(.footnote)
        }
        ForEach(ToolKind.allCases, id: \.self) { kind in
            if storage.toolIssues.contains(kind) {
                Section(kind.title) {
                    Text("无法读取操作日志。请解锁后刷新，已有日志不会被覆盖。")
                }
            } else if storage.activeTools.contains(kind) {
                ProgressView("\(kind.title)正在处理，请返回对应工具查看进度。")
            } else if let batch = storage.toolLogs[kind]?.pending {
                let interrupted = batch.states.contains(.completed) || batch.states.contains(.unknown)
                Section("\(kind.title) · \(interrupted ? "部分完成，待核对" : "已取消")") {
                    Text(batch.date.formatted())
                    Text("请按确认顺序对照备份和系统中的实际结果。不会自动重试。")
                    if kind == .calendar {
                        CalendarInterruption(batch: batch).id(batch.id)
                    } else if case .contact(_, let sources, let fields, let backupID, let number) = batch.items.first {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("第 1 项 · \(batch.states[0].title)").font(.headline)
                            let names = fields.compactMap {
                                ContactCard.Field(rawValue: $0)?.title ?? ContactCard.Value.Kind(rawValue: $0)?.title
                            }
                            Text("目标为预览中的第 \(number) 人，来源 \(sources.count) 人均保留。")
                            Text("计划写入的字段为\(names.joined(separator: "、"))。")
                            Text("请在「文件」中搜索 \(backupID.uuidString).vcf。")
                                .textSelection(.enabled)
                        }
                    }
                    Button("已核对，清除中断日志") { storage.acknowledge(batch, in: kind) }
                        .disabled(storage.busy)
                }
                .privacySensitive()
            }
        }
        if storage.toolLogs.values.contains(where: { !$0.records.isEmpty }) {
            Section("工具记录") {
                ForEach(ToolKind.allCases, id: \.self) { kind in
                    if let ledger = storage.toolLogs[kind], !ledger.records.isEmpty {
                        NavigationLink("\(kind.title) · \(ledger.records.count) 次") {
                            List(ledger.records) { record in
                                VStack(alignment: .leading) {
                                    Text(kind == .contacts ? "已更新 \(record.count) 个目标联系人" : "已删除 \(record.count) 个日程")
                                    Text(record.date.formatted()).foregroundStyle(.secondary)
                                }
                            }
                            .navigationTitle(kind.title)
                        }
                    }
                }
                Text("仅记录已核实的操作，不计入空间变化。").font(.footnote)
            }
        }
    }
}

private actor CalendarBackupReader {
    func read(_ batch: ToolLedger.Batch, at url: URL) throws -> [CalendarCheckRow] {
        try ToolJournal().calendarRows(for: batch, directory: BackupDirectory(url: url))
    }
}

private struct CalendarInterruption: View {
    let batch: ToolLedger.Batch
    @Environment(\.scenePhase) private var phase
    @State private var picker: UUID?
    @State private var directory: URL?
    @State private var rows: [CalendarCheckRow] = []
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("只删除这一次，已提交的删除无法撤销。若已导出，请在「文件」中搜索以下批次的 JSON 和 .ics。")
            Text(verbatim: "Calendar-" + batch.id.uuidString).textSelection(.enabled)
            if batch.calendarDigest == nil {
                Text("旧日志或中断时尚未核验备份。请从第 1 项起按原文件中的 JSON 事件顺序和 .ics 的 VEVENT 顺序人工核对。")
            } else {
                Text("序号对应 JSON 的 number 和 .ics 的 X-CLEANER-NUMBER。请勿按系统日历的排序核对。")
                if directory != nil {
                    ProgressView("正在核验两份备份…")
                } else if rows.isEmpty {
                    Button("选择原备份文件夹，核对标题和时间") { picker = UUID() }
                        .disabled(picker != nil)
                } else {
                    Button("隐藏备份摘要") { rows = [] }
                }
                if failed { Text("两份备份未能核对。请检查是否为原文件，云端文件须先下载。没有更改日历或日志。") }
            }
        }
        .background {
            if let id = picker {
                BackupFolderPicker { url in
                    guard picker == id else { return }
                    picker = nil
                    failed = false
                    directory = url
                }.id(id)
            }
        }
        .task(id: directory) {
            guard let directory else { return }
            let result = try? await CalendarBackupReader().read(batch, at: directory)
            guard !Task.isCancelled, directory == self.directory else { return }
            self.directory = nil
            failed = result == nil
            if phase == .active { rows = result ?? [] }
        }
        .onChange(of: phase) { newValue in
            if newValue != .active {
                picker = nil
                directory = nil
                rows = []
            }
        }
        ForEach(batch.items.indices, id: \.self) { index in
            VStack(alignment: .leading, spacing: 4) {
                Text("第 \(index + 1) 项 · \(batch.states[index].title)").font(.headline)
                if phase == .active, rows.indices.contains(index) {
                    let row = rows[index]
                    Text(verbatim: row.title)
                    Text(verbatim: row.stamp(row.start) + " · " + row.timeZoneID)
                    if let occurrence = row.occurrence {
                        Text(verbatim: "重复实例原定时间 " + row.stamp(occurrence))
                    }
                }
            }
        }
    }
}

private extension CalendarCheckRow {
    func stamp(_ date: Date) -> String {
        var format = Date.FormatStyle(date: .abbreviated, time: allDay ? .omitted : .standard)
        format.timeZone = TimeZone(identifier: timeZoneID) ?? .current
        return date.formatted(format) + (allDay ? "（全天）" : "")
    }
}
