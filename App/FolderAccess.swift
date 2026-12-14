import CleanerCore
import CryptoKit
import Foundation

/// 只由 FolderWorker 串行调用。资源标识只在扫描到本次确认之间比较，不持久化。
final class FolderAccess: FolderAccessing {
    private var identifiers: [String: any NSObjectProtocol] = [:]

    func resetScan() { identifiers.removeAll() }

    private func bookmarkURL() throws -> URL {
        let manager = FileManager.default
        var folder = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                     appropriateFor: nil, create: true)
            .appendingPathComponent("FolderAccess", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        return folder.appendingPathComponent("directory.bookmark", isDirectory: false)
    }

    func forget() throws {
        try Data().write(to: bookmarkURL(), options: [.atomic, .completeFileProtection])
    }

    func remember(_ root: URL) throws {
        // iOS 目录选择器的安全作用域 URL 使用最小书签，显式安全作用域选项仅适用于 Mac。
        let data = try root.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil,
                                         relativeTo: nil)
        try data.write(to: bookmarkURL(), options: [.atomic, .completeFileProtection])
    }

    func resolve() throws -> (url: URL, stale: Bool) {
        let data = try Data(contentsOf: bookmarkURL())
        guard !data.isEmpty else { throw FolderFailure.permission }
        var stale = false
        let url = try URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutImplicitStartAccessing],
                          relativeTo: nil, bookmarkDataIsStale: &stale)
        return (url, stale)
    }

    func start(_ root: URL) -> Bool { root.startAccessingSecurityScopedResource() }
    func stop(_ root: URL) { root.stopAccessingSecurityScopedResource() }

    func coordinate(_ url: URL, _ intent: FolderIntent, _ work: (URL) throws -> Void) throws {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var issue: NSError?
        var result: Result<Void, Error>?
        func visit(_ actual: URL) {
            result = Result { try work(actual) }
        }
        switch intent {
        case .metadata, .contents:
            let options: NSFileCoordinator.ReadingOptions = intent == .metadata
                ? .immediatelyAvailableMetadataOnly : .withoutChanges
            coordinator.coordinate(readingItemAt: url, options: options, error: &issue, byAccessor: visit)
        case .delete:
            coordinator.coordinate(writingItemAt: url, options: .forDeleting, error: &issue, byAccessor: visit)
        }
        guard issue == nil, let result else { throw FolderFailure.coordination }
        try result.get()
    }

    func metadata(_ url: URL, node: FolderNode) throws -> FolderMetadata {
        var current = url
        current.removeAllCachedResourceValues()
        let values = try current.resourceValues(forKeys: [
            .fileResourceIdentifierKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
            .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemHasUnresolvedConflictsKey
        ])
        let bytes = values.fileSize.flatMap { UInt64(exactly: $0) }
        if node.dataless || values.ubiquitousItemDownloadingStatus == .notDownloaded {
            return FolderMetadata(location: .placeholder, bytes: bytes)
        }
        guard let ubiquitous = values.isUbiquitousItem, values.isRegularFile == true,
              values.isSymbolicLink == false, let identifier = values.fileResourceIdentifier,
              values.ubiquitousItemHasUnresolvedConflicts != true, bytes == node.bytes,
              !ubiquitous || values.ubiquitousItemDownloadingStatus == .current else {
            return FolderMetadata(location: .uncertain, bytes: bytes)
        }
        if let previous = identifiers[node.identity], !previous.isEqual(identifier) { throw FolderFailure.changed }
        identifiers[node.identity] = identifier
        return FolderMetadata(location: ubiquitous ? .iCloud : .local, bytes: bytes)
    }

    func hash(_ read: ((Data) -> Void) throws -> UInt64) throws -> (UInt64, Data) {
        var hash = SHA256()
        let count = try read { hash.update(data: $0) }
        return (count, Data(hash.finalize()))
    }
}
