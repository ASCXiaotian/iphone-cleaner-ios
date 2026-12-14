import CleanerCore
import EventKit
import SwiftUI

struct CalendarCleanupView: View {
    @EnvironmentObject private var storage: StorageModel
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = CalendarCleanupModel()

    var body: some View {
        List {
            Section {
                if let work = model.work {
                    switch work {
                    case .permission: ProgressView("正在请求日历权限…")
                    case .scan: ProgressView("正在读取可写日历…")
                    case .deletion: ProgressView("正在备份、核对并删除所选日程…")
                    }
                    if work != .permission { Button("停止后续操作") { model.cancel() } }
                } else if model.permission.canReadAndDelete {
                    controls
                } else {
                    permission
                }
                if let notice = model.notice { Text(notice).foregroundStyle(.secondary) }
            } footer: {
                Text("本次只列出最近 4 年。仅处理可写日历，跳过只读、订阅、生日和节假日。重复日程只删这一次，不删除日历。")
            }

            if let result = model.result {
                CalendarResult(page: result.page, receipt: result.receipt, readable: model.permission.canReadAndDelete)
            }
            if model.permission.canReadAndDelete, let list = model.listing {
                listing(list)
            }
        }
        .navigationTitle("过期日程清理")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(model.work == .deletion)
        .onAppear { model.refreshPermission() }
        .onDisappear {
            if model.preview == nil && model.pickerID == nil { model.leaveForeground() }
        }
        .task(id: scenePhase) {
            if scenePhase == .active { model.refreshPermission() }
            else { model.leaveForeground() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            model.leaveForeground()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            model.leaveForeground()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            model.invalidate()
        }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
            model.invalidate()
            model.refreshPermission()
        }
        .background {
            if let id = model.pickerID {
                BackupFolderPicker { model.closePicker(id, url: $0) }.id(id)
            }
        }
        .sheet(item: $model.preview) { page in
            CalendarConfirmView(page: page, close: {
                if model.preview?.id == page.id { model.preview = nil }
            }) {
                model.execute(page, storage: storage)
            }
        }
    }

    @ViewBuilder private var permission: some View {
        if CalendarPermission.undecided {
            if #available(iOS 17.0, *) {
                Text("用于找出你可以清理的过期日程，并在你确认后删除。需要完全访问才能读取和删除。不会上传日历。")
            } else {
                Text("用于找出你可以清理的过期日程，并在你确认后删除。不会上传日历。")
            }
            Button("允许访问日历") { model.requestAccess() }
        } else {
            if model.permission.status == .writeOnly {
                Text("现在只有仅添加权限，不能查看也不能删除日程。")
            } else {
                Text("日历权限已关闭或受系统限制，请在设置中允许访问日历。")
            }
            Button("打开系统设置") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
        }
    }

    @ViewBuilder private var controls: some View {
        Picker("结束时间", selection: Binding(get: { model.age }, set: { model.load($0) })) {
            Text("90 天前").tag(CalendarWindow.Age.ninetyDays)
            Text("180 天前").tag(CalendarWindow.Age.days180)
            Text("全部已结束").tag(CalendarWindow.Age.ended)
        }
        .pickerStyle(.segmented)
        Button(model.listing == nil ? "扫描过期日程" : "重新扫描") { model.load(model.age) }
        if model.listing != nil {
            Text("已选 \(model.count) / \(DeletionReview.batchLimit) 项")
            Button("选择备份文件夹并复核") { model.chooseFolder() }
                .disabled(model.stale || model.count == 0 || model.busy)
            if model.stale {
                Text("下方是上次扫描的快照，保留未完成的勾选供核对。重新扫描或更换筛选会清空勾选。")
            }
        }
    }

    @ViewBuilder private func listing(_ list: CalendarListing) -> some View {
        let events = list.events
        let invitations = list.invitations
        if events.isEmpty && invitations.isEmpty && !model.stale {
            Text("本次查询范围内未找到符合条件的可清理日程。")
        }
        if !events.isEmpty { rows("过期日程", events) }
        if !invitations.isEmpty { rows("别人发来的邀请 · 仅手动勾选", invitations) }
    }

    private func rows(_ title: String, _ events: [CalendarEvent]) -> some View {
        Section("\(title)（\(events.count)）") {
            ForEach(events) { event in
                let checked = model.selected.contains(event.id) || model.invited.contains(event.id)
                Button { model.toggle(event) } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        CalendarEventLabel(event: event)
                    }
                }
                .accessibilityValue(checked ? "已勾选" : "未勾选")
                .disabled(model.busy || model.stale)
            }
        }
    }
}

private struct CalendarEventLabel: View {
    let event: CalendarEvent

