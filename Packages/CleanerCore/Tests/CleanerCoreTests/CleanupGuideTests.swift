import CleanerCore
import XCTest

final class CleanupGuideTests: XCTestCase {
    func testManualGuidesHaveUniqueIDsStepsAndWarnings() {
        let guides = CleanupGuide.all
        XCTAssertEqual(guides.map(\.id), ["微信", "QQ", "抖音", "小红书", "Safari"])
        for guide in guides {
            XCTAssertFalse(guide.caution.isEmpty)
            XCTAssertFalse(guide.steps.isEmpty)
            XCTAssertTrue(guide.steps.allSatisfy { !$0.isEmpty && !$0.contains("://") })
        }
    }
}
