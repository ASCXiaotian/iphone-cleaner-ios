import AVFoundation
import Cinematic
import CleanerCore
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import Photos
import UniformTypeIdentifiers
import os

enum VideoQuality: String, CaseIterable, Sendable {
    case balanced = "均衡（最高 720p）"
    case compact = "省空间（最高 540p）"
    case clear = "清晰（最高 1080p）"

    fileprivate var preset: String {
        switch self {
        case .balanced: return AVAssetExportPreset1280x720
        case .compact: return AVAssetExportPreset960x540
        case .clear: return AVAssetExportPreset1920x1080
        }
    }
}

struct ConversionMedia {
    fileprivate typealias Failure = ConversionReview.Failure
    fileprivate typealias Geometry = ConversionReview.Geometry
    fileprivate typealias Feature = ConversionReview.Feature

    struct Input {
        let media: ConversionReview.Media
        let features: Set<ConversionReview.Feature>
        let geometry: ConversionReview.Geometry
        fileprivate let source: Source
    }

    struct Output {
        let bytes: Int64
        let evidence: ConversionReview.Export
        let geometry: ConversionReview.Geometry
    }

    fileprivate enum Source: Sendable {
        case photo(Data, CGImagePropertyOrientation)
        case movie(Movie)
    }

    // 仅持有 PhotoKit 交付的只读版本。预检结束才交给写入任务，导出会话在任务内创建。
    fileprivate struct Movie: @unchecked Sendable {
        let asset: AVAsset
        let mix: AVAudioMix?
    }

    func requireLocal(_ asset: PHAsset) async throws {
        try Task.checkCancellation()
        let live = asset.mediaSubtypes.contains(.photoLive)
        let video = asset.mediaType == .video
        let resources = PHAssetResource.assetResources(for: asset)
        let roles = resources.map(PhotoScanner.role)
        guard video || (asset.mediaType == .image && live),
              let indexes = PhotoFacts.originals(roles, video: video, live: live) else { throw Failure.originalNotLocal }
        let manager = PHAssetResourceManager.default()
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        for index in indexes {
            try Task.checkCancellation()
            // 只记录收到过非空块。必须等整个资源成功读完，避免首块命中缓存就放行。
            let received = OSAllocatedUnfairLock(initialState: false)
            let complete = await OnceRequest<Bool>().run(timeout: 300) { finish in
                let id = manager.requestData(for: resources[index], options: options, dataReceivedHandler: { data in
                    if !data.isEmpty { received.withLock { $0 = true } }
                }, completionHandler: { error in
                    finish(error == nil && received.withLock { $0 })
                })
                return { manager.cancelDataRequest(id) }
            }
            try Task.checkCancellation()
            guard complete == true else { throw Failure.originalNotLocal }
        }
    }

    func prepare(_ asset: PHAsset) async throws -> Input {
        try Task.checkCancellation()
        if asset.mediaType == .image && asset.mediaSubtypes.contains(.photoLive) {
            let photo = try await currentPhoto(asset)
            let geometry = Geometry(width: asset.pixelWidth, height: asset.pixelHeight, orientation: .up)
            return Input(media: .livePhoto, features: [], geometry: geometry, source: .photo(photo.data, photo.orientation))
        }
        guard asset.mediaType == .video else { throw Failure.invalidInput }
        var features = Set<Feature>()
        if asset.mediaSubtypes.contains(.videoHighFrameRate) { features.insert(.slowMotion) }
        if asset.mediaSubtypes.contains(.videoCinematic) { features.insert(.cinematic) }
        do {
            // 即使渲染后已看不到 HDR 等标记，原片仍要受保护。
            let original = try await movie(asset, version: .original)
            let before = try await probe(original, decode: false)
            features.formUnion(before.features)
            let current = try await movie(asset, version: .current)
            let edited = try await probe(current, decode: false)
            features.formUnion(edited.features)
            let media = ConversionReview.Media.video(duration: edited.duration, hasAudio: before.hasAudio || edited.hasAudio)
            return Input(media: media, features: features, geometry: edited.geometry, source: .movie(current))
        } catch {
            try Task.checkCancellation()
            if !features.isEmpty { throw Failure.unsupportedFeatures }
            throw error
        }
    }

