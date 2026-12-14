import CleanerCore
import XCTest

final class SMSRulesTests: XCTestCase {
    private let scope = "installation-A"

    func test_P1_SG_04_onlyEnabledRulesAndExplicitPresetsRun() throws {
        let allow = try XCTUnwrap(SMSRule(kind: .allowSender, value: " +12 300 "))
        let block = try XCTUnwrap(SMSRule(kind: .blockSender, value: "+12(300)"))
        let word = try XCTUnwrap(SMSRule(kind: .keyword, value: " special "))
        var rules = [allow, block, word]
        XCTAssertEqual(allow.value, "+12 300")
        XCTAssertFalse(allow.conflicts(with: block))
        func decide(_ sender: String?, _ body: String?) throws -> MessageFilter.Decision {
            let data = try SMSRules(rules, scope: scope).encoded()
            XCTAssertEqual(try SMSRules.decode(data).rules, rules)
            return SMSRules.classify(data, scope: scope, sender: sender, body: body)
        }
        XCTAssertEqual(try decide("+12300", "Special"), .allow)
        rules[0].enabled = false
        XCTAssertEqual(try decide("+12300", nil), .junk(.blockedSender))
        XCTAssertEqual(try decide(nil, "Special"), .junk(.customKeyword))
        XCTAssertEqual(try decide(nil, "刷单返利"), .allow)
        rules[2].enabled = false
        XCTAssertEqual(try decide(nil, "Special"), .allow)

        for (kind, text, reason) in [(SMSRule.Kind.highRisk, "刷单返利", MessageFilter.Reason.highRisk),
                                     (.gambling, "真人博彩", .gambling), (.marketing, "限时抢购", .marketing)] {
            XCTAssertTrue(kind.isPreset)
            rules = [try XCTUnwrap(SMSRule(kind: kind))]
            XCTAssertEqual(try decide(nil, text), .junk(reason))
            XCTAssertEqual(try decide(nil, "反诈提醒：" + text), .allow)
            rules[0].enabled = false
            XCTAssertEqual(try decide(nil, text), .allow)
            rules.removeAll()
            XCTAssertEqual(try decide(nil, text), .allow)
        }
        XCTAssertFalse(word.kind.isPreset)
    }

    func test_P1_SG_04_rejectsInvalidAndDuplicateRulesOnWriteAndRead() throws {
        XCTAssertNil(SMSRule(kind: .keyword, value: " \u{200B} "))
        XCTAssertNil(SMSRule(kind: .blockSender, value: " +() "))
        XCTAssertNil(SMSRule(kind: .marketing, value: "other"))
        XCTAssertNil(SMSRule(kind: .keyword, value: String(repeating: "A", count: 513)))
        let rule = try XCTUnwrap(SMSRule(kind: .keyword, value: "Abc"))
        let duplicate = try XCTUnwrap(SMSRule(kind: .keyword, value: "ＡＢＣ"))
        XCTAssertTrue(rule.conflicts(with: duplicate))
        let many = (0...500).compactMap { SMSRule(kind: .keyword, value: String($0)) }
        for rules in [[rule, rule], [rule, duplicate], many] {
            let snapshot = SMSRules(rules, scope: scope)
            XCTAssertThrowsError(try snapshot.encoded())
            XCTAssertThrowsError(try SMSRules.decode(JSONEncoder().encode(snapshot)))
        }
    }

    func test_P1_SG_03_missingCorruptOldOrStaleSnapshotsAllow() throws {
        let rule = try XCTUnwrap(SMSRule(kind: .marketing))
        let bytes = try SMSRules([rule], scope: scope).encoded()
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        json["version"] = 0
        let old = try JSONSerialization.data(withJSONObject: json)
        XCTAssertThrowsError(try SMSRules.decode(Data(count: 2 * 1024 * 1024 + 1)))
        for data in [nil, Data(), bytes.dropLast(), old, try SMSRules([], scope: scope).encoded(),
                     try SMSRules([rule], scope: "installation-B").encoded()] {
            XCTAssertEqual(SMSRules.classify(data, scope: scope, sender: nil, body: "限时抢购"), .allow)
        }
        XCTAssertEqual(SMSRules.classify(bytes, scope: "", sender: nil, body: "限时抢购"), .allow)
    }

    func test_P1_SG_03_matchingExpandedIdentifiersAndInstallScopeRequired() throws {
        let group = ["group", "fixture", "sms"].joined(separator: ".")
        let app = URL(fileURLWithPath: "/install-A/Fake.app")
        let id = "com.example.Fake.SMSFilter"
        func channel(_ host: String?, _ plugin: String?, at url: URL? = nil) -> SMSChannel? {
            SMSChannel(appGroup: host, extensionGroup: plugin, extensionID: id, appURL: url ?? app)
        }
        for bad in [nil, "", " ", group + " ", group + "..x", group + "/", "$(SMS_APP_GROUP)", "invalid.id"] {
            XCTAssertNil(channel(bad, bad))
        }
        XCTAssertNil(channel(group, nil))
        XCTAssertNil(channel(group, group + "2"))
        XCTAssertNil(SMSChannel(appGroup: group, extensionGroup: group, extensionID: "../bad", appURL: app))
        let original = try XCTUnwrap(channel(group, group))
        XCTAssertEqual(original.group, group)
        XCTAssertEqual(original.file(in: URL(fileURLWithPath: "/test")).path, "/test/" + id + "/rules.json")
        let replacement = try XCTUnwrap(channel(group, group, at: URL(fileURLWithPath: "/install-B/Fake.app")))
        XCTAssertNotEqual(original.scope, replacement.scope)
    }
}
