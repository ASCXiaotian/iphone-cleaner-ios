import CleanerCore
import AVFoundation
import ImageIO
import Photos
import UIKit
import Vision

enum OfflineMedia {
    static func thumbnail(_ asset: PHAsset, side: CGFloat = 320) async -> UIImage? {
        let manager = PHImageManager.default()
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = false
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .exact
        options.version = .current
        return await OnceRequest<UIImage>().run { finish in
            let id = manager.requestImage(for: asset, targetSize: CGSize(width: side, height: side),
                                          contentMode: .aspectFit, options: options) { image, info in
                if info?[PHImageCancelledKey] as? Bool == true || info?[PHImageErrorKey] != nil {
                    finish(nil)
                } else if info?[PHImageResultIsDegradedKey] as? Bool != true {
                    finish(image)
                }
            }
            return { manager.cancelImageRequest(id) }
        }
    }

    static func quality(_ asset: PHAsset) async -> PhotoQuality? {
        guard let image = await thumbnail(asset, side: 160), let cg = image.cgImage,
              !Task.isCancelled, cg.width >= 2, cg.height >= 2 else { return nil }
        return autoreleasepool {
            // 保留宽高比。旋转和镜像不改变双向平均梯度或亮度，避免另建全尺寸位图。
            let scale = min(1, 160.0 / Double(max(cg.width, cg.height)))
            let width = Int(Double(cg.width) * scale)
            let height = Int(Double(cg.height) * scale)
            guard width >= 2, height >= 2 else { return nil }
            var pixels = [UInt8](repeating: 0, count: width * height)
            let rendered = pixels.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                              bitsPerComponent: 8, bytesPerRow: width,
                                              space: CGColorSpaceCreateDeviceGray(),
                                              bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                context.draw(cg, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
                return true
            }
            guard rendered, !Task.isCancelled else { return nil }
            return PhotoQuality(gray: pixels, width: width, height: height)
        }
    }

    static func feature(_ asset: PHAsset) async -> VNFeaturePrintObservation? {
        guard let image = await thumbnail(asset), let cg = image.cgImage, !Task.isCancelled else { return nil }
        return autoreleasepool {
            let request = VNGenerateImageFeaturePrintRequest()
            request.revision = VNGenerateImageFeaturePrintRequestRevision1
            request.imageCropAndScaleOption = .scaleFit
            let handler = VNImageRequestHandler(cgImage: cg, orientation: image.imageOrientation.exif, options: [:])
            do {
                try handler.perform([request])
                return request.results?.first
            } catch { return nil }
        }
    }

    // 仅把明确需要联网的错误或系统云端标识视作仅云。缩略图不能证明原件在本机。
    private static func locality(local: Bool, cloud: Bool, cancelled: Bool, error: NSError?) -> MediaItem.Location {
        let issue: PhotoFacts.RequestError?
        if cancelled { issue = .cancelled }
        else if let error {
            issue = error.domain == PHPhotosErrorDomain &&
                error.code == PHPhotosError.Code.networkAccessRequired.rawValue ? .networkRequired : .other
        } else { issue = nil }
        return PhotoFacts.location(hasOriginal: local, inCloud: cloud, error: issue)
    }

    static func location(_ asset: PHAsset, singleOriginal: Bool) async -> MediaItem.Location {
        guard singleOriginal else { return .unknown }
        if asset.mediaType == .video {
            let manager = PHImageManager.default()
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = false
            options.version = .original
            return await OnceRequest<MediaItem.Location>().run { finish in
                let id = manager.requestAVAsset(forVideo: asset, options: options) { video, _, info in
                    finish(locality(local: video != nil, cloud: info?[PHImageResultIsInCloudKey] as? Bool == true,
                                    cancelled: info?[PHImageCancelledKey] as? Bool == true,
                                    error: info?[PHImageErrorKey] as? NSError))
                }
                return { manager.cancelImageRequest(id) }
            } ?? .unknown
        }
        // 编辑版本或多原件可能只具备部分数据。无需读取文件，也不把渲染版本算成本地原件。
        guard !asset.hasAdjustments else { return .unknown }
        let options = PHContentEditingInputRequestOptions()
        options.isNetworkAccessAllowed = false
        return await OnceRequest<MediaItem.Location>().run { finish in
            let id = asset.requestContentEditingInput(with: options) { input, info in
                finish(locality(local: input?.fullSizeImageURL?.isFileURL == true,
                                cloud: info[PHContentEditingInputResultIsInCloudKey] as? Bool == true,
                                cancelled: info[PHContentEditingInputCancelledKey] as? Bool == true,
                                error: info[PHContentEditingInputErrorKey] as? NSError))
            }
            return { asset.cancelContentEditingInputRequest(id) }
        } ?? .unknown
    }
}

private extension UIImage.Orientation {
    var exif: CGImagePropertyOrientation {
        switch self {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }
}
