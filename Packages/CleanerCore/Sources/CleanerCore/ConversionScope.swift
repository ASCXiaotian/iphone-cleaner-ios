import Foundation

/// 写入前固定授权范围。入库后只允许增加本次成功回执给出的那一个新 ID。
public struct ConversionScope {
    public let revision: String
    private let visible: Set<String>
    private let limited: Bool

    public init(visible: Set<String>, limited: Bool, revision: UUID) {
        self.visible = visible
        self.limited = limited
        self.revision = revision.uuidString
    }

    public func validate(visible current: Set<String>, limited now: Bool,
                         original: String, saved: String? = nil) throws {
        var expected = visible
        if let saved {
            try validateIDs([original, saved])
            guard expected.insert(saved).inserted else { throw ConversionReview.Failure.invalidCopy }
        }
        guard limited == now, visible.contains(original), current == expected
        else { throw DeletionReview.Rejection.changedSinceConfirmation }
    }
}
