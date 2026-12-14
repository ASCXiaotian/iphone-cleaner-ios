import CleanerCore
import Foundation

/// 只持有本次选择的目录。每次读写单独协调，不能沿用导出前的内存副本作回读凭据。
struct BackupDirectory: Sendable {
    let url: URL

    func location(_ name: String) -> String {
        let folder = FolderPath.display(url.lastPathComponent)
        return "「文件」→「" + folder + "」→ " + name + "\n" + FolderPath.display(url.path) + "/" + name
    }

    func write(_ data: Data, named name: String) throws {
        try access(name, writing: true) { directory in
            try directory.createBackup(data, named: name)
        }
    }

    func read(_ name: String) throws -> Data {
        try access(name, writing: false) { directory in
            let info = try directory.node(name)
            guard let bytes = info.bytes, bytes > 0, bytes <= 128 * 1024 * 1024 else { throw FolderFailure.read }
            var data = Data()
            let count = try directory.stream(name, expected: info) { data.append($0) }
            guard count == bytes, try directory.node(name) == info else { throw FolderFailure.changed }
            return data
        }
    }

    private func access<T>(_ name: String, writing: Bool, work: (FolderDescriptor) throws -> T) throws -> T {
        guard url.isFileURL, !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.utf8.contains(0),
              [".vcf", ".json", ".ics"].contains(where: name.hasSuffix) else { throw FolderFailure.unsafePath }
        try Task.checkCancellation()
        #if os(iOS)
        guard url.startAccessingSecurityScopedResource() else { throw FolderFailure.permission }
        defer { url.stopAccessingSecurityScopedResource() }
        #endif
        let destination = url.appendingPathComponent(name, isDirectory: false)
        func visit(_ actual: URL) throws -> T {
            try Task.checkCancellation()
            guard try FolderPath.same(actual.path, destination.path),
                  try FolderPath.same(url.path, url.standardizedFileURL.resolvingSymlinksInPath().path)
            else { throw FolderFailure.unsafePath }
            return try work(FolderDescriptor(root: url.path, components: []))
        }
        #if os(iOS)
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var issue: NSError?
        var result: Result<T, Error>?
        func perform(_ actual: URL) { result = Result { try visit(actual) } }
        if writing {
            coordinator.coordinate(writingItemAt: destination, options: [], error: &issue, byAccessor: perform)
        } else {
            coordinator.coordinate(readingItemAt: destination, options: .withoutChanges, error: &issue, byAccessor: perform)
        }
        guard issue == nil, let result else { throw FolderFailure.coordination }
        return try result.get()
        #else
        return try visit(destination)
        #endif
    }
}