    func export(_ input: Input, to url: URL, quality: VideoQuality = .balanced) async throws {
        try Task.checkCancellation()
        guard input.features.isEmpty else { throw Failure.unsupportedFeatures }
        guard url.isFileURL else { throw Failure.invalidExport }
        let width = input.geometry.width
        let height = input.geometry.height
        try await timed(seconds: 3600) { [source = input.source] in
            switch source {
            case let .movie(movie):
                guard let session = AVAssetExportSession(asset: movie.asset, presetName: quality.preset),
                      session.supportedFileTypes.contains(.mov) else { throw Failure.invalidExport }
                session.audioMix = movie.mix
                try Task.checkCancellation()
                #if compiler(>=6.2)
                // Xcode 26 的 async 接口由 SDK 回部署到 iOS 16。
                try await session.export(to: url, as: .mov)
                #else
                try await LegacyExport(session: session).run(url)
                #endif
            case let .photo(data, orientation):
                try autoreleasepool {
                    try writeJPEG(data, orientation: orientation, width: width, height: height, to: url)
                }
            }
        }
    }

    #if compiler(<6.2)
    // 旧 SDK 没有回部署签名，同样必须等导出器回执后才能删除输出文件。
    private struct LegacyExport: @unchecked Sendable {
        let session: AVAssetExportSession

        func run(_ url: URL) async throws {
            session.outputURL = url
            session.outputFileType = .mov
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                await withCheckedContinuation { continuation in
                    session.exportAsynchronously { continuation.resume() }
                    if Task.isCancelled { session.cancelExport() }
                }
                try Task.checkCancellation()
                guard session.status == .completed else { throw Failure.invalidExport }
            } onCancel: {
                session.cancelExport()
            }
        }
    }
    #endif

    // 任务组退出时会等子任务真正结束。超时与外部取消都会传到 export(to:as:)。
    // 同步 Image I/O 也必须先返回，清扫才能安全开始。不能用 OnceRequest 提前放行。
    private func timed(seconds: Int, work: @escaping @Sendable () async throws -> Void) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            defer { group.cancelAll() }
            group.addTask {
                try Task.checkCancellation()
                try await work()
                try Task.checkCancellation()
            }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw Failure.invalidExport
            }
            _ = try await group.next()
        }
        try Task.checkCancellation()
    }

    func inspect(_ url: URL, live: Bool) async throws -> Output {
        try Task.checkCancellation()
        guard url.isFileURL else { throw Failure.invalidExport }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0 else { throw Failure.invalidExport }
        let bytes = Int64(size)
        if live {
            let geometry = try jpegGeometry(Data(contentsOf: url))
            return Output(bytes: bytes, evidence: .still(decodable: true, geometry: geometry), geometry: geometry)
        }
        let asset = AVURLAsset(url: url, options: [
            AVURLAssetPreferPreciseDurationAndTimingKey: true,
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
        ])
        let video = try await probe(Movie(asset: asset, mix: nil), decode: true)
        let evidence = ConversionReview.Export.video(playable: true, track: video.media, bytes: bytes, decoded: video.frames)
        return Output(bytes: bytes, evidence: evidence, geometry: video.geometry)
    }

    func readBack(_ asset: PHAsset, live: Bool) async throws
        -> (media: ConversionReview.Media, geometry: ConversionReview.Geometry) {
        try Task.checkCancellation()
        guard !asset.mediaSubtypes.contains(.photoLive), !asset.hasAdjustments else { throw Failure.invalidCopy }
        if live {
            guard asset.mediaType == .image, !asset.mediaSubtypes.contains(.photoAnimation) else { throw Failure.invalidCopy }
            let photo = try await currentPhoto(asset)
            guard photo.orientation == .up else { throw Failure.invalidCopy }
            let geometry = try jpegGeometry(photo.data)
            guard geometry.width == asset.pixelWidth, geometry.height == asset.pixelHeight else { throw Failure.invalidCopy }
            return (.still, geometry)
        }
        guard asset.mediaType == .video else { throw Failure.invalidCopy }
        let copy = try await movie(asset, version: .original)
        let video = try await probe(copy, decode: true)
        return (video.media, video.geometry)
    }
}

