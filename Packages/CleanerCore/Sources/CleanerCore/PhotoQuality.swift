import Foundation

/// 输入为无行填充的 8 位灰度缩略图。两个分数均在 0...255，越低越值得优先复核。
public struct PhotoQuality: Equatable {
    public let sharpness: Double
    public let brightness: Double

    public init?(gray: [UInt8], width: Int, height: Int) {
        guard (2...256).contains(width), (2...256).contains(height),
              gray.count == width * height else { return nil }
        var sum = 0
        var gradient = 0
        for i in gray.indices {
            let value = Int(gray[i])
            sum += value
            if i % width != 0 { gradient += abs(value - Int(gray[i - 1])) }
            if i >= width { gradient += abs(value - Int(gray[i - width])) }
        }
        brightness = Double(sum) / Double(gray.count)
        sharpness = Double(gradient) / Double(2 * gray.count - width - height)
    }

    public enum Filter {
        case blurry, dark

        // 初始经验阈值。纯色、夜景也可能入选，不能据此推断用户意图。
        public func score(_ quality: PhotoQuality) -> Double? {
            switch self {
            case .blurry: return quality.sharpness <= 3 ? quality.sharpness : nil
            case .dark: return quality.brightness <= 32 ? quality.brightness : nil
            }
        }

        public func candidates(_ items: [MediaItem], measured: [String: PhotoQuality]) throws -> [MediaItem] {
            try validateIDs(items.map(\.id))
            return items.compactMap { item -> (item: MediaItem, score: Double)? in
                guard item.kind == .photo, item.eligible,
                      item.creationDate?.timeIntervalSinceReferenceDate.isFinite != false,
                      item.editDate?.timeIntervalSinceReferenceDate.isFinite != false,
                      let quality = measured[item.id], let score = score(quality) else { return nil }
                return (item, score)
            }.sorted {
                if $0.score != $1.score { return $0.score < $1.score }
                return PhotoFacts.newer($0.item, $1.item)
            }.map(\.item)
        }
    }
}
