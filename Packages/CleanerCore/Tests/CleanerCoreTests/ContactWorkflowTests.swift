import CleanerCore
import XCTest

final class ContactWorkflowTests: XCTestCase {
    typealias Value = ContactCard.Value
    let phone = Value(.phone, label: "手机", value: "（０００）１２３－４５６７")
    let other = Value(.phone, label: "工作", value: "0001234567")
    let mail = Value(.email, label: "学校", value: "test@example.invalid")
    let alternate = Value(.email, label: "其他", value: "Ｔｅｓｔ＠ｅｘａｍｐｌｅ．ｉｎｖａｌｉｄ")
    let address = Value(.address, label: "工作", value: "测试街")

    func card(_ id: String, _ values: [Value], _ fields: [ContactCard.Field: String] = [:]) -> ContactCard {
        ContactCard(id: id, containerID: "local", fields: fields, values: values)
    }

    func read(_ cards: [ContactCard], version: UInt8 = 1) -> ContactRead {
        let records = cards.map {
            ContactSnapshot(card: $0, version: "v", isUnified: false, access: .writable, canPreserveAllFields: true)
        }
        return ContactRead(sequence: UInt64(version), authorization: .full(revision: "local"),
                           records: records, databaseVersion: Data([version]))
    }

    private func accountRead(_ kind: ContactDefaultContainer.Kind, defaultID: String? = "one",
                             containers: [String] = ["one", "one"], sequence: UInt64 = 1,
                             restricted: Bool = false, secondAccess: ContactSnapshot.Access? = nil) -> ContactRead {
        let account = ContactDefaultContainer(defaultID: defaultID, containers: [("one", kind), ("two", kind)])
        let records = containers.enumerated().map { index, container in
            let card = ContactCard(id: String(index), containerID: container, fields: [:],
                                   values: index == 0 ? [phone] : [other, mail])
            let eligible = account?.access(for: container) ?? .unknown
            return ContactSnapshot(card: card, version: "v", isUnified: false,
                                   access: index == 1 ? secondAccess ?? eligible : eligible, canPreserveAllFields: true)
        }
        let revision = account?.revision ?? "excluded"
        let scope: ContactRead.Authorization = restricted
            ? .limited(revision: revision, visibleIDs: ["0", "1"]) : .full(revision: revision)
        return ContactRead(sequence: sequence, authorization: scope, records: records, databaseVersion: Data([1]))
    }

    func test_P0_CT_04_P06_onlySupportedDefaultsProduceCandidates() throws {
        for kind in [ContactDefaultContainer.Kind.local, .cardDAV] {
            let allowed = accountRead(kind)
            XCTAssertEqual(try allowed.candidates().first?.records.map(\.id), ["0", "1"])
            let chosen = try ContactParticipants(read: allowed, selectedIDs: ["0", "1"], groupIDs: ["0", "1"])
            for excluded in [accountRead(kind, defaultID: "two"), accountRead(kind, defaultID: nil),
                             accountRead(kind, containers: ["one", "two"]), accountRead(.exchange),
                             accountRead(.unknown), accountRead(kind, secondAccess: .readOnly),
                             accountRead(kind, secondAccess: .managed)] {
                XCTAssertTrue(try excluded.candidates().isEmpty)
                XCTAssertThrowsError(try chosen.validate(excluded))
            }
            XCTAssertThrowsError(try chosen.validate(accountRead(kind, restricted: true)))
            XCTAssertThrowsError(try chosen.validate(accountRead(kind == .local ? .cardDAV : .local)))
        }
        for id in ["", " one", "missing", "one"] {
            XCTAssertNil(ContactDefaultContainer(defaultID: id, containers: [("one", .local), ("one", .cardDAV)]))
        }
    }