private extension ConversionMedia {
    func available(_ info: [AnyHashable: Any]?) -> Bool {
        info?[PHImageErrorKey] == nil && info?[PHImageCancelledKey] as? Bool != true &&
            info?[PHImageResultIsInCloudKey] as? Bool != true && info?[PHImageResultIsDegradedKey] as? Bool != true
    }

    func currentPhoto(_ asset: PHAsset) async throws -> (data: Data, orientation: CGImagePropertyOrientation) {
        let manager = PHImageManager.default()
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = false
        options.version = .current
        let result = await OnceRequest<(Data, CGImagePropertyOrientation)>().run(timeout: 60) { finish in
            let id = manager.requestImageDataAndOrientation(for: asset, options: options) { data, _, orientation, info in
                guard available(info), let data, !data.isEmpty else { finish(nil); return }
                finish((data, orientation))
            }
            return { manager.cancelImageRequest(id) }
        }
        try Task.checkCancellation()
        guard let result else { throw Failure.originalNotLocal }
        return result
    }

    func movie(_ asset: PHAsset, version: PHVideoRequestOptionsVersion) async throws -> Movie {
        try Task.checkCancellation()
        let manager = PHImageManager.default()
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = false
        options.version = version
        options.deliveryMode = .highQualityFormat
        let result = await OnceRequest<Movie>().run(timeout: 60) { finish in
            let id = manager.requestAVAsset(forVideo: asset, options: options) { video, mix, info in
                guard available(info), let video else { finish(nil); return }
                if let file = video as? AVURLAsset, !file.url.isFileURL { finish(nil); return }
                finish(Movie(asset: video, mix: mix))
            }
            return { manager.cancelImageRequest(id) }
        }
        try Task.checkCancellation()
        guard let result else { throw Failure.originalNotLocal }
        return result
    }

    func decodeImage(_ source: CGImageSource) throws -> CGImage {
        try Task.checkCancellation()
        let options = [kCGImageSourceShouldCache: true, kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, options),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              image.width > 0, image.height > 0 else { throw Failure.invalidExport }
        try Task.checkCancellation()
        return image
    }

    func writeJPEG(_ data: Data, orientation: CGImagePropertyOrientation, width: Int, height: Int, to url: URL) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw Failure.invalidInput }
        // PhotoKit 给出当前渲染版本的 EXIF 方向。把旋转、镜像一次性落实到像素，副本恒为正向。
        let oriented = CIImage(cgImage: try decodeImage(source)).oriented(orientation)
        guard oriented.extent.size == CGSize(width: width, height: height),
              let color = CGColorSpace(name: CGColorSpace.sRGB),
              let rendered = CIContext().createCGImage(oriented, from: oriented.extent, format: .RGBA8, colorSpace: color)
        else { throw Failure.invalidExport }
        try Task.checkCancellation()
        let jpeg = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(jpeg as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Failure.invalidExport }
        let properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.94,
                                           kCGImagePropertyOrientation: CGImagePropertyOrientation.up.rawValue]
        CGImageDestinationAddImage(output, rendered, properties as CFDictionary)
        guard CGImageDestinationFinalize(output), jpeg.length > 0 else { throw Failure.invalidExport }
        try Task.checkCancellation()
        try (jpeg as Data).write(to: url, options: .withoutOverwriting)
    }

    func jpegGeometry(_ data: Data) throws -> Geometry {
        try autoreleasepool {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let type = CGImageSourceGetType(source), type as String == UTType.jpeg.identifier,
                  CGImageSourceGetCount(source) == 1,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            else { throw Failure.invalidExport }
            if let orientation = properties[kCGImagePropertyOrientation] {
                guard (orientation as? NSNumber)?.intValue == 1 else { throw Failure.invalidExport }
            }
            let image = try decodeImage(source)
            return Geometry(width: image.width, height: image.height, orientation: .up)
        }
    }
}

