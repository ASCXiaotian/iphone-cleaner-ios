import Foundation

/// VC-01…03 的一次性判定。平台提供每一步的新证据；核验通过也不能代替普通删除复核。
public struct ConversionReview {
    public struct Identity: Equatable {
        public let id: String
        public let version: String

        public init(id: String, version: String) {
            self.id = id
            self.version = version
        }
    }

    public struct Geometry: Equatable {
        public enum Orientation { case up, down, left, right }
        public let width: Int
        public let height: Int
        public let orientation: Orientation

        public init(width: Int, height: Int, orientation: Orientation) {
            self.width = width
            self.height = height
            self.orientation = orientation
        }
    }

    public enum Feature: Hashable { case hdr, dolbyVision, slowMotion, cinematic }
    public enum Frame: CaseIterable { case first, middle, last }
    public enum Media {
        case livePhoto, still
        /// 必须从实际视频轨读取。轨道或音频状态无法核实时传 nil。
        case video(duration: TimeInterval, hasAudio: Bool)
    }
    public enum Export {
        case video(playable: Bool, track: Media?, bytes: Int64?, decoded: Set<Frame>)
        case still(decodable: Bool, geometry: Geometry)
    }
    public enum Failure: Error {
        case invalidInput, unsupportedFeatures, insufficientSpace, wrongStep
        case invalidExport, insufficientSavings, invalidCopy, notConfirmed
    }
    public enum OriginalState { case retained, movedToRecentlyDeleted, unknown }
    public enum Cleanup: Equatable { case complete, failed(reason: String) }
    public struct Outcome: Equatable {
        public let original: OriginalState
        public let cleanup: Cleanup
    }

    private enum Phase {
        case exporting, readyToSave, awaitingConfirmation(Identity), submitted, closed
    }
    private var phase = Phase.exporting
    private var state = OriginalState.retained
    private let original: Identity
    private let media: Media
    private let bytes: Int64
    private let expected: Geometry
    private let scope: String
    public let warning: String?

    /// 第 1 步。availableBytes 取自 important usage。用减法避免乘 1.5、求和或转浮点时溢出/失真。
    public init(original: Identity, media: Media, features: Set<Feature>?, originalBytes: Int64?,
                estimatedOutput: Int64, availableBytes: Int64, expected: Geometry,
                authorizationRevision: String) throws {
        try validateIDs([original.id])
        try validateIDs([original.version])
        try validateIDs([authorizationRevision])
        guard let originalBytes, originalBytes > 0, estimatedOutput > 0,
              expected.width > 0, expected.height > 0,
              !expected.width.multipliedReportingOverflow(by: expected.height).overflow
        else { throw Failure.invalidInput }
        guard features?.isEmpty == true else { throw Failure.unsupportedFeatures }
        let reserve: Int64 = 200_000_000
        guard availableBytes >= reserve, availableBytes - reserve >= estimatedOutput,
              availableBytes - reserve - estimatedOutput >= estimatedOutput / 2 + estimatedOutput % 2
        else { throw Failure.insufficientSpace }
        switch media {
        case let .video(duration, _):
            guard duration.isFinite, duration > 0 else { throw Failure.invalidInput }
            warning = nil
        case .livePhoto:
            warning = "动态效果和声音将无法恢复"
        case .still:
            throw Failure.invalidInput
        }
        self.original = original
        self.media = media
        self.bytes = originalBytes
        self.expected = expected
        self.scope = authorizationRevision
    }

    private func matchesVideo(_ copy: Media?) -> Bool {
        guard case let .video(duration, audio) = media,
              case let .video(actual, sound) = copy, actual.isFinite, actual > 0,
              !audio || sound else { return false }
        let tolerance = max(0.1, duration * 0.01)
        // 直接比较上下界，避免浮点相减把恰好在边界的 1.1 秒误判为超差。
        return actual >= duration - tolerance && actual <= duration + tolerance
    }

    // 顺序错误也使本次核验失效。提交后的事实只能由系统回执结算。
    private mutating func takeStep() -> Phase {
        let step = phase
        if case .submitted = step { return step }
        phase = .closed
        return step
    }

    /// 第 2–3 步。导出中断或文件不可读传 nil。失败消耗当前步骤，不允许沿用旧证据重试。
    public mutating func checkExport(_ file: Export?) throws {
        guard case .exporting = takeStep() else { throw Failure.wrongStep }
        switch (media, file) {
        case let (.video, .video(playable, track, size, decoded)):
            guard playable, matchesVideo(track), let size, size > 0,
                  decoded == Set(Frame.allCases) else { throw Failure.invalidExport }
            // 正整数节省量 >= ceil(bytes / 10)，即严格大于 floor((bytes - 1) / 10)。
            guard size < bytes, bytes - size > (bytes - 1) / 10 else { throw Failure.insufficientSavings }
        case let (.livePhoto, .still(decodable, geometry)):
            guard decodable, geometry == expected else { throw Failure.invalidExport }
        default:
            throw Failure.invalidExport
        }
        phase = .readyToSave
    }

    /// 第 4–5 步。写入时沿用创建日期、位置和收藏状态。失败不得提供占位 ID。
    public mutating func verifySaved(metadataPreserved: Bool, placeholderID: String?, reloaded: Identity?,
                                     type: Media?, decodable: Bool, geometry: Geometry?) throws {
        guard case .readyToSave = takeStep() else { throw Failure.wrongStep }
        guard metadataPreserved, let reloaded, placeholderID == reloaded.id, decodable,
              geometry == expected else { throw Failure.invalidCopy }
        try validateIDs([original.id, reloaded.id])
        try validateIDs([reloaded.version])
        switch (media, type) {
        case (.livePhoto, .still): break
        case (.video, _) where matchesVideo(type): break
        default: throw Failure.invalidCopy
        }
        phase = .awaitingConfirmation(reloaded)
    }

    /// 第 6 步。对比后单独确认，临提交时重取两份身份、版本和授权范围。
    public mutating func submitRemoval(confirmed: Bool, currentOriginal: Identity?, currentCopy: Identity?,
                                       authorizationRevision: String) throws {
        guard case let .awaitingConfirmation(copy) = takeStep() else { throw Failure.wrongStep }
        guard confirmed, authorizationRevision == scope, currentOriginal == original, currentCopy == copy
        else { throw Failure.notConfirmed }
        phase = .submitted
        state = .unknown
    }

    /// 第 7 步。只有提交后才采信系统回执。未收到回执不能推断原件仍在或已经移入。
    public mutating func finish(systemMoved: Bool?, cleanup: Cleanup) -> Outcome {
        if case .submitted = phase, let systemMoved {
            state = systemMoved ? .movedToRecentlyDeleted : .retained
        }
        phase = .closed
        return Outcome(original: state, cleanup: cleanup)
    }
}
