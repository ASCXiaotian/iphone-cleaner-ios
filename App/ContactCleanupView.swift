import CleanerCore
import Combine
import Contacts
import SwiftUI

struct ContactCleanupView: View {
    @EnvironmentObject private var storage: StorageModel
    @StateObject private var model = ContactModel()
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase

    var body: some View {
        List {
            access
            if let catalog = model.catalog {
                if let backup = model.backup {
                    ContactPreviewRows(model: model, backup: backup)
                }
                duplicates(catalog)
                missing(catalog)
            }
        }
        .navigationTitle("通讯录")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .onAppear { model.checkPermission() }
        .overlay {
            if phase != .active { Color(uiColor: .systemBackground).ignoresSafeArea() }
        }
        .onDisappear {
            if model.pickerID == nil && model.confirmation == nil { model.leaveForeground() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            model.leaveForeground()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            model.invalidate()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            model.leaveForeground()
            model.invalidate()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            model.checkPermission()
        }
        .onReceive(NotificationCenter.default.publisher(for: .CNContactStoreDidChange).receive(on: RunLoop.main)) { _ in
            model.invalidate()
            model.checkPermission()
        }
        .background {
            if let id = model.pickerID {
                BackupFolderPicker { model.closePicker(id, url: $0) }.id(id)
            }
        }
        .sheet(item: $model.confirmation) { page in
            ContactReview(page: page) { model.execute(page, storage: storage) }
        }
    }

    private var access: some View {
        Section {
            switch model.permission {
            case .prompt:
                Text("仅在你点击后请求访问。只在本机比对电话和邮箱，不会删除联系人。")
            case .denied:
                Text("未获通讯录访问权限。请在本 App 的系统设置中允许访问。")
            case .restricted:
                Text("设备限制了通讯录访问，请检查系统设置或设备管理限制。")
            case .limited:
                Text("仅统计已授权的联系人。现在只能看到允许的联系人，统计不是整本通讯录。")
                if model.catalog?.read.records.isEmpty == true {
                    Text("还没有允许访问的联系人。请在设置中调整可访问的范围。")
                }
            case .full:
                Text("只会更新你确认的一个目标。来源全部保留。")
            }
            if let job = model.job {
                ProgressView(job.rawValue)
                Button(job == .write ? "停止未提交的写入" : "取消") { model.cancel() }
                if job == .write { Text("已提交的修改无法撤销。回执不明时请手动核对，不要重试。") }
            } else {
                if model.permission.allowed || model.permission == .prompt {
                    Button(model.permission == .prompt ? "允许访问并扫描" : "扫描通讯录") { model.scan() }
                        .disabled(!model.editable)
                }
                if model.permission != .full, let settings = URL(string: UIApplication.openSettingsURLString) {
                    Button("打开本 App 的系统设置") { openURL(settings) }
                }
            }
            if let notice = model.notice { Text(notice).foregroundStyle(.secondary) }
            if model.catalog == nil, !model.selected.isEmpty {
                Text("保留了 \(model.selected.count) 项勾选，旧内容已隐藏。重新扫描会清空勾选。")
            }
        } footer: {
            Text("仅合并系统默认账户内的原始联系人，支持本机和 CardDAV（包括 iCloud）。不跨账户，跳过 Exchange、已知只读或受管及无法确认来源的记录。默认账户不保证可写，系统或服务器仍可能拒绝修改。")
        }
    }

    private func duplicates(_ catalog: ContactCatalog) -> some View {
        Section {
            if catalog.groups.isEmpty {
                Text(catalog.read.records.contains(where: { $0.access.canAttemptWrite })
                     ? "可核实范围内没有重复联系人。" : "默认账户中没有可核实的本机或 CardDAV 联系人。")
            } else {
                Text("同组电话或邮箱相同，可能属于不同人。请勾选一组里的参与人，最多 500 人。")
                ForEach(catalog.groups.indices, id: \.self) { index in
                    let records = catalog.groups[index].records
                    let done = catalog.included(Set(records.map(\.id)))
                    Text("第 \(index + 1) 组 · \(records.count) 人").font(.headline)
                    ForEach(records, id: \.id) { record in
                        let checked = model.group == index && model.selected.contains(record.id)
                        Button { model.toggle(record.id, in: index) } label: {
                            HStack {
                                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                ContactLabel(record: record)
                            }
                        }
                        .disabled(done || !model.editable || (model.group != nil && model.group != index))
                    }
                    if done || (model.group == index && catalog.included(model.selected)) {
                        Text("已合并，来源待你手动删除")
                        Text("仅比对可读字段或本机合并记录。请先在系统「通讯录」核对备注和标签。").font(.footnote)
                    } else if model.group == index {
                        Text("已选 \(model.selected.count) 人。变更勾选会废弃预览，请先保存 .vcf 到可信目录。")
                        Button("选择文件夹并备份 .vcf") { model.chooseDirectory() }
                            .disabled(!model.editable || model.participants == nil)
                    }
                }
            }
        } header: {
            Text("重复联系人")
        } footer: {
            Text("导出包括这次勾选的所有人，不含备注。若选择云端目录，文件可能同步到其他设备。核对成功后在上方预览。")
        }
    }

    private func missing(_ catalog: ContactCatalog) -> some View {
        Section {
            if catalog.empty.isEmpty { Text("可见范围内没有缺少联系方式的联系人。") }
            ForEach(catalog.empty.indices, id: \.self) { index in
                let card = catalog.empty[index]
                Text("无姓名、电话和邮箱 · 第 \(index + 1) 条")
                if let organization = card.fields[.organization], !organization.isEmpty {
                    Text(verbatim: organization).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("缺少联系方式")
        } footer: {
            Text("这些联系人仍可能有备注。本 App 无法读取备注，请到系统「通讯录」里自己核对备注后再决定删不删。")
        }
    }
}

private struct ContactLabel: View {
    let record: ContactRecord
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: record.name.isEmpty ? "未填写姓名" : record.name).font(.headline)
            if !record.organization.isEmpty { Text(verbatim: record.organization) }
            Text(verbatim: (record.phones + record.emails).joined(separator: " · ")).font(.subheadline)
        }
    }
}

