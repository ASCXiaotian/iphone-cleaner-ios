/// 只提供人工操作路径，不接收 URL 或脚本。
public struct CleanupGuide: Identifiable, Equatable {
    public var id: String { app }
    public let app: String
    public let steps: [String]
    public let caution: String

    public static let all: [CleanupGuide] = [
        CleanupGuide(
            app: "微信",
            steps: ["我", "设置", "通用", "存储空间", "缓存"],
            caution: "只查看缓存项，避开聊天记录和聊天文件。"
        ),
        CleanupGuide(
            app: "QQ",
            steps: ["头像", "设置", "通用", "存储空间", "清理缓存"],
            caution: "先确认缓存范围，保留聊天记录和下载的文件。"
        ),
        CleanupGuide(
            app: "抖音",
            steps: ["我", "右上角菜单", "设置", "清理占用空间", "缓存"],
            caution: "请保留本地草稿和需要的离线视频。"
        ),
        CleanupGuide(
            app: "小红书",
            steps: ["我", "菜单", "设置", "清理缓存"],
            caution: "先备份未发布的笔记，找不到对应入口时请停止。"
        ),
        CleanupGuide(
            app: "Safari",
            steps: ["系统设置", "App（旧版系统跳过）", "Safari 浏览器", "高级", "网站数据"],
            caution: "移除网站数据可能导致退出登录或丢失网站偏好。"
        )
    ]
}
