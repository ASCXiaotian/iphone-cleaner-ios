import CleanerCore
import Photos
import PhotosUI
import UIKit

enum PhotoAccess: Equatable {
    case undecided, denied, restricted, limited, full
    var readable: Bool { self == .limited || self == .full }

    static var current: Self {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .notDetermined: return .undecided
        case .authorized: return .full
        case .limited: return .limited
        case .restricted: return .restricted
        case .denied: return .denied
        @unknown default: return .restricted
        }
    }
}

// 回调可能先于主队列上的 UI 刷新。先同步换代，再通知界面；最终提交和换代互斥。
final class PhotoObserver: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    private let lock = NSLock()
    private var revision = UUID()
    private let notify: @MainActor @Sendable () -> Void

    init(notify: @escaping @MainActor @Sendable () -> Void) {
        self.notify = notify
        super.init()
        PHPhotoLibrary.shared().register(self)
    }

    func stop() { PHPhotoLibrary.shared().unregisterChangeObserver(self) }

    var current: UUID {
        lock.lock()
        defer { lock.unlock() }
        return revision
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        lock.lock()
        revision = UUID()
        lock.unlock()
        Task { @MainActor in notify() }
    }

    func ifCurrent(_ expected: UUID, _ action: () throws -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        guard revision == expected else { throw PhotoFailure.changed }
        try action()
    }
}

protocol PhotoWriting {
    func move(_ assets: [PHAsset], completion: @escaping @Sendable (PhotoLog.Status, String) -> Void)
}

struct PhotoWriter: PhotoWriting {
    func move(_ assets: [PHAsset], completion: @escaping @Sendable (PhotoLog.Status, String) -> Void) {
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.deleteAssets(assets as NSArray)
        }, completionHandler: { success, error in
            if success {
                completion(.moved, "已移入「最近删除」。")
                return
            }
            let issue = error as NSError?
            if let issue, (issue.domain == PHPhotosErrorDomain &&
                [PHPhotosError.Code.userCancelled, .accessUserDenied].contains(where: { $0.rawValue == issue.code })) ||
                (issue.domain == NSCocoaErrorDomain && issue.code == NSUserCancelledError) {
                completion(.cancelled, "已取消，系统未允许移入。")
            } else {
                completion(.failed, "移入失败。" + (error?.localizedDescription ?? "系统没有完成请求。"))
            }
        })
    }
}