    func test_P0_CT_01_CT_02_CT_07_cardDAVRevalidatesAndPreservesEverySource() throws {
        let read = accountRead(.cardDAV)
        let preview = try ContactMergePreview(read: read, selectedIDs: ["0", "1"], targetID: "0")
        let plan = try preview.plan(choices: [:], decisions: [0: .add(mail)], userSelectedVCF: "sample.vcf")
        func backedUp() throws -> ContactMergeSession {
            let session = ContactMergeSession()
            let cards = try session.beginExport(plan, reloaded: accountRead(.cardDAV, sequence: 2))
            try session.verifyBackup(savedTo: "sample.vcf", readFrom: "sample.vcf", cards: cards.reversed())
            return session
        }
        for changed in [accountRead(.cardDAV, defaultID: "two", sequence: 3), accountRead(.local, sequence: 3),
                        accountRead(.cardDAV, sequence: 3, restricted: true)] {
            let session = try backedUp()
            XCTAssertThrowsError(try session.submit(confirmed: plan, reloaded: changed, inForeground: true, journaled: true))
        }
        let target = ContactSnapshot(card: plan.mergedTarget, version: "v2", isUnified: false,
                                     access: .eligibleDefault, canPreserveAllFields: true)
        let after = ContactRead(sequence: 4, authorization: read.authorization, records: [target, read.records[1]])
        let missing = ContactRead(sequence: 4, authorization: read.authorization, records: [target])
        for (result, returned, expected) in [
            (ContactMergeSession.WriteResult.failed, read, ContactMergeSession.Outcome.failed),
            (.unknown, after, .unknown), (.saved, missing, .savedUnverified), (.saved, after, .verified)
        ] {
            let session = try backedUp()
            let write = try session.submit(confirmed: plan, reloaded: accountRead(.cardDAV, sequence: 3),
                                           inForeground: true, journaled: true)
            XCTAssertEqual(write.target.values, [phone, mail])
            XCTAssertEqual(try session.finish(write, result: result, readBack: returned), expected)
            XCTAssertThrowsError(try session.finish(write, result: .saved, readBack: after))
        }
        XCTAssertTrue(ContactCard.alreadyMerged(after.records.map(\.card), completed: []))
    }

    func test_P0_CT_06_P05_widthPhoneEmailAndMissingAreIndependent() throws {
        let a = card("a", [phone, mail])
        let b = card("b", [other])
        let c = card("c", [alternate])
        let d = card("d", [], [.name: "　 \n"])
        let e = card("e", [], [.nickname: "测试"])
        let f = card("f", [Value(.phone, label: nil, value: "12")])
        let result = read([f, a, c, b, d, e])
        XCTAssertEqual(try result.candidates().map { $0.records.map(\.id) }, [["a", "b"], ["a", "c"]])
        XCTAssertEqual(result.records.filter { $0.projection.missingDetails }.map(\.card.id), ["d"])
        for value in ["", " @", "a@b@c", "a@", "@b", "a @b", "a\n@b", "a\u{0}@b"] {
            let invalid = Value(.email, label: nil, value: value)
            XCTAssertTrue(try read([card("a", [invalid]), card("b", [invalid])]).candidates().isEmpty)
        }
    }

    func test_P0_CT_06_P02_everySingleAndMultiValueRequiresAnExplicitChoice() throws {
        let a = card("a", [phone], [.familyName: "甲"])
        let b = card("b", [other, mail, alternate, mail, address, address], [.name: "乙", .familyName: "丙"])
        let preview = try ContactMergePreview(read: read([a, b]), selectedIDs: ["b", "a"], targetID: "a")
        XCTAssertEqual(preview.additions, [[mail, alternate], [address]])
        let choices: [ContactCard.Field: String] = [.name: "", .familyName: "甲"]
        XCTAssertThrowsError(try preview.plan(choices: choices, decisions: [:], userSelectedVCF: "x.vcf"))
        XCTAssertThrowsError(try preview.plan(choices: choices, decisions: [0: .add(phone), 1: .keep], userSelectedVCF: "x.vcf"))
        XCTAssertThrowsError(try preview.plan(choices: choices, decisions: [0: .keep, 1: .keep], userSelectedVCF: "x.vcf"))
        let plan = try preview.plan(choices: choices, decisions: [0: .add(alternate), 1: .keep], userSelectedVCF: "x.vcf")
        XCTAssertEqual(plan.mergedTarget.values, [phone, alternate])
        XCTAssertEqual(plan.mergedTarget.fields, a.fields)
        XCTAssertEqual(plan.changedFields, ["email"])
        let all = try preview.plan(choices: [.name: "乙", .familyName: "丙"],
                                   decisions: [0: .add(mail), 1: .add(address)], userSelectedVCF: "x.vcf")
        XCTAssertEqual(all.changedFields, ["address", "email", "familyName", "name"])
        XCTAssertTrue(all.mergedTarget.includes(b))
        XCTAssertFalse(b.includes(a))
    }

