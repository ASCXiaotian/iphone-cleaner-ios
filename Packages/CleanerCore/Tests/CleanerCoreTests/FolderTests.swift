import XCTest
@testable import CleanerCore

final class FolderTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let scope = try! FolderScope(path: "/A/foo/", resolved: "/A/foo", identity: "base",
                                         noLinks: true, revision: UUID())

    private func file(_ id: String, _ bytes: UInt64? = 1, _ location: FolderFile.Location = .local,
                      path: String? = nil, resolved: String? = nil, parents: [String?] = ["base"],
                      regular: Bool? = true, version: String? = "v", age: Double? = 0,
                      root: FolderScope? = nil) throws -> FolderFile {
        let name = path ?? "/A/foo/\(id)"
        return try FolderFile(scope: root ?? scope, path: name, resolved: resolved ?? name,
                              parents: parents, regularNonLink: regular, identity: id, version: version,
                              bytes: bytes, modified: age.map { now.addingTimeInterval(-$0) }, location: location)
    }

    private func hash(_ file: FolderFile, _ key: UInt8 = 0) throws -> FolderDigest {
        try FolderDigest(before: file, after: file, bytesRead: file.bytes ?? 0,
                         sha256: Data(repeating: key, count: 32))
    }

    private func catalog(_ files: [FolderFile], _ digests: [FolderDigest] = []) throws -> FolderCatalog {
        try FolderCatalog(scope: scope, files: files, digests: digests)
    }

    private func plan(_ list: FolderCatalog, ids: [String]? = nil) throws -> FolderPlan {
        try FolderPlan(catalog: list, ids: ids ?? list.files.map(\.id), reference: now)
    }

    private func batch(_ count: Int = 4) throws -> FolderBatch {
        let list = try catalog((0..<count).map { try file("\($0)") })
        return try FolderBatch(plan: plan(list), fresh: list, ids: list.files.map(\.id),
                               approvedGroups: [], batchConfirmed: true)
    }

    func test_P0_FS_01_P0_FS_06_authorizationScopeMustBeProvenAndCurrent() throws {
        XCTAssertEqual(scope, try FolderScope(path: "/A/foo", resolved: "/A/foo/", identity: "base",
                                              noLinks: true, revision: scope.revision))
        for links: Bool? in [nil, false] {
            XCTAssertThrowsError(try FolderScope(path: "/A/foo", resolved: "/A/foo", identity: "base",
                                                 noLinks: links, revision: UUID()))
        }
        XCTAssertThrowsError(try FolderScope(path: "/A/foo", resolved: "/A/other", identity: "base",
                                             noLinks: true, revision: UUID()))
        let other = try FolderScope(path: scope.path, resolved: scope.path, identity: "base",
                                    noLinks: true, revision: UUID())
        let original = try file("a")
        let stale = try file("a", root: other)
        XCTAssertThrowsError(try catalog([stale]))
        XCTAssertThrowsError(try original.verify(stale))
        XCTAssertThrowsError(try catalog([original, original]))
        XCTAssertThrowsError(try catalog([original, file("b", path: original.path)]))
    }

    func test_P0_FS_02_P0_FS_07_strictRawDescendantsAtEveryLevel() throws {
        for path in ["/", "/A/foo", "/A/foo/", "/A/foobar/a", "/a/foo/a", "/A/foo/../foo/a",
                     "/A/foo/a/../../x", "/A/foo/./a", "/A/foo//a", "A/foo/a", "/A/foo/a\0b", "/A/foo/a/"] {
            XCTAssertThrowsError(try file("a", path: path))
        }
        XCTAssertThrowsError(try FolderPath.relative("/e\u{301}/a", to: "/é"))
        XCTAssertThrowsError(try file("a", resolved: "/A/foo/other"))
        XCTAssertThrowsError(try file("a", parents: []))
        for proof: Bool? in [nil, false] { XCTAssertThrowsError(try file("a", regular: proof)) }
        for parents: [String?] in [[nil, "b"], ["base", nil], ["base"], ["other", "b"]] {
            XCTAssertThrowsError(try file("a", path: "/A/foo/b/a", parents: parents))
        }
        let child = try file("a", path: "/A/foo/b/a", parents: ["base", "b"])
        XCTAssertEqual(child.relativePath, "b/a")
        XCTAssertThrowsError(try child.verify(file("a", path: child.path, parents: ["base", "new"])))
    }

    func test_P0_FS_03_rejectsRedirectReplacementOrVersionChange() throws {
        let a = try file("a")
        try a.verify(a)
        for changed in try [file("b", path: a.path), file("a", path: "/A/foo/b"), file("a", 2),
                            file("a", age: 1), file("a", version: "w"), file("a", 1, .iCloud)] {
            XCTAssertThrowsError(try a.verify(changed))
        }
        for unsafe in try [file("a", nil), file("a", age: nil), file("a", version: " "),
                           file("a", 1, .placeholder), file("a", 1, .uncertain)] {
            XCTAssertThrowsError(try unsafe.verify(unsafe))
            XCTAssertThrowsError(try plan(catalog([unsafe])))
        }
    }

    func test_P0_FS_05_onlyStableLocalPairsOfEqualLengthAndDigest() throws {
        let a = try file("a"), b = try file("b", 1, .iCloud), c = try file("c")
        let d = try file("d", 2), e = try file("e", 2), f = try file("f", 5, .placeholder)
        let g = try file("g", nil), h = try file("h", 0), missing = try file("missing")
        let files = [g, e, b, f, a, d, c, h, missing]
        XCTAssertEqual(Set(FolderCatalog.requiringHash(files).map(\.id)), ["a","b","c","d","e","missing"])
        let hashes = try [hash(a), hash(b), hash(c, 1), hash(d), hash(e)]
        let list = try catalog(files, hashes)
        XCTAssertEqual(list.files.map(\.id), ["f","d","e","a","b","c","missing","h","g"])
        XCTAssertEqual(list.duplicates, [[a,b],[d,e]])
        XCTAssertEqual(list, try catalog(files.reversed(), hashes.reversed()))
        XCTAssertEqual(try catalog([a,b], [hash(a), hash(file("b", age: 1))]).duplicates, [])
        XCTAssertThrowsError(try hash(f))
        XCTAssertThrowsError(try FolderDigest(before: a, after: file("a", version: "v2"), bytesRead: 1,
                                               sha256: Data(count: 32)))
        XCTAssertThrowsError(try FolderDigest(before: a, after: a, bytesRead: 0, sha256: Data(count: 32)))
        XCTAssertThrowsError(try FolderDigest(before: a, after: a, bytesRead: 1, sha256: Data()))
    }

    func test_P0_GEN_01_P0_GEN_03_confirmOnceAcrossBothListsAndInvalidateChanges() throws {
        let a = try file("a"), b = try file("b"), c = try file("c")
        let list = try catalog([a,b,c], [hash(a),hash(b)])
        var ids = FolderPlan.initialSelection
        XCTAssertTrue(ids.isEmpty)
        ids.insert(list.files[0].id)
        ids.insert(list.duplicates[0][0].id)
        XCTAssertEqual(try plan(list, ids: Array(ids)).bytes, 1)
        for invalid in [[], ["x"], ["a","a"]] { XCTAssertThrowsError(try plan(list, ids: invalid)) }
        let review = try plan(list, ids: ["a","b"])
        XCTAssertEqual(review.fullGroups, [[a,b]])
        XCTAssertThrowsError(try review.check(against: list, ids: ["a","b"], approvedGroups: [], batchConfirmed: true))
        try review.check(against: list, ids: ["b","a"], approvedGroups: ["a"], batchConfirmed: false)
        XCTAssertThrowsError(try review.check(against: list, ids: ["a"], approvedGroups: ["a"], batchConfirmed: true))
        for changed in try [catalog([a,b,c]), catalog([a,b,c], [hash(a),hash(b),hash(c)]),
                            catalog([a,b,file("c", 2)], [hash(a),hash(b)])] {
            XCTAssertThrowsError(try review.check(against: changed, ids: ["a","b"], approvedGroups: ["a"],
                                                  batchConfirmed: true))
        }
    }

    func test_P0_FS_04_P0_GEN_02_P0_GEN_06_secondaryConfirmationAndLimits() throws {
        let list = try catalog([file("a", 499_999_999, age: 604_800), file("b", age: 604_801)])
        XCTAssertFalse(try plan(list, ids: ["a"]).needsBatchConfirmation)
        let review = try plan(list)
        XCTAssertEqual(review.recent, 1)
        XCTAssertTrue(review.needsBatchConfirmation)
        XCTAssertThrowsError(try review.check(against: list, ids: ["a","b"], approvedGroups: [], batchConfirmed: false))
        XCTAssertThrowsError(try plan(catalog([file("a", UInt64.max),file("b")])))
        let many = try catalog((0...500).map { try file("\($0)") })
        XCTAssertFalse(try plan(many, ids: Array(many.files.prefix(19).map(\.id))).needsBatchConfirmation)
        XCTAssertTrue(try plan(many, ids: Array(many.files.prefix(20).map(\.id))).needsBatchConfirmation)
        XCTAssertEqual(try batch(500).run(id: UUID(), before: before, cancelled: { false },
                                          persist: { _ in }, remove: { _ in .deleted }).log.completed, 500)
        XCTAssertThrowsError(try batch(501))
    }

    private var before: SpaceSnapshot { SpaceSnapshot(totalBytes: 100, availableBytes: 10, capturedAt: now)! }
    private var after: SpaceSnapshot {
        SpaceSnapshot(totalBytes: 100, availableBytes: 9, capturedAt: now.addingTimeInterval(1))!
    }

    func test_P0_GEN_05_P0_GEN_07_interruptionAndThirdFailureRecordOnlyTwoActualDeletes() throws {
        var history = SpaceHistory()
        try history.begin(.overview, before: before)
        let pending = history.pending
        let id = UUID()
        var attempts = 0
        var interrupted: SpaceHistory?
        let result = try batch().run(id: id, before: before, cancelled: { false }) { log in
            try history.recordProgress(log)
            if log.completed == 2 && log.unknown == 1 { interrupted = history }
        } remove: { _ in
            attempts += 1
            if attempts == 3 { throw FolderFailure.permission }
            return .deleted
        }
        XCTAssertEqual(attempts, 3)
        XCTAssertEqual(result.failure, .permission)
        let log = result.log
        XCTAssertEqual(log.completed, 2)
        XCTAssertEqual(log.failed, 1)
        XCTAssertEqual(log.remaining, 1)
        XCTAssertEqual(MeasurementSource.authorizedFiles.title, "授权文件夹清理")
        XCTAssertEqual(try decoded(XCTUnwrap(interrupted)).folderLog?.states, [.deleted,.deleted,.unknown,.waiting])
        XCTAssertThrowsError(try history.closeFolderLog(XCTUnwrap(interrupted?.folderLog), after: nil))
        try history.closeFolderLog(log, after: after)
        XCTAssertEqual(history.records.first?.files?.completed, 2)
        XCTAssertEqual(history.records.first?.change, -1)
        XCTAssertEqual(history.pending, pending)
        XCTAssertEqual(try decoded(history), history)
        XCTAssertThrowsError(try history.recordProgress(log))
        XCTAssertThrowsError(try SpaceRecordDecoder.invalid(history))
    }

    private func decoded(_ history: SpaceHistory) throws -> SpaceHistory {
        try JSONDecoder().decode(SpaceHistory.self, from: JSONEncoder().encode(history))
    }

    func test_P0_FS_03_P0_FS_06_stopOnCoordinationOrAccessFailureAndCancellation() throws {
        let job = try batch()
        let stop = job.run(id: UUID(), before: before, cancelled: { true }, persist: { _ in },
                           remove: { _ in XCTFail(); return .deleted })
        XCTAssertEqual(stop.failure, .cancelled)
        let error = job.run(id: UUID(), before: before, cancelled: { false }, persist: { _ in },
                            remove: { _ in throw CocoaError(.fileWriteNoPermission) })
        XCTAssertEqual(error.failure, .deletion)
        XCTAssertEqual(error.log.failed, 1)
        XCTAssertEqual(stop.log.remaining, 4)
        let cancelled = job.run(id: UUID(), before: before, cancelled: { false }, persist: { _ in },
                                remove: { _ in throw FolderFailure.cancelled })
        XCTAssertEqual(cancelled.log.remaining, 4)
        let unknown = job.run(id: UUID(), before: before, cancelled: { false }, persist: { _ in },
                              remove: { _ in .unknown })
        XCTAssertEqual(unknown.log.unknown, 1)
        XCTAssertEqual(unknown.log.remaining, 3)
        let done = job.run(id: UUID(), before: before, cancelled: { false }, persist: { _ in },
                           remove: { _ in .deletedThenCoordinationFailed })
        XCTAssertEqual(done.failure, .coordination)
        XCTAssertEqual(done.log.completed, 1)
        XCTAssertEqual(done.log.remaining, 3)
        let stopped = job.run(id: UUID(), before: before, cancelled: { false },
                              persist: { _ in throw FolderFailure.journal }, remove: { _ in XCTFail(); return .deleted })
        XCTAssertEqual(stopped.failure, .journal)
        let unavailable = job.run(id: UUID(), before: before, cancelled: { false }, persist: { log in
            if log.unknown == 1 { throw FolderFailure.journal }
        }, remove: { _ in XCTFail(); return .deleted })
        XCTAssertEqual(unavailable.failure, .journal)
        XCTAssertEqual(unavailable.log.remaining, 4)
        var history = SpaceHistory()
        XCTAssertThrowsError(try history.begin(.authorizedFiles, before: before))
        XCTAssertThrowsError(try history.recordProgress(done.log))
        try history.recordProgress(stop.log)
        XCTAssertThrowsError(try history.recordProgress(cancelled.log))
        XCTAssertThrowsError(try history.closeFolderLog(stop.log, after: after))
        try history.closeFolderLog(stop.log, after: nil)
        XCTAssertTrue(history.records.isEmpty)
    }
}

private enum SpaceRecordDecoder {
    static func invalid(_ history: SpaceHistory) throws -> SpaceHistory {
        let data = try JSONEncoder().encode(history)
        let text = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\"waiting\"", with: "\"deleted\"")
        return try JSONDecoder().decode(SpaceHistory.self, from: Data(text.utf8))
    }
}