    private func stamp(_ date: Date) -> String {
        var format = Date.FormatStyle(date: .abbreviated, time: event.allDay ? .omitted : .standard)
        format.timeZone = TimeZone(identifier: event.timeZoneID) ?? .current
        return date.formatted(format)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: event.title.isEmpty ? "无标题" : event.title).font(.headline)
            Text(verbatim: event.calendarTitle)
            Text(verbatim: stamp(event.start) + (event.hasEnd ? " – " + stamp(event.end) : "（无结束时间）"))
            if event.allDay && event.hasEnd { Text("全天 · 不含结束日") }
            Text(verbatim: event.timeZoneID + (event.floating ? " · 浮动时区" : ""))
            if event.series != nil {
                Text("重复日程 · 只删这一次")
                if let original = event.originalOccurrence, original != event.start {
                    Text(verbatim: "原定时间 " + stamp(original))
                }
            }
            if event.isInvitation { Text("邀请").foregroundStyle(.orange) }
        }
        .foregroundStyle(.primary)
        .font(.subheadline)
        .privacySensitive()
    }
}

private struct CalendarConfirmView: View {
    let page: CalendarConfirmation
    let close: () -> Void
    let execute: () -> Void
    @State private var confirming = false
    private var review: CalendarReview { page.review }

    var body: some View {
        NavigationStack {
            List {
                Section("请核对所选日程") {
                    Text(verbatim: review.confirmationText)
                    if let text = review.invitationText { Text(verbatim: text).foregroundStyle(.orange) }
                    Text("预计释放约多少空间尚不确定。大小未知 \(review.unknownSizeCount) 项，实际可用空间可能不变。")
                    Text("收藏 0 项 · 共享图库 0 项（相册分类不适用）· 近 7 天结束 \(review.recentCount) 项")
                    Text("iCloud 日历的删除会同步到其他设备。已提交的删除无法撤销。")
                    Text("无法保全重复日程中的例外日期，本次只删勾选的每一次。")
                }
                Section("确认后先备份，再读回核对") {
                    CalendarLocations(page: page)
                    Text("JSON 只用于删除前核对。备份含私人内容，请妥善保管。")
                }
                Section("逐项核对") {
                    Text("以下序号对应本批 JSON 中的 number 和 .ics 中每个 VEVENT 的 X-CLEANER-NUMBER。")
                    ForEach(review.selected.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 5) {
                            Text("第 \(index + 1) 项").font(.headline)
                            CalendarEventLabel(event: review.selected[index])
                        }
                    }
                }
                Section {
                    Button("删这一次", role: .destructive) { confirming = true }
                        .confirmationDialog("确认删除所选的 \(review.selected.count) 个日程？",
                                            isPresented: $confirming, titleVisibility: .visible) {
                            Button("确认删除这一次", role: .destructive, action: execute)
                            Button("返回", role: .cancel) {}
                        } message: {
                            Text(verbatim: CalendarReview.notice)
                        }
                }
            }
            .navigationTitle("删除前复核")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: close) }
            }
        }
    }
}

private struct CalendarLocations: View {
    let page: CalendarConfirmation
    var body: some View {
        Group {
            Text(verbatim: ".ics 位置\n" + page.directory.location(page.name(.ics)))
            Text(verbatim: "JSON 位置\n" + page.directory.location(page.name(.json)))
        }
        .font(.footnote)
        .textSelection(.enabled)
        .privacySensitive()
    }
}

private struct CalendarResult: View {
    let page: CalendarConfirmation
    let receipt: CalendarReceipt
    let readable: Bool

    private func count(_ state: ToolState) -> Int { receipt.states.filter { $0 == state }.count }

    private func label(_ index: Int) -> String {
        let state = receipt.states[index]
        let status: String
        switch state {
        case .completed: return "已完成 · 已核实删除"
        case .failed: status = "失败"
        case .unknown: status = "未知"
        case .pending: status = "未尝试"
        }
        switch receipt.observations[page.review.selected[index].id] {
        case .present: return status + " · 重读时仍在"
        case .absent: return status + " · 重读时未找到，不能确定原因"
        default: return status + " · 无法核实"
        }
    }

    var body: some View {
        Section(receipt.complete ? "已完成" : (count(.completed) == 0 && count(.unknown) == 0 ? "已取消" : "部分完成")) {
            Text("已完成 \(count(.completed)) 项，失败 \(count(.failed)) 项，未知 \(count(.unknown)) 项，未尝试 \(count(.pending)) 项。")
            if let issue = receipt.issue { Text(issue) }
            if receipt.journalFailed { Text("结果未能完整写入日志，请到空间总览核对，不要重复删除。") }
            Text("已提交的删除无法撤销。")
            if readable {
                if count(.completed) > 0 || count(.unknown) > 0 { CalendarLocations(page: page) }
                DisclosureGroup("逐项查看重读结果") {
                    ForEach(page.review.selected.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: "第 \(index + 1) 项 · " + label(index)).font(.headline)
                            CalendarEventLabel(event: page.review.selected[index])
                        }
                    }
                }
            }
        }
    }
}