    func test_P0_CT_02_P09_normalizedValuesNeverGetAppendedTwiceOrRelabeled() throws {
        let a = card("a", [phone, mail, address])
        let b = card("b", [other, alternate, alternate])
        XCTAssertTrue(a.includes(b))
        XCTAssertFalse(b.includes(a))
        let again = try ContactMergePreview(read: read([a, b]), selectedIDs: ["a", "b"], targetID: "a")
        let partial = card("c", [Value(.phone, label: nil, value: "12"), Value(.email, label: nil, value: "test")])
        XCTAssertTrue(partial.includes(partial))
        XCTAssertFalse(ContactCard.alreadyMerged([a], completed: []))
        XCTAssertTrue(ContactCard.alreadyMerged([a, b, card("d", [mail])], completed: []))
        let different = card("d", [mail], [.familyName: "测试"])
        XCTAssertFalse(ContactCard.alreadyMerged([a, b, different], completed: []))
        XCTAssertTrue(ContactCard.alreadyMerged([a, b, different], completed: [["a", "d"]]))
        XCTAssertTrue(again.additions.isEmpty)
        XCTAssertThrowsError(try again.plan(choices: [:], decisions: [:], userSelectedVCF: "x.vcf")) {
            XCTAssertEqual($0 as? ContactMergeError, .unchangedTarget)
        }
    }

    func test_P0_GEN_01_P0_CT_07_explicitSubsetBindsAllOverlapsAndDatabaseVersion() throws {
        let a = card("a", [mail, phone])
        let b = card("b", [other])
        let c = card("c", [phone])
        let d = card("d", [mail])
        let before = read([a, b, c])
        let selection = try ContactParticipants(read: before, selectedIDs: ["a", "b"], groupIDs: ["a", "b", "c"])
        XCTAssertNoThrow(try selection.validate(read([c, b, a])))
        XCTAssertTrue(try read([d]).candidates().isEmpty)
        XCTAssertThrowsError(try selection.validate(read([a, b, c, d])))
        XCTAssertThrowsError(try selection.validate(read([a, b, c], version: 2)))
        XCTAssertThrowsError(try selection.validate(read([a, b])))
        XCTAssertThrowsError(try ContactParticipants(read: before, selectedIDs: ["a"], groupIDs: ["a", "b", "c"]))
        XCTAssertThrowsError(try ContactParticipants(read: before, selectedIDs: ["a", "b"], groupIDs: ["a", "b"]))
    }

    func test_P0_CT_01_P01_perCardUIDBindsIdenticalCardsWithoutAssumingOrder() throws {
        let a = card("a", [mail])
        let b = card("b", [mail])
        let record = "BEGIN:VCARD\nVERSION:3.0\nUID:old\n continuation\nFN:Test\n fold\nEND:VCARD\n"
        let archive = try ContactVCF(cards: [a, b]) { _ in Data(record.utf8) }
        let content = String(decoding: archive.data, as: UTF8.self)
        XCTAssertFalse(content.contains("UID:old"))
        XCTAssertFalse(content.contains("continuation"))
        XCTAssertTrue(content.contains(" fold"))
        let cards = content.components(separatedBy: "BEGIN:VCARD").dropFirst().map { "BEGIN:VCARD" + $0 }
        XCTAssertEqual(cards.count, 2)
        XCTAssertNotEqual(cards.first, cards.last)
        func restore(_ data: Data) throws -> [ContactCard] {
            try archive.verify(data) { _, id, container in
                XCTAssertEqual(container, "local")
                return self.card(id, [self.mail])
            }
        }
        XCTAssertEqual(try restore(archive.data), [a, b])
        XCTAssertEqual(try restore(Data(cards.reversed().joined().utf8)), [b, a])
        XCTAssertThrowsError(try restore(Data((cards[0] + cards[0]).utf8)))
        XCTAssertThrowsError(try restore(Data(cards[0].utf8)))
        XCTAssertThrowsError(try restore(Data(content.replacingOccurrences(of: "Test", with: "Fake").utf8)))
        XCTAssertThrowsError(try restore(Data(content.replacingOccurrences(of: "END", with: "XXX").utf8)))
        XCTAssertThrowsError(try archive.verify(archive.data) { _, _, _ in a })
    }

    func test_P0_CT_01_P0_CT_02_refuseMalformedAndNoteBearingPayloadsBeforeSaving() {
        let a = card("a", [mail])
        XCTAssertThrowsError(try ContactVCF(cards: []) { _ in Data() })
        XCTAssertThrowsError(try ContactVCF(cards: [a]) { _ in Data("BEGIN:VCARD\nEND:VCARD".utf8) })
        for invalid in ["", "BEGIN:VCARD\nEND:VCARD", "NOTE:bad", "item1.note;TYPE=foo:bad", "END:VCARD", "malformed"] {
            let input = invalid.isEmpty ? Data([255]) : Data("BEGIN:VCARD\nVERSION:4.0\n\(invalid)\nEND:VCARD".utf8)
            XCTAssertThrowsError(try ContactVCF(cards: [a]) { _ in input })
        }
    }
}
