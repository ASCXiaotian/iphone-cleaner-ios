import CleanerCore
import XCTest

// 这些用例模拟用户逐项同意所有单一新增值。冲突仍须每项显式指定。
private extension ContactMergePreview {
    func plan(choices: [ContactCard.Field: String], userSelectedVCF: String) throws -> ContactMergePlan {
        var selected = choices
        for (key, values) in options where conflicts[key] == nil {
            selected[key] = values.first(where: { !$0.isEmpty })
        }
        let decisions = Dictionary(uniqueKeysWithValues: additions.indices.map { ($0, Decision.add(additions[$0][0])) })
        return try plan(choices: selected, decisions: decisions, userSelectedVCF: userSelectedVCF)
    }
}

final class ContactMergeTests: XCTestCase {
    private let file = "picked/contacts.vcf"
    private let phone = ContactCard.Value(.phone, label: "手机", value: "1234567")
    private let work = ContactCard.Value(.phone, label: "工作", value: "1234567")
    private let email = ContactCard.Value(.email, label: nil, value: "a@example.org")
    private let address = ContactCard.Value(.address, label: "家", value: " 甲街 ")
    private let full = ContactRead.Authorization.full(revision: "scope-1")
    private let limited = ContactRead.Authorization.limited(revision: "scope-1", visibleIDs: ["a", "b"])

    private func card(_ id: String, _ fields: [ContactCard.Field: String] = [:],
                      _ values: [ContactCard.Value]? = nil, container: String = "local") -> ContactCard {
        ContactCard(id: id, containerID: container, fields: fields, values: values ?? [phone])
    }

    private var a: ContactCard { card("a", [.name: "甲"], [phone, address]) }
    private var b: ContactCard { card("b", [.organization: "乙"], [work, email, email]) }
    private var merged: ContactCard {
        card("a", [.name: "甲", .organization: "乙"], [phone, address, email])
    }

    private func record(_ card: ContactCard, version: String = "1", unified: Bool = false,
                        access: ContactSnapshot.Access = .writable, complete: Bool = true) -> ContactSnapshot {
        ContactSnapshot(card: card, version: version, isUnified: unified, access: access,
                        canPreserveAllFields: complete)
    }

    private func read(_ sequence: UInt64, _ records: [ContactSnapshot]? = nil,
                      scope: ContactRead.Authorization? = nil) -> ContactRead {
        ContactRead(sequence: sequence, authorization: scope ?? full, records: records ?? [record(b), record(a)])
    }

    private func preview(_ read: ContactRead, ids: [String] = ["b", "a"],
                         target: String? = "a") throws -> ContactMergePreview {
        try ContactMergePreview(read: read, selectedIDs: ids, targetID: target)
    }

    private func plan(_ scope: ContactRead.Authorization? = nil) throws -> ContactMergePlan {
        try preview(read(1, scope: scope)).plan(choices: [:], userSelectedVCF: file)
    }

    private func backedUp(_ plan: ContactMergePlan) throws -> ContactMergeSession {
        let session = ContactMergeSession()
        let cards = try session.beginExport(plan, reloaded: read(2, scope: plan.preview.authorization))
        XCTAssertEqual(cards, [a, b])
        try session.verifyBackup(savedTo: file, readFrom: file, cards: [b, a])
        return session
    }

    private func submit(_ session: ContactMergeSession, _ plan: ContactMergePlan?,
                        _ read: ContactRead?) throws -> ContactTargetWrite {
        try session.submit(confirmed: plan, reloaded: read, inForeground: true, journaled: true)
    }

    func test_P0_CT_01_requiresSuccessfulExportAndIndependentReadOfPickedVCF() throws {
        let preview = try preview(read(1))
        for name in ["", " ", "backup.json", "contacts.vcf.txt", "picked/.vcf", "picked/contacts.vcf/"] {
            XCTAssertThrowsError(try preview.plan(choices: [:], userSelectedVCF: name))
        }
        let plan = try plan()
        let failures: [(String?, String?, [ContactCard]?)] = [
            (nil, file, [a, b]), (file, nil, [a, b]), (file, file, nil),
            ("x.vcf", "x.vcf", [a, b]), (file, "x.vcf", [a, b])
        ]
        for (saved, loaded, cards) in failures {
            let session = ContactMergeSession()
            _ = try session.beginExport(plan, reloaded: read(2))
            XCTAssertThrowsError(try session.verifyBackup(savedTo: saved, readFrom: loaded, cards: cards))
            XCTAssertThrowsError(try session.verifyBackup(savedTo: file, readFrom: file, cards: [a, b]))
            XCTAssertThrowsError(try submit(session, plan, read(3)))
        }
    }

