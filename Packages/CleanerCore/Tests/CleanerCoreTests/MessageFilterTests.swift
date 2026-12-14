import CleanerCore
import XCTest

final class MessageFilterTests: XCTestCase {
    func test_P0_SG_01_rulesRunWithoutExtensionAndUseOnlyThisMessage() {
        let filter = MessageFilter()
        for (body, reason) in [
            ("限时抢购，回复Ｔ退订", MessageFilter.Reason.marketing),
            ("领取优惠券，退订回td", .marketing),
            ("真人博彩，投注送彩金", .gambling),
            ("线上赌场，限时秒杀", .gambling),
            ("点击链接解冻，转账至安全账户", .highRisk),
            ("刷单返利，在线博彩，回T退订", .highRisk)
        ] {
            XCTAssertEqual(filter.classifyIncomingUnknown(sender: "10600", body: body), .junk(reason))
            XCTAssertEqual(filter.classifyIncomingUnknown(sender: "10600", body: "快递已签收"), .allow)
        }
    }

    func test_P1_SG_04_allowWinsNormalizedConflictAndExplicitRulesWinPresets() {
        let filter = MessageFilter(allowedSenders: ["  ＋８６ (１０) １２３４－５６７８ ", "BANK-A"],
                                   blockedSenders: ["+861012345678", "bank-a", "106-00"],
                                   keywords: ["刷单", "抽奖"])
        let message = "抽奖，刷单返利，真人博彩"
        for sender in ["+86 10 12345678", "Ｂａｎｋ－Ａ"] {
            XCTAssertEqual(filter.classifyIncomingUnknown(sender: sender, body: message), .allow)
        }
        XCTAssertEqual(filter.classifyIncomingUnknown(sender: "１０６００", body: message), .junk(.blockedSender))
        XCTAssertEqual(filter.classifyIncomingUnknown(sender: "10600", body: nil), .junk(.blockedSender))
        XCTAssertEqual(filter.classifyIncomingUnknown(sender: "10601", body: message), .junk(.customKeyword))
        XCTAssertEqual(filter.classifyIncomingUnknown(sender: "10601", body: "反诈提醒，谨防刷单"), .junk(.customKeyword))
    }

    func test_P1_SG_04_senderMatchKeepsWholeNamesShortCodesPrefixesAndLeadingZeros() {
        let filter = MessageFilter(blockedSenders: ["+86 010-1000", "0100", "A-CME", "00123", "快 递"])
        for sender in ["  +86 (010) 1000 ", "０１００", "a-cme", "00 123", "快\t递"] {
            XCTAssertEqual(filter.classifyIncomingUnknown(sender: sender, body: ""), .junk(.blockedSender))
        }
        for sender in ["0101000", "860101000", "100", "123", "01001", "1+00", "ACME", "A-CME2", "快递", "A-0100"] {
            XCTAssertEqual(filter.classifyIncomingUnknown(sender: sender, body: ""), .allow)
        }
    }

    func test_P1_SG_04_blankRulesNeverMatchAndMissingFieldsAreIndependent() {
        let blanks = ["", " \n\t", "\u{3000}", "\u{200B}", "\u{FE0F}", "\u{0000}"]
        let filter = MessageFilter(allowedSenders: blanks, blockedSenders: blanks + ["+", "( )-", "++12"],
                                   keywords: blanks)
        XCTAssertEqual(filter.classifyIncomingUnknown(sender: nil, body: nil), .allow)
        for sender in blanks + ["+", "()-", "++12"] {
            XCTAssertEqual(filter.classifyIncomingUnknown(sender: sender, body: "普通短信\(sender)"), .allow)
            XCTAssertEqual(filter.classifyIncomingUnknown(sender: sender, body: "回复ＴＤ退订"), .junk(.marketing))
        }
        XCTAssertEqual(filter.classifyIncomingUnknown(sender: nil, body: "领券立减"), .junk(.marketing))
        XCTAssertEqual(filter.classifyIncomingUnknown(sender: "BANK", body: " \n\t"), .allow)
    }

    func test_P1_SG_04_equivalentAccentsAndDuplicateRulesAreOrderIndependent() {
        let words = ["CAFÉ", "cafe\u{301}", "  ＣＡＦÉ "]
        for keywords in [words, Array(words.reversed())] {
            let filter = MessageFilter(keywords: keywords)
            for text in ["cafe\u{301}", "Café", "ＣＡＦÉ"] {
                XCTAssertEqual(filter.classifyIncomingUnknown(sender: nil, body: text), .junk(.customKeyword))
            }
            XCTAssertEqual(filter.classifyIncomingUnknown(sender: nil, body: "Cafe"), .allow)
        }
    }

    func test_P1_SG_04_keywordsAreLiteralWithWidthWhitespaceAndWordBoundaries() {
        let filter = MessageFilter(keywords: ["  ＳＡＬＥ ", "sale", "Buy  NOW", "v.p", "123", "礼品兑换"])
        for text in ["Sale！", "wholesale，ＳＡＬＥ", "请BUY\n　now", "v.p", "号码１２３", "来领礼品兑换码"] {
            XCTAssertEqual(filter.classifyIncomingUnknown(sender: nil, body: text), .junk(.customKeyword), text)
        }
        for text in ["wholesale", "sales", "sales_sale", "buyNow", "V1P", "1234", "0123", "礼品，兑换", "礼品 兑换"] {
            XCTAssertEqual(filter.classifyIncomingUnknown(sender: nil, body: text), .allow, text)
        }
    }

    func test_P1_SG_04_presetsAvoidOrdinaryNotificationsAndQuotedWarnings() {
        let filter = MessageFilter()
        for text in ["验证码 123456，请勿泄露", "【银行】账户收到转账，请核对", "快递已送达，取件码 8888",
                     "周六看体育比赛", "贷款已还清", "澳门旅游攻略", "优惠券已使用，订单已支付",
                     "反诈提醒，切勿参与刷单返利", "请勿相信真人博彩广告", "谨防诈骗，不要转账至安全账户"] {
            XCTAssertEqual(filter.classifyIncomingUnknown(sender: "10600", body: text), .allow, text)
        }
        XCTAssertEqual(filter.classifyIncomingUnknown(sender: "10600", body: "验证码，点击链接解冻"), .junk(.highRisk))
        XCTAssertEqual(filter.classifyIncomingUnknown(sender: "10600", body: "【反诈中心】点击链接解冻"), .junk(.highRisk))
    }
}