private extension ConversionMedia {
    struct Video {
        let duration: TimeInterval
        let hasAudio: Bool
        let geometry: Geometry
        let features: Set<Feature>
        let frames: Set<ConversionReview.Frame>

        var media: ConversionReview.Media { .video(duration: duration, hasAudio: hasAudio) }
    }

    func probe(_ movie: Movie, decode: Bool) async throws -> Video {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let asset = movie.asset
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            // 文件型输入不能依赖外部媒体，编辑时间线也只能拼接本地片段。
            for track in tracks + audio {
                try Task.checkCancellation()
                if asset is AVURLAsset {
                    guard try await track.load(.isSelfContained) else { throw Failure.originalNotLocal }
                } else {
                    let segments = try await track.load(.segments)
                    for segment in segments where !segment.isEmpty {
                        guard let part = segment as? AVCompositionTrackSegment, part.sourceURL?.isFileURL == true
                        else { throw Failure.originalNotLocal }
                    }
                }
            }
            var features = Set<Feature>()
            if !decode {
                if #available(iOS 17, *), await CNAssetInfo.isCinematic(asset: asset) { features.insert(.cinematic) }
                for track in tracks {
                    try Task.checkCancellation()
                    features.formUnion(try await videoFeatures(track))
                }
            }
            // 多视频轨的实际显示尺寸、方向及主画面无法用一组证据描述。
            guard tracks.count == 1, let track = tracks.first, try await asset.load(.isPlayable),
                  try await track.load(.isEnabled), try await track.load(.isDecodable)
            else { throw features.isEmpty ? Failure.invalidExport : Failure.unsupportedFeatures }
            let range = try await track.load(.timeRange)
            guard range.start.isNumeric, range.end.isNumeric, range.duration.seconds.isFinite,
                  range.duration.seconds > 0 else { throw Failure.invalidExport }
            let geometry = try await videoGeometry(track)
            for sound in audio {
                try Task.checkCancellation()
                let span = try await sound.load(.timeRange)
                guard span.duration.seconds.isFinite, span.duration.seconds > 0,
                      try await sound.load(.isEnabled), try await sound.load(.isDecodable)
                else { throw Failure.invalidExport }
            }
            let frames = decode ? try await decodeFrames(asset, track: track, range: range) : []
            try Task.checkCancellation()
            return Video(duration: range.duration.seconds, hasAudio: !audio.isEmpty, geometry: geometry,
                         features: features, frames: frames)
        } onCancel: {
            movie.asset.cancelLoading()
        }
    }

    func videoFeatures(_ track: AVAssetTrack) async throws -> Set<Feature> {
        var features = Set<Feature>()
        if try await track.load(.mediaCharacteristics).contains(.containsHDRVideo) { features.insert(.hdr) }
        let formats = try await track.load(.formatDescriptions)
        guard !formats.isEmpty else { throw Failure.unsupportedFeatures }
        for format in formats {
            let fields = format.extensions
            let transfer = fields[.transferFunction]?.propertyListRepresentation as? String
            if transfer == kCVImageBufferTransferFunction_ITU_R_2100_HLG as String ||
                transfer == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String ||
                fields[.masteringDisplayColorVolume] != nil || fields[.contentLightLevelInfo] != nil {
                features.insert(.hdr)
            }
            // Profile 8.4 的编码类型是普通 hvc1，必须连同 Dolby 配置记录一起查（Apple TN3145）。
            let atoms = fields[.sampleDescriptionExtensionAtoms]?.propertyListRepresentation as? [String: Any]
            if CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_DolbyVisionHEVC ||
                atoms?["dvcC"] != nil || atoms?["dvvC"] != nil || atoms?["dvwC"] != nil {
                features.insert(.dolbyVision)
            }
        }
        // 还要覆盖编辑时间线中的变速片段，不能仅凭 PHAsset 的高帧率标记判断。
        for segment in try await track.load(.segments) where !segment.isEmpty {
            let mapping = segment.timeMapping
            let source = mapping.source.duration
            let target = mapping.target.duration
            guard source.isNumeric, target.isNumeric else { throw Failure.unsupportedFeatures }
            // 正常剪辑也会在两种时间刻度之间舍入。只有超过向上取整后的原时长才是拉长。
            let limit = CMTimeConvertScale(source, timescale: target.timescale, method: .roundTowardPositiveInfinity)
            if target > limit { features.insert(.slowMotion) }
        }
        return features
    }

    func videoGeometry(_ track: AVAssetTrack) async throws -> Geometry {
        let size = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        guard let width = Int(exactly: size.width), let height = Int(exactly: size.height),
              width > 0, height > 0 else { throw Failure.invalidExport }
        // 保留编码尺寸和实际旋转方向。镜像、斜切等无法用 Geometry 无损表达时拒绝。
        let orientation: Geometry.Orientation
        switch (transform.a, transform.b, transform.c, transform.d) {
        case (1, 0, 0, 1): orientation = .up
        case (-1, 0, 0, -1): orientation = .down
        case (0, 1, -1, 0): orientation = .right
        case (0, -1, 1, 0): orientation = .left
        default: throw Failure.invalidExport
        }
        return Geometry(width: width, height: height, orientation: orientation)
    }

    // 一个生成器只串行取三帧。取消处理器是唯一并发调用方，只能取消尚未完成的请求。
    struct Decoder: @unchecked Sendable {
        private let generator: AVAssetImageGenerator

        init(_ asset: AVAsset) {
            generator = AVAssetImageGenerator(asset: asset)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            generator.appliesPreferredTrackTransform = true
        }

        func check(_ sample: CMTime) async throws {
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                let (image, actual) = try await generator.image(at: sample)
                guard image.width > 0, image.height > 0, actual == sample else { throw Failure.invalidExport }
            } onCancel: {
                generator.cancelAllCGImageGeneration()
            }
        }
    }

    func decodeFrames(_ asset: AVAsset, track: AVAssetTrack, range: CMTimeRange) async throws -> Set<ConversionReview.Frame> {
        let decoder = Decoder(asset)
        // end 不包含在轨道里。按样本时间戳请求，可变帧率也不靠平均帧率倒推最后一帧。
        let tick = CMTime(value: 1, timescale: max(range.end.timescale, 60_000))
        let middle = CMTimeAdd(range.start, CMTimeMultiplyByFloat64(range.duration, multiplier: 0.5))
        let times: [(ConversionReview.Frame, CMTime)] = [
            (.first, range.start), (.middle, middle), (.last, CMTimeSubtract(range.end, tick))
        ]
        var decoded = Set<ConversionReview.Frame>()
        for (frame, time) in times {
            try Task.checkCancellation()
            guard let cursor = track.makeSampleCursor(presentationTimeStamp: time) else { throw Failure.invalidExport }
            let sample = cursor.presentationTimeStamp
            guard sample.isNumeric, sample >= range.start, sample < range.end else { throw Failure.invalidExport }
            try await timed(seconds: 30) { try await decoder.check(sample) }
            decoded.insert(frame)
        }
        return decoded
    }
}
