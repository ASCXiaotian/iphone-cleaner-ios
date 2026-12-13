import CleanerCore
import XCTest

final class ContactMatchingTests: XCTestCase {
    func test_P0_CT_06_SameNameEmptyShortOrMalformedNumbersAreInsufficient() throws {
        for number in ["", "   ", "( ) -", "123", "1234567x8", "++1234567", "1234567890123456", "１２３４５６７"] {
            let a = ContactRecord(id: "a", containerID: "local", isReadOnly: false, name: "林", phones: [number])
            let b = ContactRecord(id: "b", containerID: "local", isReadOnly: false, name: "林", phones: [number])
            XCTAssertTrue(try ContactMatching.candidates(for: [a, b]).isEmpty)
        }
    }

    func test_P0_CT_06_NeverGuessesCountryCodeOrMatchesSuffixes() throws {
        let contacts = ["+86 13800000000", "8613800000000", "13800000000"].map {
            ContactRecord(id: $0, containerID: "local", isReadOnly: false, name: "林", phones: [$0])
        }
        XCTAssertTrue(try ContactMatching.candidates(for: contacts).isEmpty)
    }

    func test_P0_CT_06_FormattingMatchesWithoutDiscardingConflictingValues() throws {
        let a = ContactRecord(id: "a", containerID: "local", isReadOnly: false, name: "林", phones: ["(010) 1234-5678"],
                              emails: ["one@example.org"], organization: "甲")
        let b = ContactRecord(id: "b", containerID: "local", isReadOnly: false, name: "陈", phones: ["01012345678", "1234567"],
                              emails: ["two@example.org"], organization: "乙")
        let results = try ContactMatching.candidates(for: [b, a])
        XCTAssertEqual(results, try ContactMatching.candidates(for: [a, b]))
        let match = try XCTUnwrap(results.first)
        XCTAssertEqual(match.records, [a, b])
        XCTAssertTrue(match.hasConflicts)
        XCTAssertEqual(Set(match.names), ["林", "陈"])
        XCTAssertEqual(Set(match.organizations), ["甲", "乙"])
        XCTAssertEqual(Set(match.phones), ["(010) 1234-5678", "01012345678", "1234567"])
        XCTAssertEqual(match.emails, ["one@example.org", "two@example.org"])
    }

    func test_P0_CT_06_RepeatedNumbersAndMultipleSharedNumbersProduceOneCandidate() throws {
        let a = ContactRecord(id: "a", containerID: "local", isReadOnly: false, name: "林", phones: ["1234567", "1234567", "7654321"])
        let b = ContactRecord(id: "b", containerID: "local", isReadOnly: false, name: "", phones: ["1234567", "7654321"])
        XCTAssertTrue(try ContactMatching.candidates(for: [a]).isEmpty)
        let results = try ContactMatching.candidates(for: [a, b])
        XCTAssertEqual(results.count, 1)
        XCTAssertFalse(try XCTUnwrap(results.first).hasConflicts)
    }

    func test_P0_CT_07_SharedLinesDoNotCreateTransitiveMerges() throws {
        let a = ContactRecord(id: "a", containerID: "local", isReadOnly: false, name: "", phones: ["1234567"])
        let b = ContactRecord(id: "b", containerID: "local", isReadOnly: false, name: "", phones: ["1234567", "7654321"])
        let c = ContactRecord(id: "c", containerID: "local", isReadOnly: false, name: "", phones: ["7654321"])
        let results = try ContactMatching.candidates(for: [c, a, b])
        XCTAssertEqual(results.map(\.records), [[a, b], [b, c]])
    }

    func test_P0_CT_06_DuplicateIDRejected() {
        let record = ContactRecord(id: "a", containerID: "local", isReadOnly: false, name: "甲", phones: ["1234567"])
        XCTAssertThrowsError(try ContactMatching.candidates(for: [record, record])) {
            XCTAssertEqual($0 as? CandidateInputError, .duplicateID)
        }
    }

    func test_P0_CT_04_refusesMixedReadOnlyOrUnknownContainers() throws {
        func person(_ id: String, _ container: String, readOnly: Bool = false) -> ContactRecord {
            ContactRecord(id: id, containerID: container, isReadOnly: readOnly, name: "", phones: ["1234567"])
        }
        let local = person("a", "local")
        for records in [
            [local, person("b", "cloud")],
            [local, person("b", "local", readOnly: true)],
            [person("a", ""), person("b", "")],
            [person("a", " "), person("b", " ")]
        ] {
            XCTAssertTrue(try ContactMatching.candidates(for: records).isEmpty)
        }
    }

    func test_P0_CT_02_trimmedNamesStillRetainOriginalRecordsAndOrganizationConflicts() throws {
        let a = ContactRecord(id: "a", containerID: "local", isReadOnly: false, name: "张三",
                              phones: ["1234567"], organization: "甲")
        let b = ContactRecord(id: "b", containerID: "local", isReadOnly: false, name: " 张三 \n",
                              phones: ["1234567"], organization: "甲 ")
        let c = ContactRecord(id: "c", containerID: "local", isReadOnly: false, name: "",
                              phones: ["1234567"], organization: "乙")
        let same = try XCTUnwrap(ContactMatching.candidates(for: [a, b]).first)
        XCTAssertFalse(same.hasConflicts)
        XCTAssertEqual(same.names, ["张三"])
        XCTAssertEqual(same.records, [a, b])
        let conflict = try XCTUnwrap(ContactMatching.candidates(for: [a, b, c]).first)
        XCTAssertTrue(conflict.hasConflicts)
        XCTAssertEqual(conflict.records, [a, b, c])
    }
}
