public struct SpaceSnapshot: Equatable {
    public let totalBytes: Int64
    public let availableBytes: Int64
    public var usedBytes: Int64 { totalBytes - availableBytes }

    public init?(totalBytes: Int64, availableBytes: Int64) {
        guard totalBytes > 0, (0...totalBytes).contains(availableBytes) else { return nil }
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
    }

    /// 调用方须保证同一卷、同一统计口径。保留负值，不归因为清理效果。
    public func availableDelta(since previous: SpaceSnapshot) -> Int64? {
        guard totalBytes == previous.totalBytes else { return nil }
        return availableBytes - previous.availableBytes
    }
}
