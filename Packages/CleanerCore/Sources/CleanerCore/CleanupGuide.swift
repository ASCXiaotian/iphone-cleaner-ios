/// 只提供人工操作路径，不接收 URL 或脚本。
public struct CleanupGuide: Identifiable, Equatable {
    public var id: String { app }
    public let source: MeasurementSource
    public var app: String { source.title }
    public let steps: [String]
    public let caution: String

    public var scopeNotice: String {
        if source == .systemData {
            return "本 App 无法读取或清理“系统数据”。请手动排查，测量只反映整机可用空间，不保证释放空间。"
        }
        return "本 App 不能删除这个 App 的数据。请在对应 App 或系统设置里手动操作。"
    }

    public static let all: [CleanupGuide] = [
        CleanupGuide(
            source: .wechat,
            steps: ["打开微信", "我", "设置", "通用", "存储空间", "只清理缓存"],
            caution: "清理聊天记录或删除原图会丢失内容。"
        ),
        CleanupGuide(
            source: .qq,
            steps: ["打开 QQ", "设置", "通用", "存储空间", "只清理缓存"],
            caution: "清理聊天记录会丢失内容。请保留聊天记录和下载的文件。"
        ),
        CleanupGuide(
            source: .douyin,
            steps: ["打开抖音", "我", "菜单", "设置", "按页面提示清理缓存"],
            caution: "可能清掉离线视频和部分草稿，请先备份，以抖音页面上的说明为准。"
        ),
        CleanupGuide(
            source: .rednote,
            steps: ["打开小红书", "我", "设置", "查看存储空间或清除缓存选项"],
            caution: "可能影响草稿或离线内容，请先备份，以小红书页面上的说明为准。"
        ),
        CleanupGuide(
            source: .safari,
            steps: ["打开“设置”", "App（iOS 16、17 跳过）", "Safari 浏览器", "清除历史记录与网站数据"],
            caution: "清除历史记录与网站数据会退出网站登录。想保留历史记录，可改在“高级 → 网站数据”查看。移除网站数据也可能需要重新登录。"
        ),
        CleanupGuide(
            source: .bilibili,
            steps: [
                "打开哔哩哔哩，进入“我的 → 设置 → 缓存设置”。",
                "核对清理范围，只清理可重新加载的临时缓存。若无法排除已缓存的视频，请取消。",
                "如页面提示重启 App，请重新打开哔哩哔哩。"
            ],
            caution: "已缓存的视频可能是你保留的离线内容，误删后可能无法重新下载。操作前请确认能重新登录。"
        ),
        CleanupGuide(
            source: .taobao,
            steps: [
                "打开淘宝，进入“我的淘宝 → 设置 → 通用”。",
                "找到“清除缓存”。部分版本会先显示储存空间明细，确认范围只含临时缓存后再操作。"
            ],
            caution: "请先保存未提交的内容，保留聊天记录和本地文件。若页面还会删除其他数据，请取消。"
        ),
        CleanupGuide(
            source: .kuaishou,
            steps: [
                "打开快手，从“我”右上角的菜单进入“设置”。部分版本的菜单在首页左上角。",
                "在“存储空间”里查看临时缓存，部分版本直接显示“清理缓存”。",
                "只清理能重新加载的缓存。看不清范围时请取消。"
            ],
            caution: "草稿、本地作品和下载的素材可能没有其他副本。请先备份，不要将它们当作缓存删除。"
        ),
        CleanupGuide(
            source: .systemData,
            steps: [
                "打开“设置 → 通用 → iPhone 储存空间”，等统计完成，分别查看“系统数据”和各 App 的占用。信息附件和录音可能计入其他类别。",
                "想重启时，先保存工作。在“设置 → 通用 → 关机”拖动滑块，关机后按住侧边按钮开机。重启后再看储存空间。空间不足时，iOS 可能自行回收部分缓存和临时文件。",
                "到“设置 → App → Safari 浏览器 → 高级 → 网站数据”查看。iOS 16、17 跳过“App”。“移除所有网站数据”会保留历史记录，但可能让网站退出登录。",
                "打开“信息”中的对话，点顶部姓名，在“照片”中查看视频等大附件。iOS 18 及更早版本可点“查看全部”。先另存重要附件。要删除单个附件，可在对话中长按它，点“更多”并核对选择。",
                "在“语音备忘录 → 所有录音”中试听较长的录音。先导出重要录音并确认副本能播放。确实不需要的录音，选中后可点删除按钮。",
                "在“iPhone 储存空间”列表中找已下载但未安装的 iOS 更新包。只有单独列出且显示“删除更新”时才可移除。找不到就跳过，以后安装需重新下载。"
            ],
            caution: "附件和录音是个人数据。开启相应的 iCloud 同步后，删除也会影响其他设备。“最近删除”仍可能占用空间，内容可能永久丢失。请先核对备份。重启或移除这些项目都不能保证“系统数据”减少。"
        )
    ]
}
