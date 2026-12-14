import CleanerCore
import Foundation
import XCTest

final class ConversionReviewTests: XCTestCase {
    typealias Review = ConversionReview
    private let original = Review.Identity(id: "o", version: "v1")
    private let copy = Review.Identity(id: "c", version: "v2")
    private let video = Review.Media.video(duration: 10, hasAudio: true)
    private let size = Review.Geometry(width: 640, height: 480, orientation: .up)
    private let smaller = Review.Geometry(width: 320, height: 240, orientation: .up)
    private let rotated = Review.Geometry(width: 640, height: 480, orientation: .down)

    private func start(_ media: Review.Media? = nil, bytes: Int64? = 100, location: MediaItem.Location = .local,
                       move: Bool = true, free: Int64 = .max, features: Set<Review.Feature>? = [],
                       shape: Review.Geometry? = nil, identity: Review.Identity? = nil,
                       scope: String = "scope") throws -> Review {
        try Review(original: identity ?? original, media: media ?? video, features: features,
                   originalBytes: bytes, location: location, shouldMoveFile: move, availableBytes: free,
                   expected: shape ?? size, authorizationRevision: scope)
    }

    private func file(_ bytes: Int64? = 90, playable: Bool = true,
                      frames: Set<Review.Frame> = Set(Review.Frame.allCases),
                      track: Review.Media? = .video(duration: 10, hasAudio: true)) -> Review.Export {
        .video(playable: playable, track: track, bytes: bytes, decoded: frames)
    }

    private func exported(live: Bool = false) throws -> Review {
        var review = try start(live ? .livePhoto : video)
        try review.checkExport(live ? .still(decodable: true, geometry: size) : file())
        return review
    }

    private func verify(_ review: inout Review, metadata: Bool = true, id: String? = "c",
                        type: Review.Media? = .video(duration: 10, hasAudio: true),
                        decodable: Bool = true, shape: Review.Geometry? = nil) throws {
        try review.submitWrite()
        try review.recordWrite(.saved(placeholderID: id))
        try review.verifySaved(metadataPreserved: metadata, reloaded: copy,
                               type: type, decodable: decodable, geometry: shape ?? size)
    }

    private func submit(_ review: inout Review) throws {
        try review.submitRemoval(confirmed: true, currentOriginal: original, currentCopy: copy,
                                 authorizationRevision: "scope")
    }

    func test_P0_VC_01_originalSpaceCeilingExactAndOneByteShort() throws {
        // 包含超过 Double 连续整数范围的奇数，以及两种策略可表示的最大原件。
        let cases: [(Int64, Bool, Int64)] = [
            (1, true, 200_000_002), (50, true, 200_000_075), (51, true, 200_000_077),
            (1, false, 200_000_002), (50, false, 200_000_100), (51, false, 200_000_102),
            (9_007_199_254_740_993, true, 13_510_799_082_111_490),
            (9_007_199_254_740_993, false, 18_014_398_709_481_986),
            (6_148_914_691_103_183_871, true, .max),
            (4_611_686_018_327_387_903, false, .max - 1)
        ]
        for media in [video, .livePhoto] {
            for (bytes, move, required) in cases {
                let review = try start(media, bytes: bytes, move: move, free: required)
                XCTAssertEqual(review.shouldMoveFile, move)
                XCTAssertThrowsError(try start(media, bytes: bytes, move: move, free: required - 1)) {
                    XCTAssertEqual($0 as? Review.Failure, .insufficientSpace)
                }
            }
        }
    }

    func test_P0_VC_01_unrepresentableThresholdAlwaysRefuses() {
        for (move, firstOverflow): (Bool, Int64) in [(true, 6_148_914_691_103_183_872),
                                                    (false, 4_611_686_018_327_387_904)] {
            for bytes in [firstOverflow, .max - 7, .max] {
                XCTAssertThrowsError(try start(bytes: bytes, move: move, free: .max)) {
                    XCTAssertEqual($0 as? Review.Failure, .insufficientSpace)
                }
            }
        }
    }