private struct ContactPreviewRows: View {
    @ObservedObject var model: ContactModel
    let backup: ContactBackup

    var body: some View {
        Section("合并预览 · 选择一个目标") {
            Text("已保存并读回 \(backup.participants.members.count) 张联系人卡片。")
            Text(verbatim: backup.location).font(.footnote)
            ForEach(backup.participants.members.indices, id: \.self) { index in
                let record = backup.participants.members[index]
                Button { model.chooseTarget(record.card.id) } label: {
                    HStack {
                        Image(systemName: model.preview?.target.card.id == record.card.id ? "checkmark.circle.fill" : "circle")
                        Text("第 \(index + 1) 条")
                        ContactLabel(record: record.projection)
                    }
                }
                DisclosureGroup("核对第 \(index + 1) 条原始字段") {
                    ContactFields(card: record.card, members: backup.participants.members)
                }
            }
        }
        .disabled(!model.editable)
        if let preview = model.preview {
            Section {
                Text("逐项选择。已有电话和邮箱沿用目标上的写法和标签，其他写法及标签仍在来源和备份中。")
                ForEach(ContactCard.Field.allCases.filter { preview.options[$0] != nil }, id: \.self) { key in
                    Text(key.title).font(.headline)
                    ForEach((preview.options[key] ?? []).sorted(), id: \.self) { value in
                        let current = (preview.target.card.fields[key] ?? "") == value
                        let title = key.display(value, members: preview.participants.members)
                        choice((current ? "保留目标 · " : "使用 · ") + title, selected: model.choices[key] == value) {
                            model.choose(key, value)
                        }
                    }
                }
                ForEach(preview.additions.indices, id: \.self) { index in
                    Text("新增项目 \(index + 1)").font(.headline)
                    ForEach(preview.additions[index], id: \.self) { value in
                        choice(value.display, selected: model.decisions[index] == .add(value)) {
                            model.decide(index, .add(value))
                        }
                    }
                    choice("保留在来源，不追加", selected: model.decisions[index] == .keep) {
                        model.decide(index, .keep)
                    }
                }
                if model.plan == nil { Text("请逐项处理所有选项，并至少选择一处实际变更。") }
                Button("复核本次写入") { model.review() }.disabled(model.plan == nil)
            } header: {
                Text("逐字段选择")
            }
            .disabled(!model.editable)
        }
    }

    private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                Text(verbatim: title)
            }
        }
    }
}

private struct ContactReview: View {
    @Environment(\.dismiss) private var dismiss
    let page: ContactConfirmation
    let submit: () -> Void

