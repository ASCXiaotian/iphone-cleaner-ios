import CleanerCore
import XCTest

final class CleanupGuideTests: XCTestCase {
    func test_P0_GEN_04_manualGuidesHaveUniqueIDsStepsAndWarnings() {
        let guides = CleanupGuide.all
        XCTAssertEqual(guides.map(\.id), ["微信", "QQ", "抖音", "小红书", "Safari",
                                         "哔哩哔哩", "淘宝", "快手", "iOS 系统数据暴涨排查指南"])
        XCTAssertEqual(guides.map(\.source), [.wechat, .qq, .douyin, .rednote, .safari,
                                             .bilibili, .taobao, .kuaishou, .systemData])
        for guide in guides {
            XCTAssertFalse(guide.caution.isEmpty)
            XCTAssertFalse(guide.steps.isEmpty)
            let copy = guide.steps + [guide.scopeNotice, guide.caution]
            XCTAssertTrue(copy.allSatisfy { !$0.isEmpty && !$0.contains("://") })
            if guide.source != .systemData {
                XCTAssertTrue(guide.scopeNotice.contains("本 App 不能删除这个 App 的数据"))
            }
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

    func test_P0_GEN_04_newAppRoutesProtectOfflineMediaDraftsAndChat() throws {
        let routes: [(MeasurementSource, [String], String)] = [
            (.bilibili, ["我的", "设置", "缓存设置", "取消"], "离线"),
            (.taobao, ["我的淘宝", "设置", "通用", "清除缓存"], "聊天记录"),
            (.kuaishou, ["菜单", "设置", "存储空间", "临时缓存"], "草稿")
        ]
        for (source, menus, warning) in routes {
            let guide = try XCTUnwrap(CleanupGuide.all.first { $0.source == source })
            let steps = guide.steps.joined()
            for menu in menus { XCTAssertTrue(steps.contains(menu), menu) }
            XCTAssertTrue(guide.caution.contains(warning))
        }
    }

    func test_P1_SB_03_systemGuideSeparatesWholeDeviceReadingsAndPersonalData() throws {
        let guide = try XCTUnwrap(CleanupGuide.all.first { $0.source == .systemData })
        for phrase in ["无法读取或清理", "整机可用空间", "不保证释放"] {
            XCTAssertTrue(guide.scopeNotice.contains(phrase), phrase)
        }
        let steps = guide.steps.joined()
        for phrase in ["iPhone 储存空间", "其他类别", "Safari 浏览器", "高级", "网站数据", "退出登录",
                       "iOS 16、17", "信息", "大附件", "查看全部", "语音备忘录", "所有录音",
                       "未安装", "删除更新", "跳过", "重新下载", "重启", "可能自行回收"] {
            XCTAssertTrue(steps.contains(phrase), phrase)
        }
        for phrase in ["备份", "iCloud", "其他设备", "最近删除", "永久丢失", "不能保证"] {
            XCTAssertTrue(guide.caution.contains(phrase), phrase)
        }
    }
}