    func test_P0_VC_03_liveAndVideoRequireKnownLocalOriginal() {
        for media in [video, .livePhoto] {
            for move in [true, false] {
                for location: MediaItem.Location in [.cloud, .unknown] {
                    XCTAssertThrowsError(try start(media, location: location, move: move)) {
                        XCTAssertEqual($0 as? Review.Failure, .originalNotLocal)
                    }
                }
                XCTAssertThrowsError(try start(media, bytes: nil, move: move)) {
                    XCTAssertEqual($0 as? Review.Failure, .invalidInput)
                }
            }
        }
    }

    func test_P0_VC_01_invalidPreflightAndUnsupportedFeatures() {
        for bad: Int64 in [.min, -1, 0] {
            XCTAssertThrowsError(try start(bytes: bad))
            XCTAssertThrowsError(try start(free: bad))
        }
        XCTAssertThrowsError(try start(.still))
        for feature: Review.Feature in [.hdr, .dolbyVision, .slowMotion, .cinematic] {
            XCTAssertThrowsError(try start(features: [feature])) {
                XCTAssertEqual($0 as? Review.Failure, .unsupportedFeatures)
            }
        }
        XCTAssertThrowsError(try start(features: nil))
        XCTAssertThrowsError(try start(scope: ""))
        XCTAssertThrowsError(try start(identity: .init(id: "", version: "1")))
        XCTAssertThrowsError(try start(identity: .init(id: "o", version: " ")))
    }

    func test_P0_VC_02_exactSavingsNoRoundingOrOverflow() throws {
        for size: Int64? in [nil, -1, 0, 91, 99, 100, 101, .max] {
            var review = try start()
            XCTAssertThrowsError(try review.checkExport(file(size)))
            XCTAssertThrowsError(try verify(&review))
        }
        for bytes: Int64 in [10, 100, 101, 6_148_914_691_103_183_870, 6_148_914_691_103_183_871] {
            let limit = bytes - 1 - (bytes - 1) / 10
            var pass = try start(bytes: bytes)
            XCTAssertNoThrow(try pass.checkExport(file(limit)))
            var fail = try start(bytes: bytes)
            XCTAssertThrowsError(try fail.checkExport(file(limit + 1))) {
                XCTAssertEqual($0 as? Review.Failure, .insufficientSavings)
            }
        }
    }

    func test_P0_VC_02_durationBothEdgesBothChecksAndInvalidValues() throws {
        for (seconds, low, high) in [(1.0, 0.9, 1.1), (10, 9.9, 10.1), (100, 99, 101)] {
            let source = Review.Media.video(duration: seconds, hasAudio: false)
            for actual in [low, high, low.nextDown, high.nextUp, 0, -1, .infinity, .nan] {
                let track = Review.Media.video(duration: actual, hasAudio: false)
                var tmp = try start(source)
                var saved = try start(source)
                try saved.checkExport(file(track: source))
                if actual == low || actual == high {
                    XCTAssertNoThrow(try tmp.checkExport(file(track: track)))
                    XCTAssertNoThrow(try verify(&saved, type: track))
                } else {
                    XCTAssertThrowsError(try tmp.checkExport(file(track: track)))
                    XCTAssertThrowsError(try verify(&saved, type: track))
                }
            }
        }
        for invalid: Double in [0, -1, .nan, .infinity, -.infinity] {
            XCTAssertThrowsError(try start(.video(duration: invalid, hasAudio: false)))
        }
    }

    func test_P0_VC_02_interruptedUnplayableMissingTrackAudioOrAnyFrame() throws {
        let silent = Review.Media.video(duration: 10, hasAudio: false)
        var invalid: [Review.Export?] = [nil, file(playable: false), file(track: nil),
                                         file(track: .still), file(track: silent)]
        for missing in Review.Frame.allCases {
            invalid.append(file(frames: Set(Review.Frame.allCases).subtracting([missing])))
        }
        for temp in invalid {
            var review = try start()
            XCTAssertThrowsError(try review.checkExport(temp))
            XCTAssertThrowsError(try review.checkExport(file()))
            XCTAssertEqual(try review.finish(systemMoved: nil, cleanup: .complete).original, .retained)
        }
    }

    func test_P0_VC_01_cancelBeforeWriteStopsExportAndSubmission() throws {
        for live in [false, true] {
            for var review in [try start(live ? .livePhoto : video), try exported(live: live)] {
                XCTAssertTrue(review.canCancel)
                try review.cancel()
                XCTAssertFalse(review.canCancel)
                XCTAssertThrowsError(try review.checkExport(file()))
                XCTAssertThrowsError(try review.submitWrite())
                XCTAssertThrowsError(try review.recordWrite(.saved(placeholderID: "c")))
                let result = try review.finish(systemMoved: nil, cleanup: .complete)
                XCTAssertEqual(result.original, .retained)
                XCTAssertEqual(result.copy, .notWritten)
            }
        }
    }