    var body: some View {
        let plan = page.plan
        let members = plan.preview.participants.members
        NavigationStack {
            List {
                Section {
                    if let scope = plan.preview.scopeNotice { Text(scope) }
                    Text("涉及 \(plan.participantCount) 人，只写入 1 人，保留 \(plan.preview.sources.count) 个来源。")
                    Text("不删除联系人，预计释放约 0 B。大小未知 \(plan.participantCount) 项，备份另占空间。")
                    Text("相册分类不适用，收藏 0 项、共享图库 0 项、近 7 天 0 项。")
                    Text(ContactMergePlan.notesWarning).font(.headline)
                    Text(ContactMergePlan.syncWarning)
                    Text("已保存并核对 .vcf。请到以下位置打开备份。")
                    Text(verbatim: plan.userSelectedVCF).font(.footnote)
                    Text(ContactMergePlan.backupWarning)
                }
                Section("写入目标") {
                    Text(page.targetDescription)
                    ContactLabel(record: plan.preview.target.projection)
                    Text("改动字段 · " + plan.changedFields.map { key in
                        ContactCard.Field(rawValue: key)?.title ?? ContactCard.Value.Kind(rawValue: key)?.title ?? key
                    }.joined(separator: "、"))
                }
                Section("写入后的可读字段") {
                    ContactFields(card: plan.mergedTarget, members: members)
                }
                Section("保持原样的来源") {
                    ForEach(plan.preview.sources, id: \.card.id) { ContactLabel(record: $0.projection) }
                }
                Button("确认只写入目标联系人", action: submit)
                Button("取消", role: .cancel) { dismiss() }
            }
            .privacySensitive()
            .navigationTitle("合并前确认")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct ContactFields: View {
    let card: ContactCard
    let members: [ContactSnapshot]

    var body: some View {
        ForEach(ContactCard.Field.allCases, id: \.self) { key in
            if let raw = card.fields[key] {
                Text(verbatim: key.title + " · " + key.display(raw, members: members))
            }
        }
        ForEach(card.values.indices, id: \.self) { index in
            Text(verbatim: card.values[index].display)
        }
    }
}

extension ContactCard.Field {
    var title: String {
        switch self {
        case .name: return "名"
        case .familyName: return "姓"
        case .middleName: return "中间名"
        case .namePrefix: return "称谓"
        case .nameSuffix: return "后缀"
        case .previousFamilyName: return "曾用姓"
        case .phoneticGivenName: return "名的注音"
        case .phoneticMiddleName: return "中间名的注音"
        case .phoneticFamilyName: return "姓的注音"
        case .phoneticOrganizationName: return "单位注音"
        case .nickname: return "昵称"
        case .organization: return "单位"
        case .department: return "部门"
        case .jobTitle: return "职位"
        case .birthday: return "生日"
        case .nonGregorianBirthday: return "其他历法生日"
        case .image: return "头像"
        case .contactType: return "类型"
        }
    }

    fileprivate func display(_ raw: String, members: [ContactSnapshot]) -> String {
        if raw.isEmpty { return "留空" }
        switch self {
        case .image:
            let positions = members.indices.filter { members[$0].card.fields[.image] == raw }
            return "第 " + positions.map { String($0 + 1) }.joined(separator: "、") + " 条的头像"
        case .contactType: return raw == String(CNContactType.person.rawValue) ? "个人" : "单位"
        case .birthday, .nonGregorianBirthday: return contactDate(raw)
        default: return "「" + raw + "」"
        }
    }
}

extension ContactCard.Value.Kind {
    var title: String {
        switch self {
        case .phone: return "电话"
        case .email: return "邮箱"
        case .address: return "地址"
        case .url: return "网址"
        case .date: return "日期"
        case .relation: return "关系"
        case .socialProfile: return "社交资料"
        case .instantMessage: return "即时通讯"
        }
    }
}

private extension ContactCard.Value {
    var display: String {
        let text: String
        switch kind {
        case .address, .socialProfile, .instantMessage:
            let parts = try? JSONDecoder().decode([String].self, from: Data(value.utf8))
            text = parts?.filter { !$0.isEmpty }.joined(separator: " · ") ?? value
        case .date: text = contactDate(value)
        default: text = value
        }
        let localized = label.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) }
        return [kind.title, localized ?? "无标签", text].joined(separator: " · ")
    }
}

private func contactDate(_ raw: String) -> String {
    guard let date = try? JSONDecoder().decode(DateComponents.self, from: Data(raw.utf8)),
          let month = date.month, let day = date.day else { return raw }
    let year = date.year.map { "\($0) 年 " } ?? ""
    let calendar = date.calendar.map { " · \($0.identifier)" } ?? ""
    return year + "\(month) 月 \(day) 日" + calendar
}
