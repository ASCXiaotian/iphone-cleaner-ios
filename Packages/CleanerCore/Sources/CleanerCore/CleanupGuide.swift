/// 只提供人工操作路径，不接收 URL 或脚本。
public struct CleanupGuide: Identifiable, Equatable {
    public var id: String { app }
    public let source: MeasurementSource
    public var app: String { source.title }
    public let steps: [String]
    public let caution: String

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
            caution: "清除历史记录与网站数据会退出网站登录。确认清除范围后再操作。"
        )
    ]
}