    func test_P0_VC_03_writeSubmissionDisablesCancellationThroughRemoval() throws {
        for live in [false, true] {
            var review = try exported(live: live)
            let type: Review.Media = live ? .still : video
            try review.submitWrite()
            XCTAssertFalse(review.canCancel)
            XCTAssertThrowsError(try review.cancel())
            XCTAssertThrowsError(try review.submitWrite())
            XCTAssertThrowsError(try review.finish(systemMoved: nil, cleanup: .complete))
            XCTAssertThrowsError(try review.verifySaved(metadataPreserved: true, reloaded: copy,
                                                       type: type, decodable: true, geometry: size))
            try review.recordWrite(.saved(placeholderID: "c"))
            XCTAssertThrowsError(try review.recordWrite(.failed))
            XCTAssertFalse(review.canCancel)
            XCTAssertThrowsError(try review.cancel())
            try review.verifySaved(metadataPreserved: true, reloaded: copy,
                                   type: type, decodable: true, geometry: size)
            XCTAssertFalse(review.canCancel)
            XCTAssertThrowsError(try review.cancel())
            var keep = review
            let kept = try keep.finish(systemMoved: nil, cleanup: .complete)
            XCTAssertEqual(kept.original, .retained)
            XCTAssertEqual(kept.copy, .verified)
            try submit(&review)
            XCTAssertFalse(review.canCancel)
            XCTAssertThrowsError(try review.cancel())
            let moved = try review.finish(systemMoved: true, cleanup: .complete)
            XCTAssertEqual(moved.original, .movedToRecentlyDeleted)
            XCTAssertEqual(moved.copy, .verified)
            XCTAssertFalse(review.canCancel)
        }
    }

    func test_P0_VC_01_failedOrInterruptedWriteNeverAuthorizesRemoval() throws {
        for (receipt, state): (Review.WriteResult, Review.CopyState) in [(.failed, .notWritten), (.unknown, .unknown)] {
            var review = try exported()
            try review.submitWrite()
            try review.recordWrite(receipt)
            XCTAssertFalse(review.canCancel)
            XCTAssertThrowsError(try review.recordWrite(.saved(placeholderID: "c")))
            XCTAssertThrowsError(try submit(&review))
            let result = try review.finish(systemMoved: true, cleanup: .failed(reason: "只读"))
            XCTAssertEqual(result.original, .retained)
            XCTAssertEqual(result.copy, state)
            XCTAssertEqual(result.cleanup, .failed(reason: "只读"))
        }
    }

    func test_P0_VC_01_verifyMetadataPlaceholderAndRereadIdentity() throws {
        for live in [false, true] {
            let type: Review.Media = live ? .still : video
            for identity: Review.Identity? in [nil, original, .init(id: "", version: "x"),
                                               .init(id: " c", version: "x"), .init(id: "c", version: "")] {
                var review = try exported(live: live)
                try review.submitWrite()
                try review.recordWrite(.saved(placeholderID: identity?.id))
                XCTAssertThrowsError(try review.verifySaved(metadataPreserved: true,
                                                            reloaded: identity, type: type, decodable: true,
                                                            geometry: size))
                XCTAssertThrowsError(try submit(&review))
                let result = try review.finish(systemMoved: nil, cleanup: .complete)
                XCTAssertEqual(result.original, .retained)
                XCTAssertEqual(result.copy, .retainedUnverified)
            }
            for id: String? in [nil, "", "other"] {
                var review = try exported(live: live)
                XCTAssertThrowsError(try verify(&review, id: id, type: type))
            }
            var metadata = try exported(live: live)
            XCTAssertThrowsError(try verify(&metadata, metadata: false, type: type))
        }
    }