    func test_P0_CT_01_verifiesCountIdentityLabelsMultiplicityAndRawFieldsPerCard() throws {
        let plan = try plan()
        let malformed = [
            [], [a], [b], [a, b, b], [a, a], [a, card("c", b.fields, b.values)],
            [a, card("b", b.fields, b.values, container: "other")],
            [card("a", b.fields, b.values), card("b", a.fields, a.values)],
            [a, card("b", b.fields, [phone, email, email])],
            [a, card("b", b.fields, [work, email])],
            [a, card("b", b.fields, [work, email, email, email])],
            [a, card("b", b.fields, [work, email, .init(.email, label: "", value: email.value)])],
            [a, card("b", b.fields, [work, email, .init(.url, label: nil, value: email.value)])],
            [card("a", a.fields, [phone, .init(.address, label: "家", value: "甲街")]), b],
            [card("a", [:], a.values), b], [a, card("b", [.organization: "丙"], b.values)]
        ]
        for cards in malformed {
            let session = ContactMergeSession()
            _ = try session.beginExport(plan, reloaded: read(2))
            XCTAssertThrowsError(try session.verifyBackup(savedTo: file, readFrom: file, cards: cards)) {
                XCTAssertEqual($0 as? ContactMergeError, .invalidBackup)
            }
            XCTAssertThrowsError(try submit(session, plan, read(3)))
        }
        let session = ContactMergeSession()
        _ = try session.beginExport(plan, reloaded: read(2))
        try session.verifyBackup(savedTo: file, readFrom: file, cards: [card("b", b.fields, [email, work, email]), a])
        XCTAssertEqual(try submit(session, plan, read(3)).target, merged)
    }

    func test_P0_CT_02_writesOnlyChosenTargetAndVerifiesEveryOriginalSource() throws {
        let c = card("c", [.nickname: "丙"], [phone, email, address])
        let records = [record(c), record(b), record(a)]
        let review = try preview(read(1, records), ids: ["a", "c", "b"], target: "c")
        let plan = try review.plan(choices: [:], userSelectedVCF: file)
        XCTAssertEqual(plan.participantCount, 3)
        XCTAssertEqual(plan.userSelectedVCF, file)
        XCTAssertEqual(plan.preview.sources, [record(a), record(b)])
        XCTAssertEqual(ContactMergePlan.notesWarning, "备注无法读取或备份，来源联系人已保留，需要你自己核对后再手动删除。")
        XCTAssertTrue(ContactMergePlan.backupWarning.contains("只能恢复已导出的字段"))
        let session = ContactMergeSession()
        XCTAssertEqual(try session.beginExport(plan, reloaded: read(2, records)), [c, a, b])
        try session.verifyBackup(savedTo: file, readFrom: file, cards: [a, b, c])
        let write = try submit(session, plan, read(3, records.reversed()))
        XCTAssertEqual(write.originalVersion, "1")
        XCTAssertEqual(write.target.id, "c")
        XCTAssertEqual(write.target.fields, [.name: "甲", .organization: "乙", .nickname: "丙"])
        XCTAssertEqual(write.target.values, [phone, email, address])
        let after = read(4, [record(a), record(write.target, version: "2"), record(b)])
        XCTAssertEqual(try session.finish(write, result: .saved, readBack: after), .verified)
    }

    func test_P0_CT_03_rejectsUnifiedTargetsAndSourcesIncludingLastRead() throws {
        let plan = try plan()
        for records in [[record(a, unified: true), record(b)], [record(a), record(b, unified: true)]] {
            XCTAssertThrowsError(try preview(read(1, records))) {
                XCTAssertEqual($0 as? ContactMergeError, .notOriginal)
            }
            XCTAssertThrowsError(try submit(backedUp(plan), plan, read(3, records)))
        }
    }

    func test_P0_CT_04_requiresSameKnownWritableContainerAtEveryStep() throws {
        let plan = try plan()
        let invalid = [
            [record(a), record(card("b", container: "cloud"))],
            [record(card("a", container: " ")), record(card("b", container: " "))],
            [record(a, access: .readOnly), record(b)], [record(a), record(b, access: .managed)],
            [record(a, access: .unknown), record(b)], [record(a), record(b, access: .readOnly)]
        ]
        for records in invalid {
            XCTAssertThrowsError(try preview(read(1, records)))
            XCTAssertThrowsError(try ContactMergeSession().beginExport(plan, reloaded: read(2, records)))
            XCTAssertThrowsError(try submit(backedUp(plan), plan, read(3, records)))
        }
    }

