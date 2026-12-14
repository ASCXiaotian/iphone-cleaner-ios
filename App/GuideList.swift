import CleanerCore
import SwiftUI

struct GuideList: View {
    @EnvironmentObject private var storage: StorageModel

    var body: some View {
        List {
            ForEach(CleanupGuide.all) { guide in
                Section {
                    NavigationLink {
                        GuideDetail(guide: guide)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(guide.app).font(.headline)
                            Text(guide.scopeNotice)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            if storage.history?.pending?.source == guide.source {
                                Label("继续测量", systemImage: "clock")
                            } else {
                                Text("查看步骤").foregroundStyle(.teal)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .navigationTitle("缓存向导")
    }
}

struct GuideDetail: View {
    @Environment(\.openURL) private var openURL
    @EnvironmentObject private var storage: StorageModel
    @State private var openingFailed = false
    let guide: CleanupGuide

    // PRD §7.6 仅尝试打开应用首页，不拼接参数、不探测安装情况或跳转设置。
    private var launchURL: URL? {
        switch guide.source {
        case .wechat: return URL(string: "weixin://")
        case .qq: return URL(string: "mqq://")
        case .douyin: return URL(string: "snssdk1128://")
        case .rednote: return URL(string: "xhsdiscover://")
        case .bilibili, .taobao, .kuaishou, .systemData, .authorizedFiles: return nil
        case .safari, .overview, .screenshots, .largeVideos, .similarPhotos,
             .screenRecordings, .blurryPhotos, .darkPhotos, .qualityPhotos, .livePhotos, .videoCompression: return nil
        }
    }

    var body: some View {
        List {
            Section {
                Text(guide.scopeNotice)
            }
            MeasurementSection(source: guide.source)
                .id(guide.source)
            Section {
                DisclosureGroup {
                    Text(guide.caution)
                } label: {
                    Label("操作前查看风险", systemImage: "exclamationmark.triangle")
                }
            }
            Section {
                ForEach(guide.steps.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("\(index + 1)")
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(.teal)
                        Text(guide.steps[index])
                    }
                }
            } header: {
                Text("手动操作路径")
            } footer: {
                Text("参考路径尚未经真机核验。菜单可能随版本变化，请以本机提示为准。无法确认影响时请取消。手动操作不保证释放空间。")
            }
            if let launchURL {
                Section {
                    Button("打开 App") {
                        openingFailed = false
                        openURL(launchURL) { accepted in openingFailed = !accepted }
                    }
                    .disabled(storage.busy)
                    if openingFailed {
                        Text("没有打开，请确认已经安装。也可以自行打开应用，按上方步骤操作。")
                    }
                }
            }
        }
        .navigationTitle(guide.app)
        .navigationBarTitleDisplayMode(.inline)
    }
}
