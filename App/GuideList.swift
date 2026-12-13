import CleanerCore
import SwiftUI

struct GuideList: View {
    var body: some View {
        List {
            Section {
                ForEach(CleanupGuide.all) { guide in
                    NavigationLink {
                        GuideDetail(guide: guide)
                    } label: {
                        Text(guide.app)
                    }
                }
            } header: {
                Text("选择要查看的应用")
            } footer: {
                Text("请自行打开对应应用或“设置”。本工具无法读取其他应用的缓存。")
            }
        }
        .navigationTitle("缓存向导")
    }
}

private struct GuideDetail: View {
    let guide: CleanupGuide

    var body: some View {
        List {
            Section("操作前请留意") {
                Label(guide.caution, systemImage: "exclamationmark.triangle")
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
                Text("参考路径尚未经真机核验。菜单可能随版本变化，请以本机提示为准，无法确认影响时请取消。")
            }
        }
        .navigationTitle(guide.app)
        .navigationBarTitleDisplayMode(.inline)
    }
}