    func test_P0_CT_05_limitedScopeMustCoverExactReadAndRemainUnchanged() throws {
        let plan = try plan(limited)
        XCTAssertEqual(plan.preview.scopeNotice, "仅统计已授权的联系人")
        XCTAssertNil(try preview(read(1)).scopeNotice)
        let invalid: [ContactRead.Authorization] = [
            .denied, .limited(revision: "scope-1", visibleIDs: ["a"]),
            .limited(revision: "scope-1", visibleIDs: ["a", "c"]),
            .full(revision: ""), .limited(revision: " ", visibleIDs: ["a", "b"])
        ]
        for scope in invalid {
            XCTAssertThrowsError(try preview(read(1, scope: scope)))
        }
        for scope in invalid + [full, .limited(revision: "scope-2", visibleIDs: ["a", "b"])] {
            XCTAssertThrowsError(try ContactMergeSession().beginExport(plan, reloaded: read(2, scope: scope)))
            XCTAssertThrowsError(try submit(backedUp(plan), plan, read(3, scope: scope)))
        }
        let session = try backedUp(plan)
        let write = try submit(session, plan, read(3, scope: limited))
        let after = read(4, [record(b), record(merged, version: "2")], scope: limited)
        XCTAssertEqual(try session.finish(write, result: .saved, readBack: after), .verified)
    }

    func test_P0_CT_06_requiresEveryConflictToChooseAnExactOfferedValue() throws {
        let left = card("a", [.name: "甲", .organization: "一", .birthday: "01-01", .image: "AQ=="])
        let right = card("b", [.name: " 甲 ", .organization: "二", .birthday: "02-02", .jobTitle: "经理"])
        let review = try preview(read(1, [record(left), record(right)]))
        XCTAssertEqual(review.conflicts, [.name: ["甲", " 甲 "], .organization: ["一", "二"],
                                         .birthday: ["01-01", "02-02"]])
        let choices: [ContactCard.Field: String] = [.name: " 甲 ", .organization: "一", .birthday: "02-02"]
        for key in choices.keys {
            var missing = choices
            missing[key] = nil
            XCTAssertThrowsError(try review.plan(choices: missing, userSelectedVCF: file))
            missing[key] = "其他"
            XCTAssertThrowsError(try review.plan(choices: missing, userSelectedVCF: file))
        }
        var extra = choices
        extra[.image] = "AQ=="
        XCTAssertThrowsError(try review.plan(choices: extra, userSelectedVCF: file))
        let resolved = try review.plan(choices: choices, userSelectedVCF: file)
        XCTAssertEqual(resolved.mergedTarget.fields, [.name: " 甲 ", .organization: "一", .birthday: "02-02",
                                                      .image: "AQ==", .jobTitle: "经理"])
    }

    func test_P0_CT_06_incompleteFieldsAndNoChangeStayInPreview() throws {
        for records in [[record(a, complete: false), record(b)], [record(a), record(b, complete: false)]] {
            let review = try preview(read(1, records))
            XCTAssertThrowsError(try review.plan(choices: [:], userSelectedVCF: file)) {
                XCTAssertEqual($0 as? ContactMergeError, .incompleteFields)
            }
        }
        let unchanged = try preview(read(2, [record(merged), record(b)]))
        XCTAssertThrowsError(try unchanged.plan(choices: [:], userSelectedVCF: file)) {
            XCTAssertEqual($0 as? ContactMergeError, .unchangedTarget)
        }
    }

