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
    public enum Media: Equatable {
        case livePhoto, still
        /// 必须从实际视频轨读取。轨道或音频状态无法核实时传 nil。
        case video(duration: TimeInterval, hasAudio: Bool)
    }
    public enum Export {
        case video(playable: Bool, track: Media?, bytes: Int64?, decoded: Set<Frame>)
        case still(decodable: Bool, geometry: Geometry)
    }
    public enum Failure: Error {
        case invalidInput, originalNotLocal, unsupportedFeatures, insufficientSpace, wrongStep
        case invalidExport, insufficientSavings, invalidCopy, notConfirmed
    }
    public enum WriteResult { case failed, unknown, saved(placeholderID: String?) }
    public enum CopyState { case notWritten, unknown, retainedUnverified, verified }
    public enum OriginalState { case retained, movedToRecentlyDeleted, unknown }
    public enum Cleanup: Equatable { case complete, failed(reason: String) }
    public struct Outcome: Equatable {
        public let original: OriginalState
        public let copy: CopyState
        public let cleanup: Cleanup
    }

    private enum Phase {
        case exporting, readyToSave, writeSubmitted, awaitingVerification(String?)
        case awaitingConfirmation(Identity), removalSubmitted, closed
    }
    private var phase = Phase.exporting
    private var state = OriginalState.retained
    private var copyState = CopyState.notWritten
    private var verifiedMedia: Media?
    private let original: Identity
    private let media: Media
    private let bytes: Int64
    private var expected: Geometry
    private let scope: String
    public let warning: String?
    /// 入库须沿用本次预检的选项，策略变化时重新预检。
    public let shouldMoveFile: Bool

    /// 第 1 步。availableBytes 取自 important usage，仅对已核实在本机的原件预检。
    public init(original: Identity, media: Media, features: Set<Feature>?, originalBytes: Int64?,
                location: MediaItem.Location, shouldMoveFile: Bool, availableBytes: Int64, expected: Geometry,
                authorizationRevision: String) throws {
        try validateIDs([original.id])
        try validateIDs([original.version])
        try validateIDs([authorizationRevision])
        guard location == .local else { throw Failure.originalNotLocal }
        guard let originalBytes, originalBytes > 0,
              expected.width > 0, expected.height > 0,
              !expected.width.multipliedReportingOverflow(by: expected.height).overflow
        else { throw Failure.invalidInput }
        guard features?.isEmpty == true else { throw Failure.unsupportedFeatures }
        // 先扣余量与一份原件，再比较剩下的半份（向上取整）或一整份。无需乘法或浮点转换。
        let reserve: Int64 = 200_000_000
        let extra = shouldMoveFile ? originalBytes / 2 + originalBytes % 2 : originalBytes
        guard availableBytes >= reserve, availableBytes - reserve >= originalBytes,
              availableBytes - reserve - originalBytes >= extra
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
        self.shouldMoveFile = shouldMoveFile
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

    public var canCancel: Bool {
        switch phase {
        case .exporting, .readyToSave: return true
        default: return false
        }
    }

    public mutating func cancel() throws {
        guard canCancel else { throw Failure.wrongStep }
        phase = .closed
    }

    // 顺序错误使核验失效，但重复点击不能吞掉已提交的写入或删除回执。
    private mutating func takeStep() -> Phase {
        let step = phase
        switch step {
        case .writeSubmitted, .removalSubmitted: break
        default: phase = .closed
        }
        return step
    }

    /// 第 2–3 步。导出中断或文件不可读传 nil。失败消耗当前步骤，不允许沿用旧证据重试。
    public mutating func checkExport(_ file: Export?, videoGeometry: Geometry? = nil) throws {
        guard case .exporting = takeStep() else { throw Failure.wrongStep }
        switch (media, file) {
        case let (.video, .video(playable, track, size, decoded)):
            guard playable, matchesVideo(track), let size, size > 0,
                  decoded == Set(Frame.allCases) else { throw Failure.invalidExport }
            // 正整数节省量 >= ceil(bytes / 10)，即严格大于 floor((bytes - 1) / 10)。
            guard size < bytes, bytes - size > (bytes - 1) / 10 else { throw Failure.insufficientSavings }
            // 系统预设可能缩放。先锁定实际导出尺寸和方向，移动入库后不能再依赖临时文件。
            if let shape = videoGeometry {
                guard shape.width > 0, shape.height > 0,
                      !shape.width.multipliedReportingOverflow(by: shape.height).overflow
                else { throw Failure.invalidExport }
                expected = shape
            }
        case let (.livePhoto, .still(decodable, geometry)):
            guard decodable, geometry == expected else { throw Failure.invalidExport }
        default:
            throw Failure.invalidExport
        }
        phase = .readyToSave
    }

    /// 第 4 步。与平台提交写入处于同一同步区间，从这里开始不可撤回。
    public mutating func submitWrite() throws {
        guard case .readyToSave = takeStep() else { throw Failure.wrongStep }
        phase = .writeSubmitted
        copyState = .unknown
    }

    /// 仅处理首次写入回执。写入成功就保留副本，即使随后无法按占位 ID 回读。
    public mutating func recordWrite(_ result: WriteResult) throws {
        guard case .writeSubmitted = phase else { throw Failure.wrongStep }
        phase = .closed
        switch result {
        case .failed: copyState = .notWritten
        case .unknown: break
        case let .saved(placeholderID):
            copyState = .retainedUnverified
            phase = .awaitingVerification(placeholderID)
        }
    }

    /// 第 5 步。核实创建日期、位置和收藏状态已保留，并校验回读的副本。
    public mutating func verifySaved(metadataPreserved: Bool, reloaded: Identity?,
                                     type: Media?, decodable: Bool, geometry: Geometry?) throws {
        guard case let .awaitingVerification(placeholderID) = takeStep() else { throw Failure.wrongStep }
        guard metadataPreserved, let reloaded, placeholderID == reloaded.id, decodable,
              geometry == expected else { throw Failure.invalidCopy }
        try validateIDs([original.id, reloaded.id])
        try validateIDs([reloaded.version])
        switch (media, type) {
        case (.livePhoto, .still): break
        case (.video, _) where matchesVideo(type): break
        default: throw Failure.invalidCopy
        }
        copyState = .verified
        verifiedMedia = type
        phase = .awaitingConfirmation(reloaded)
    }

    /// 第 6 步。对比后单独确认，临提交时重取两份身份、版本和授权范围。
    public mutating func submitRemoval(confirmed: Bool, currentOriginal: Identity?, currentCopy: Identity?,
                                       authorizationRevision: String) throws {
        guard case let .awaitingConfirmation(copy) = takeStep() else { throw Failure.wrongStep }
        guard confirmed, authorizationRevision == scope, currentOriginal == original, currentCopy == copy
        else { throw Failure.notConfirmed }
        phase = .removalSubmitted
        state = .unknown
    }

    /// 将普通删除复核和转换复核绑定到同一份单条、不可变的原件计划。
    public mutating func removeOriginal(gate: inout PhotoCommit, current: DeletionReview,
                                        visible: Set<String>, original: Identity, copy: Identity,
                                        decoded: (media: Media, geometry: Geometry),
                                        writable: Bool, perform: () -> Void) throws {
        guard decoded.media == verifiedMedia, decoded.geometry == expected else { throw Failure.invalidCopy }
        guard current.candidates.count == 1, let item = current.candidates.first,
              item.id == original.id, item.version == original.version, item.location == .local,
              item.sizeBytes == UInt64(bytes), visible.contains(copy.id)
        else { throw Failure.notConfirmed }
        try gate.submit(current: current, visibleIDs: visible, writable: writable, targetIDs: [original.id]) {
            try submitRemoval(confirmed: true, currentOriginal: original, currentCopy: copy,
                              authorizationRevision: current.authorizationRevision)
            perform()
        }
    }

    /// 第 7 步。只有提交后才采信系统回执。未收到回执不能推断原件仍在或已经移入。
    public mutating func finish(systemMoved: Bool?, cleanup: Cleanup) throws -> Outcome {
        // 不能用提前结算代替取消。写入中断且无回执时，先明确记录 .unknown。
        if case .writeSubmitted = phase { throw Failure.wrongStep }
        if case .removalSubmitted = phase, let systemMoved {
            state = systemMoved ? .movedToRecentlyDeleted : .retained
        }
        phase = .closed
        return Outcome(original: state, copy: copyState, cleanup: cleanup)
    }
}
