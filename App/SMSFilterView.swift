import CleanerCore
import SwiftUI

struct SMSFilterView: View {
    let installation: SMSInstallation
    @Environment(\.scenePhase) private var phase
    @State private var draft: SMSDraft?
    @State private var failure: String?
    @State private var kind = SMSRule.Kind.allowSender
    @State private var value = ""
    @State private var inputError: String?
    @State private var sharingFailed = false

    private let warning = "之前共享的规则可能仍在生效，建议先在系统设置里关闭短信过滤。"

    var body: some View {
        Form {
            Section {
                Text("只过滤以后收到的陌生号码短信。读不到旧短信，也删不掉短信。请到「设置 → 信息 → 未知与过滤信息」里自己打开。规则只存在这台手机上。")
                if !installation.hasContainer {
                    Text("规则还不能交给短信扩展，过滤不会生效。")
                }
                if let failure {
                    Text(failure)
                    if installation.hasContainer { Text(warning) }
                    Button("重新读取本机规则", action: load)
                } else if let draft, installation.hasContainer {
                    if draft.published {
                        Text("主 App 已核对本机和共享规则一致。无法确认扩展能否读取规则或系统开关是否开启。")
                    } else if draft.hasSavedRules {
                        Text("未能核实共享规则。\(warning)")
                        Button("重试共享规则") { save(draft.rules, replacing: draft) }
                    }
                }
            }
            if let draft {
                editor(draft)
            }
        }
        .navigationTitle("短信过滤")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .overlay {
            if phase != .active { Color(uiColor: .systemBackground).ignoresSafeArea() }
        }
        .onAppear(perform: load)
        .alert("规则已在本机保存，未能核实共享结果", isPresented: $sharingFailed) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(warning)
        }
    }

    @ViewBuilder private func editor(_ draft: SMSDraft) -> some View {
        let custom = draft.rules.filter { !$0.kind.isPreset }
        Section {
            Picker("类型", selection: $kind) {
                ForEach(SMSRule.Kind.allCases.filter { !$0.isPreset }, id: \.self) { type in
                    Text(type.title).tag(type)
                }
            }
            TextField(kind == .keyword ? "输入关键词" : "输入发件人", text: $value)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("添加规则") { add(kind, to: draft) }
            if let inputError { Text(inputError).foregroundStyle(.red) }
        } header: {
            Text("添加自定义规则")
        } footer: {
            Text("新规则和预设默认停用。开关只控制单条规则，向左轻扫可移除。修改会立即保存到本机。白名单优先于黑名单和关键词，预设最后匹配。")
        }
        .onChange(of: kind) { _ in inputError = nil }
        .onChange(of: value) { _ in inputError = nil }

        Section("预设规则") {
            ForEach(SMSRule.Kind.allCases.filter(\.isPreset), id: \.self) { type in
                if let rule = draft.rules.first(where: { $0.kind == type }) {
                    row(rule, in: draft)
                } else {
                    Button { add(type, to: draft) } label: {
                        Label("添加\(type.title)预设", systemImage: "plus.circle")
                    }
                }
            }
        }

        Section("自定义规则") {
            if custom.isEmpty {
                Text("还没有自定义规则。").foregroundStyle(.secondary)
            }
            ForEach(custom) { rule in row(rule, in: draft) }
        }
    }

    private func row(_ rule: SMSRule, in draft: SMSDraft) -> some View {
        Toggle(isOn: Binding(get: { rule.enabled }, set: { enabled in
            var rules = draft.rules
            guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { return }
            rules[index].enabled = enabled
            save(rules, replacing: draft)
        })) {
            VStack(alignment: .leading) {
                Text(rule.kind.title)
                if !rule.kind.isPreset { Text(verbatim: rule.value).foregroundStyle(.secondary) }
            }
        }
        .swipeActions(allowsFullSwipe: false) {
            Button("移除", role: .destructive) {
                save(draft.rules.filter { $0.id != rule.id }, replacing: draft)
            }
        }
    }

    private func add(_ type: SMSRule.Kind, to draft: SMSDraft) {
        guard draft.rules.count < 500 else {
            inputError = "最多保存 500 条规则，请先移除不需要的规则。"
            return
        }
        guard let rule = SMSRule(kind: type, value: type.isPreset ? "" : value, enabled: false) else {
            inputError = "请输入有效的发件人或关键词，每条最多 512 个 UTF-8 字节。"
            return
        }
        guard !draft.rules.contains(where: { rule.conflicts(with: $0) }) else {
            inputError = "已添加过这条规则。"
            return
        }
        if save(draft.rules + [rule], replacing: draft), !type.isPreset {
            value = ""
        }
    }

    private func load() {
        inputError = nil
        do {
            draft = try installation.load()
            failure = nil
        } catch {
            draft = nil
            failure = "读取本机规则失败，已暂停编辑。"
        }
    }

    @discardableResult
    private func save(_ rules: [SMSRule], replacing previous: SMSDraft) -> Bool {
        guard draft?.rules == previous.rules else { return false }
        do {
            let saved = try installation.save(rules, replacing: previous)
            draft = saved
            inputError = nil
            sharingFailed = installation.hasContainer && !saved.published
            return true
        } catch {
            draft = nil
            failure = "本机规则保存失败，请重新读取后核对。"
            return false
        }
    }
}

private extension SMSRule.Kind {
    var title: String {
        switch self {
        case .allowSender: return "发件人白名单"
        case .blockSender: return "发件人黑名单"
        case .keyword: return "关键词"
        case .highRisk: return "高风险"
        case .gambling: return "博彩"
        case .marketing: return "营销"
        }
    }
}