    func test_P0_VC_02_reloadedMediaAudioDecodeDimensionsAndOrientation() throws {
        for type: Review.Media? in [nil, .still, .livePhoto, .video(duration: 10, hasAudio: false)] {
            var review = try exported()
            XCTAssertThrowsError(try verify(&review, type: type))
        }
        for live in [false, true] {
            let type: Review.Media = live ? .still : video
            var unreadable = try exported(live: live)
            XCTAssertThrowsError(try verify(&unreadable, type: type, decodable: false))
            for shape in [nil, smaller, rotated] {
                var review = try exported(live: live)
                try review.submitWrite()
                try review.recordWrite(.saved(placeholderID: "c"))
                XCTAssertThrowsError(try review.verifySaved(metadataPreserved: true,
                                                            reloaded: copy, type: type, decodable: true,
                                                            geometry: shape))
                XCTAssertEqual(try review.finish(systemMoved: true, cleanup: .complete).original, .retained)
            }
        }
    }

    func test_P0_VC_03_liveRequiresStaticDecodedImageMatchingValidDimensions() throws {
        for (w, h) in [(0, 1), (1, -1), (Int.max, 2)] {
            XCTAssertThrowsError(try start(.livePhoto, shape: .init(width: w, height: h, orientation: .up)))
        }
        for output: Review.Export in [file(), .still(decodable: false, geometry: size),
                                      .still(decodable: true, geometry: smaller)] {
            var review = try start(.livePhoto)
            XCTAssertThrowsError(try review.checkExport(output))
        }
        var review = try exported(live: true)
        XCTAssertEqual(review.warning, "动态效果和声音将无法恢复")
        XCTAssertThrowsError(try verify(&review, type: .livePhoto))
        XCTAssertThrowsError(try submit(&review))
    }

    func test_P0_VC_01_refuseSkippedReorderedOrCancelledSteps() throws {
        var early = try start()
        XCTAssertNil(early.warning)
        XCTAssertThrowsError(try verify(&early))
        XCTAssertThrowsError(try early.checkExport(file()))
        var unsaved = try exported()
        XCTAssertThrowsError(try submit(&unsaved))
        var cancelled = try exported()
        XCTAssertEqual(try cancelled.finish(systemMoved: nil, cleanup: .complete).original, .retained)
        XCTAssertThrowsError(try verify(&cancelled))
    }

    func test_P0_VC_03_bothConversionsRequireSeparateConsentAndFreshPair() throws {
        for live in [false, true] {
            var verified = try exported(live: live)
            try verify(&verified, type: live ? .still : video)
            let changes: [(Bool, Review.Identity?, Review.Identity?, String)] = [
                (false, original, copy, "scope"), (true, original, copy, "new"),
                (true, nil, copy, "scope"), (true, original, nil, "scope"),
                (true, copy, original, "scope"), (true, original, original, "scope"),
                (true, .init(id: "o", version: "v3"), copy, "scope"),
                (true, original, .init(id: "c", version: "v3"), "scope")
            ]
            for (consent, source, saved, scope) in changes {
                var review = verified
                XCTAssertThrowsError(try review.submitRemoval(confirmed: consent, currentOriginal: source,
                                                               currentCopy: saved, authorizationRevision: scope))
                XCTAssertThrowsError(try submit(&review))
                XCTAssertEqual(try review.finish(systemMoved: nil, cleanup: .complete).original, .retained)
            }
            try submit(&verified)
            XCTAssertEqual(try verified.finish(systemMoved: true, cleanup: .complete).original, .movedToRecentlyDeleted)
        }
    }

    func test_P0_VC_01_cleanupFailureNeverRewritesOriginalOrInventsRollback() throws {
        let failed = Review.Cleanup.failed(reason: "只读")
        var interrupted = try start()
        let retained = try interrupted.finish(systemMoved: nil, cleanup: failed)
        XCTAssertEqual(retained.original, .retained)
        XCTAssertEqual(retained.cleanup, failed)
        for (moved, state): (Bool?, Review.OriginalState) in [(true, .movedToRecentlyDeleted),
                                                             (false, .retained), (nil, .unknown)] {
            var review = try exported()
            try verify(&review)
            try submit(&review)
            XCTAssertThrowsError(try submit(&review))
            let outcome = try review.finish(systemMoved: moved, cleanup: failed)
            XCTAssertEqual(outcome.original, state)
            XCTAssertEqual(outcome.cleanup, failed)
            XCTAssertEqual(try review.finish(systemMoved: false, cleanup: .complete).original, state)
        }
    }
}
