import CleanerCore
import XCTest

final class CleanupGuideTests: XCTestCase {
    func test_P0_GEN_04_manualGuidesHaveUniqueIDsStepsAndWarnings() {
        let guides = CleanupGuide.all
        XCTAssertEqual(guides.map(\.id), ["微信", "QQ", "抖音", "小红书", "Safari"])
        for guide in guides {
            XCTAssertFalse(guide.caution.isEmpty)
            XCTAssertFalse(guide.steps.isEmpty)
            XCTAssertTrue(guide.steps.allSatisfy { !$0.isEmpty && !$0.contains("://") })
        }
    }

    func test_P0_GEN_04_manualRoutesSeparateCacheAndHistoryWarnings() throws {
        let qq = try XCTUnwrap(CleanupGuide.all.first { $0.app == "QQ" })
        XCTAssertEqual(qq.steps, ["打开 QQ", "设置", "通用", "存储空间", "只清理缓存"])
        let safari = try XCTUnwrap(CleanupGuide.all.first { $0.app == "Safari" })
        XCTAssertEqual(safari.steps.first, "打开“设置”")
        XCTAssertEqual(safari.steps.last, "清除历史记录与网站数据")
        XCTAssertTrue(safari.caution.contains("退出网站登录"))
    }
}
