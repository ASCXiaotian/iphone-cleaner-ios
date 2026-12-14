import CleanerCore
import CoreLocation
import Photos

extension PhotoRow {
    func identity() throws -> ConversionReview.Identity {
        guard let version = item.version else { throw PhotoFailure.changed }
        return .init(id: id, version: version)
    }
}

struct ConversionAsset {
    let asset: PHAsset
    let row: PhotoRow

    func sameVersion(as other: Self) -> Bool {
        row == other.row && asset.location?.coordinate.latitude == other.asset.location?.coordinate.latitude &&
            asset.location?.coordinate.longitude == other.asset.location?.coordinate.longitude
    }

    func preservesMetadata(of original: PHAsset) -> Bool {
        guard asset.creationDate == original.creationDate, asset.isFavorite == original.isFavorite else { return false }
        switch (asset.location, original.location) {
        case (nil, nil): return true
        case let (new?, old?): return new.distance(from: old) <= 1
        default: return false
        }
    }
}

protocol ConversionLibraryAccess {
    func visibleIDs() async throws -> Set<String>
    func fetch(_ id: String, mode: PhotoMode?, location: MediaItem.Location) throws -> ConversionAsset
    func save(_ file: URL, original: PHAsset, move: Bool,
              completion: @escaping @Sendable (ConversionReview.WriteResult, String?) -> Void)
}

/// PhotoKit 在自己的队列执行 change block。占位 ID 只交给同一次写入的 completion。
private final class CreationReceipt: @unchecked Sendable {
    private let lock = NSLock()
    private var id: String?
    func store(_ value: String?) {
        lock.lock()
        id = value
        lock.unlock()
    }
    func read() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return id
    }
}

struct ConversionLibrary: ConversionLibraryAccess {
    func visibleIDs() async throws -> Set<String> {
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        let assets = PHAsset.fetchAssets(with: options)
        var result = Set<String>()
        for i in 0..<assets.count {
            try Task.checkCancellation()
            result.insert(autoreleasepool { assets.object(at: i).localIdentifier })
        }
        return result
    }

    func fetch(_ id: String, mode: PhotoMode?, location: MediaItem.Location) throws -> ConversionAsset {
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        let results = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: options)
        guard results.count == 1, let asset = results.firstObject, asset.localIdentifier == id,
              let row = PhotoScanner().snapshot(asset, mode: mode, location: location)
        else { throw PhotoFailure.changed }
        return ConversionAsset(asset: asset, row: row)
    }

    func save(_ file: URL, original: PHAsset, move: Bool,
              completion: @escaping @Sendable (ConversionReview.WriteResult, String?) -> Void) {
        let receipt = CreationReceipt()
        PHPhotoLibrary.shared().performChanges({
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = move
            request.addResource(with: original.mediaType == .video ? .video : .photo, fileURL: file, options: options)
            request.creationDate = original.creationDate
            request.location = original.location
            request.isFavorite = original.isFavorite
            receipt.store(request.placeholderForCreatedAsset?.localIdentifier)
        }, completionHandler: { success, error in
            if success && error == nil {
                completion(.saved(placeholderID: receipt.read()), nil)
            } else if !success, let error {
                completion(.failed, error.localizedDescription)
            } else {
                completion(.unknown, nil)
            }
        })
    }
}
