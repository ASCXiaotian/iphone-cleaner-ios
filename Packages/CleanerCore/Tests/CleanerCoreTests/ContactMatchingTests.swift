import CleanerCore
import XCTest

final class ContactMatchingTests: XCTestCase {
    func testSameNameEmptyShortOrMalformedNumbersAreInsufficient() throws {
        for number in ["", "   ", "( ) -", "123", "1234567x8", "++1234567", "1234567890123456"] {
            let a = ContactRecord(id: "a", name: "林", phones: [number])
            let b = ContactRecord(id: "b", name: "林", phones: [number])
            XCTAssertTrue(try ContactMatching.candidates(for: [a, b]).isEmpty)
        }
    }

    func testNeverGuessesCountryCodeOrMatchesSuffixes() throws {
        let contacts = ["+86 13800000000", "8613800000000", "13800000000"].map {
            ContactRecord(id: $0, name: "林", phones: [$0])
        }
        XCTAssertTrue(try ContactMatching.candidates(for: contacts).isEmpty)
    }

    func testFormattingMatchesWithoutDiscardingConflictingValues() throws {
        let a = ContactRecord(id: "a", name: "林", phones: ["(010) 1234-5678"],
                              emails: ["one@example.org"], organization: "甲")
        let b = ContactRecord(id: "b", name: "陈", phones: ["01012345678", "1234567"],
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

    func testRepeatedNumbersAndMultipleSharedNumbersProduceOneCandidate() throws {
        let a = ContactRecord(id: "a", name: "林", phones: ["1234567", "1234567", "7654321"])
        let b = ContactRecord(id: "b", name: "", phones: ["1234567", "7654321"])
        XCTAssertTrue(try ContactMatching.candidates(for: [a]).isEmpty)
        let results = try ContactMatching.candidates(for: [a, b])
        XCTAssertEqual(results.count, 1)
        XCTAssertFalse(try XCTUnwrap(results.first).hasConflicts)
    }

    func testSharedLinesDoNotCreateTransitiveMerges() throws {
        let a = ContactRecord(id: "a", name: "", phones: ["1234567"])
        let b = ContactRecord(id: "b", name: "", phones: ["1234567", "7654321"])
        let c = ContactRecord(id: "c", name: "", phones: ["7654321"])
        let results = try ContactMatching.candidates(for: [c, a, b])
        XCTAssertEqual(results.map(\.records), [[a, b], [b, c]])
    }

    func testDuplicateIDRejected() {
        let record = ContactRecord(id: "a", name: "甲", phones: ["1234567"])
        XCTAssertThrowsError(try ContactMatching.candidates(for: [record, record])) {
            XCTAssertEqual($0 as? CandidateInputError, .duplicateID)
        }
    }
}