    func test_P0_CT_07_overlappingCandidatesRequireNewPreviewAndNewReadAfterPreviousWrite() throws {
        let line = ContactCard.Value(.phone, label: "家", value: "7654321")
        let shared = card("b", b.fields, [work, line])
        let c = card("c", [.nickname: "丙"], [line])
        let before = [record(a), record(shared), record(c)]
        let first = try preview(read(1, before), target: "b").plan(choices: [:], userSelectedVCF: file)
        let second = try preview(read(1, before), ids: ["b", "c"], target: "c")
            .plan(choices: [:], userSelectedVCF: "second.vcf")
        let after = [record(c), record(first.mergedTarget, version: "2"), record(a)]
        XCTAssertThrowsError(try preview(read(1, before), ids: ["a", "b", "c"]))
        XCTAssertTrue(ContactMergePlan.syncWarning.contains("iCloud"))
        XCTAssertTrue(ContactMergePlan.syncWarning.contains("延迟"))
        XCTAssertTrue(ContactMergePlan.syncWarning.contains("再合并一次"))

        func mergedFirst() throws -> ContactMergeSession {
            let session = ContactMergeSession()
            _ = try session.beginExport(first, reloaded: read(2, before))
            try session.verifyBackup(savedTo: file, readFrom: file, cards: [a, shared])
            let write = try submit(session, first, read(3, before))
            XCTAssertEqual(try session.finish(write, result: .saved, readBack: read(4, after)), .verified)
            return session
        }

        XCTAssertThrowsError(try mergedFirst().beginExport(second, reloaded: read(3, before)))
        XCTAssertThrowsError(try ContactMergeSession().beginExport(second, reloaded: read(5, after)))
        let refreshed = try preview(read(4, after), ids: ["c", "b"], target: "c")
            .plan(choices: [:], userSelectedVCF: "second.vcf")
        let session = try mergedFirst()
        XCTAssertEqual(try session.beginExport(refreshed, reloaded: read(5, after)), [c, first.mergedTarget])
        XCTAssertEqual(refreshed.mergedTarget.fields[.name], "甲")
        XCTAssertEqual(refreshed.preview.sources.first?.version, "2")
    }

    func test_P0_CT_07_failedWriteVerificationNeverClaimsSuccessOrAllowsContinuation() throws {
        let plan = try plan()
        let saved = record(merged, version: "2")
        let source = record(b)
        let invalid: [ContactRead?] = [
            nil, read(3, [saved, source]), read(4), read(4, [saved]), read(4, [source]),
            read(4, [saved, saved]), read(4, [saved, record(card("c", b.fields, b.values))]),
            read(4, [saved, source], scope: .denied), read(4, [saved, source], scope: limited),
            read(4, [saved, record(b, access: .readOnly)]), read(4, [saved, record(b, unified: true)]),
            read(4, [saved, record(b, version: "2")]), read(4, [saved, record(card("b", [:], b.values))]),
            read(4, [record(merged), source]), read(4, [record(merged, version: "2", complete: false), source]),
            read(4, [record(card("a", merged.fields, [phone, address, work, email]), version: "2"), source]),
            read(4, [record(card("a", a.fields, merged.values), version: "2"), source]),
            read(4, [record(card("a", merged.fields, merged.values, container: "other"), version: "2"), source])
        ]
        for after in invalid {
            let session = try backedUp(plan)
            let write = try submit(session, plan, read(3))
            XCTAssertEqual(try session.finish(write, result: .saved, readBack: after), .savedUnverified)
            XCTAssertThrowsError(try session.finish(write, result: .saved, readBack: read(5, [saved, source])))
            XCTAssertThrowsError(try session.beginExport(plan, reloaded: read(6)))
        }
    }

    func test_P0_GEN_01_contactConfirmationInvalidatedByScopeVersionGroupOrSelectionChanges() throws {
        let plan = try plan()
        let changed: [ContactRead?] = [
            nil, read(1), read(2), read(3, scope: .full(revision: "new")),
            read(3, [record(a, version: "2"), record(b)]), read(3, [record(a), record(b, version: "2")]),
            read(3, [record(a), record(card("b", b.fields, [phone, email, email]))]),
            read(3, [record(a), record(b, complete: false)]), read(3, [record(a)]),
            read(3, [record(a), record(b), record(card("c"))])
        ]
        for current in changed {
            let session = try backedUp(plan)
            XCTAssertThrowsError(try submit(session, plan, current))
            XCTAssertThrowsError(try submit(session, plan, read(4)))
        }
        let otherTarget = try preview(read(1), target: "b").plan(choices: [:], userSelectedVCF: file)
        let otherFile = try preview(read(1)).plan(choices: [:], userSelectedVCF: "other.vcf")
        for confirmation: ContactMergePlan? in [nil, otherTarget, otherFile] {
            XCTAssertThrowsError(try submit(backedUp(plan), confirmation, read(3))) {
                XCTAssertEqual($0 as? ContactMergeError, .notConfirmed)
            }
        }
    }

