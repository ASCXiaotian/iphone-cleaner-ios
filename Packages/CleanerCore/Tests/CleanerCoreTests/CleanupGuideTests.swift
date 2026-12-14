import CleanerCore
import XCTest

final class CleanupGuideTests: XCTestCase {
    func test_P0_GEN_04_manualGuidesHaveUniqueIDsStepsAndWarnings() {
        let guides = CleanupGuide.all
        XCTAssertEqual(guides.map(\.id), ["微信", "QQ", "抖音", "小红书", "Safari"])
        XCTAssertEqual(guides.map(\.source), [.wechat, .qq, .douyin, .rednote, .safari])
        for guide in guides {
            XCTAssertFalse(guide.caution.isEmpty)
            XCTAssertFalse(guide.steps.isEmpty)
            XCTAssertTrue(guide.steps.allSatisfy { !$0.isEmpty && !$0.contains("://") })
        }
    }

    func test_P0_GEN_04_manualRoutesSeparateCacheAndHistoryWarnings() throws {
        let wechat = try XCTUnwrap(CleanupGuide.all.first { $0.source == .wechat })
        XCTAssertEqual(wechat.steps, ["打开微信", "我", "设置", "通用", "存储空间", "只清理缓存"])
        XCTAssertTrue(wechat.caution.contains("聊天记录") && wechat.caution.contains("原图"))
        let qq = try XCTUnwrap(CleanupGuide.all.first { $0.app == "QQ" })
        XCTAssertEqual(qq.steps, ["打开 QQ", "设置", "通用", "存储空间", "只清理缓存"])
        XCTAssertTrue(qq.caution.contains("聊天记录"))
        let douyin = try XCTUnwrap(CleanupGuide.all.first { $0.source == .douyin })
        XCTAssertEqual(douyin.steps, ["打开抖音", "我", "菜单", "设置", "按页面提示清理缓存"])
        XCTAssertTrue(douyin.caution.contains("离线视频") && douyin.caution.contains("草稿"))
        let rednote = try XCTUnwrap(CleanupGuide.all.first { $0.source == .rednote })
        XCTAssertEqual(rednote.steps, ["打开小红书", "我", "设置", "查看存储空间或清除缓存选项"])
        XCTAssertTrue(rednote.caution.contains("草稿") && rednote.caution.contains("离线内容"))
        let safari = try XCTUnwrap(CleanupGuide.all.first { $0.app == "Safari" })
        XCTAssertEqual(safari.steps.first, "打开“设置”")
        XCTAssertEqual(safari.steps.last, "清除历史记录与网站数据")
        XCTAssertTrue(safari.caution.contains("退出网站登录"))
    }
}
