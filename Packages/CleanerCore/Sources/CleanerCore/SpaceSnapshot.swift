import Foundation

public struct SpaceSnapshot: Equatable, Codable, Sendable {
    public let totalBytes: Int64
    public let availableBytes: Int64
    public let capturedAt: Date
    public var usedBytes: Int64 { totalBytes - availableBytes }

    public init?(totalBytes: Int64, availableBytes: Int64, capturedAt: Date = Date()) {
        guard totalBytes > 0, (0...totalBytes).contains(availableBytes),
              capturedAt.timeIntervalSinceReferenceDate.isFinite,
              capturedAt >= .distantPast, capturedAt <= .distantFuture else { return nil }
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.capturedAt = capturedAt
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard let value = try Self(
            totalBytes: fields.decode(Int64.self, forKey: .totalBytes),
            availableBytes: fields.decode(Int64.self, forKey: .availableBytes),
            capturedAt: fields.decode(Date.self, forKey: .capturedAt)
        ) else { throw SpaceHistory.Failure.invalidSample }
        self = value
    }

    /// 调用方须保证同一卷、同一统计口径。保留负值，不归因为清理效果。
    public func availableDelta(since previous: SpaceSnapshot) -> Int64? {
        guard totalBytes == previous.totalBytes else { return nil }
        return availableBytes - previous.availableBytes
    }
}
