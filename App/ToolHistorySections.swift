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
                        Text("若已导出，请到「文件」中搜索 Calendar-\(batch.id.uuidString)，核对同名 JSON 和 .ics。")
                            .textSelection(.enabled)
                    }
                    ForEach(batch.items.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("第 \(index + 1) 项 · \(batch.states[index].title)").font(.headline)
                            switch batch.items[index] {
                            case .contact(_, let sources, let fields, let backupID, let number):
                                let names = fields.compactMap {
                                    ContactCard.Field(rawValue: $0)?.title ?? ContactCard.Value.Kind(rawValue: $0)?.title
                                }
                                Text("目标为预览中的第 \(number) 人，来源 \(sources.count) 人均保留。")
                                Text("计划写入的字段为\(names.joined(separator: "、"))。")
                                Text("请在「文件」中搜索 \(backupID.uuidString).vcf。")
                                    .textSelection(.enabled)
                            case .thisEvent:
                                Text("只删除这一次，已提交的删除无法撤销。")
                            }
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