    func test_P0_GEN_02_contactSummaryBindsDestinationScopeAndResolvedFieldsToConfirmation() throws {
        let other = card("b", [.name: "乙"], [work, email])
        let records = [record(a), record(other)]
        let review = try preview(read(1, records, scope: limited))
        let displayed = try review.plan(choices: [.name: "甲"], userSelectedVCF: file)
        XCTAssertEqual(displayed.participantCount, 2)
        XCTAssertEqual(displayed.userSelectedVCF, file)
        XCTAssertEqual(displayed.preview.scopeNotice, "仅统计已授权的联系人")
        XCTAssertEqual(displayed.mergedTarget.fields[.name], "甲")
        XCTAssertEqual(displayed.preview.sources.map(\.card), [other])
        let session = ContactMergeSession()
        _ = try session.beginExport(displayed, reloaded: read(2, records, scope: limited))
        try session.verifyBackup(savedTo: file, readFrom: file, cards: [a, other])
        let changed = try review.plan(choices: [.name: "乙"], userSelectedVCF: file)
        XCTAssertThrowsError(try submit(session, changed, read(3, records, scope: limited))) {
            XCTAssertEqual($0 as? ContactMergeError, .notConfirmed)
        }
    }

    func test_P0_GEN_03_requiresExplicitTargetAndExactGroupWithoutDuplicatesOrUnknownIDs() throws {
        for ids in [[], ["a"], ["a", "a"], ["a", "b", "missing"], ["", "b"]] {
            XCTAssertThrowsError(try preview(read(1), ids: ids))
        }
        XCTAssertThrowsError(try preview(read(1), target: nil))
        XCTAssertThrowsError(try preview(read(1), target: "missing"))
        XCTAssertThrowsError(try preview(read(1, [record(a), record(b), record(card("c"))])))
        XCTAssertThrowsError(try preview(read(1, [record(a), record(b), record(a)])))
        XCTAssertThrowsError(try preview(read(1, [record(a), record(b, version: " ")])))
        XCTAssertThrowsError(try preview(read(1, [record(a), record(card("b", [:], []))])))
    }

    func test_P0_GEN_05_cancelOrMissingJournalBlocksSubmissionAndNoReplayIsAllowed() throws {
        let plan = try plan()
        for (foreground, logged) in [(false, true), (true, false)] {
            let session = try backedUp(plan)
            XCTAssertThrowsError(try session.submit(confirmed: plan, reloaded: read(3),
                                                    inForeground: foreground, journaled: logged))
            XCTAssertThrowsError(try submit(session, plan, read(4)))
        }
        let early = ContactMergeSession()
        XCTAssertThrowsError(try submit(early, plan, read(2)))
        let interrupted = ContactMergeSession()
        _ = try interrupted.beginExport(plan, reloaded: read(2))
        XCTAssertThrowsError(try submit(interrupted, plan, read(3)))
        XCTAssertThrowsError(try interrupted.verifyBackup(savedTo: file, readFrom: file, cards: [a, b]))
        let exporting = ContactMergeSession()
        _ = try exporting.beginExport(plan, reloaded: read(2))
        for session in [ContactMergeSession(), exporting, try backedUp(plan)] {
            try session.cancel()
            XCTAssertThrowsError(try session.beginExport(plan, reloaded: read(3)))
            XCTAssertThrowsError(try submit(session, plan, read(3)))
        }
    }

    func test_P0_GEN_06_countsEveryParticipantAgainstBatchLimit() throws {
        let records = (0...DeletionReview.batchLimit).map { record(card(String($0))) }
        let ids = records.map(\.card.id)
        let allowed = try preview(read(1, Array(records.dropLast())), ids: Array(ids.dropLast()), target: "0")
        XCTAssertEqual(allowed.sources.count, DeletionReview.batchLimit - 1)
        XCTAssertThrowsError(try preview(read(1, records), ids: ids, target: "0")) {
            XCTAssertEqual($0 as? ContactMergeError, .batchTooLarge)
        }
    }

    func test_P0_GEN_07_requiresMatchingReceiptAndDoesNotInferSuccessFromReadBackAlone() throws {
        let plan = try plan()
        let results: [(ContactMergeSession.WriteResult, ContactMergeSession.Outcome)] = [
            (.cancelled, .cancelled), (.failed, .failed), (.unknown, .unknown)
        ]
        let otherWrite = try submit(backedUp(plan), plan, read(3))
        for (result, expected) in results {
            let session = try backedUp(plan)
            let write = try submit(session, plan, read(3))
            XCTAssertThrowsError(try session.cancel())
            XCTAssertThrowsError(try submit(session, plan, read(4)))
            XCTAssertThrowsError(try session.finish(otherWrite, result: .saved, readBack: nil))
            let after = read(4, [record(merged, version: "2"), record(b)])
            XCTAssertEqual(try session.finish(write, result: result, readBack: after), expected)
            XCTAssertThrowsError(try session.finish(write, result: .saved, readBack: after))
        }
    }
}
