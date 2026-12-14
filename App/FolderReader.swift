import CleanerCore
import Foundation

enum FolderIntent { case metadata, contents, delete }

struct FolderMetadata {
    let location: FolderFile.Location
    let bytes: UInt64?
}

protocol FolderAccessing: AnyObject {
    func resolve() throws -> (url: URL, stale: Bool)
    func remember(_ root: URL) throws
    func forget() throws
    func start(_ root: URL) -> Bool
    func stop(_ root: URL)
    func coordinate(_ url: URL, _ intent: FolderIntent, _ work: (URL) throws -> Void) throws
    func metadata(_ url: URL, node: FolderNode) throws -> FolderMetadata
    func hash(_ read: ((Data) -> Void) throws -> UInt64) throws -> (UInt64, Data)
}

/// 同步协调回调仅在后台 actor 内运行。作用域涵盖遍历、流式读取、预检和写入的整个调用栈。
struct FolderReader {
    let access: any FolderAccessing

    func withScope<T>(picked: URL?, _ work: (URL) throws -> T) throws -> T {
        let root: URL
        if let picked {
            try access.forget()
            root = picked
        } else {
            let bookmark: (url: URL, stale: Bool)
            do { bookmark = try access.resolve() }
            catch { throw FolderFailure.permission }
            guard !bookmark.stale else { throw FolderFailure.permission }
            root = bookmark.url
        }
        guard access.start(root) else { throw FolderFailure.permission }
        defer { access.stop(root) }
        try Task.checkCancellation()
        _ = try raw(root)
        if picked != nil { try access.remember(root) }
        return try work(root)
    }

    private func raw(_ url: URL) throws -> String {
        guard url.isFileURL, (url.host(percentEncoded: false) ?? "").isEmpty,
              url.query(percentEncoded: false) == nil, url.fragment(percentEncoded: false) == nil,
              !url.path(percentEncoded: true).lowercased().contains("%2f")
        else { throw FolderFailure.unsafePath }
        let path = url.path(percentEncoded: false)
        _ = try FolderPath.components(path)
        return path
    }

    private func resolved(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private func directory(_ root: URL, revision: UUID, actual: URL,
                           components: [String]) throws -> (FolderScope, FolderDescriptor) {
        let base = try raw(root)
        let path = try raw(actual)
        let relative = try FolderPath.same(path, base) ? [] : FolderPath.relative(path, to: base)
        guard components.count == relative.count,
              zip(components, relative).allSatisfy({ $0.utf8.elementsEqual($1.utf8) })
        else { throw FolderFailure.unsafePath }
        let parent = try FolderDescriptor(root: base, components: relative)
        let scope = try FolderScope(path: base, resolved: resolved(root), identity: parent.identities[0],
                                    noLinks: true, revision: revision)
        guard try FolderPath.same(path, resolved(actual)) else { throw FolderFailure.unsafePath }
        return (scope, parent)
    }

    private func inspect(_ url: URL, parent: FolderDescriptor, scope: FolderScope,
                         name: String, node: FolderNode) throws -> FolderFile {
        guard node.regular else { throw FolderFailure.changed }
        let path = try raw(url)
        let resolvedPath = resolved(url)
        guard try FolderPath.same(path, resolvedPath) else { throw FolderFailure.unsafePath }
        let info = try access.metadata(url, node: node)
        guard try parent.node(name) == node else { throw FolderFailure.changed }
        return try FolderFile(scope: scope, path: path, resolved: resolvedPath, parents: parent.identities,
                              regularNonLink: node.regular, identity: node.identity, version: node.version,
                              bytes: info.bytes, modified: node.modified, location: info.location)
    }

    private func checked(_ actual: URL, root: URL, target: FolderFile) throws
        -> (parent: FolderDescriptor, name: String, node: FolderNode, file: FolderFile) {
        let path = try raw(actual)
        guard path.utf8.elementsEqual(target.path.utf8) else { throw FolderFailure.changed }
        let parts = try FolderPath.relative(path, to: raw(root))
        guard let name = parts.last else { throw FolderFailure.unsafePath }
        let (scope, parent) = try directory(root, revision: target.scope.revision,
                                            actual: actual.deletingLastPathComponent(),
                                            components: Array(parts.dropLast()))
        let node = try parent.node(name)
        let current = try inspect(actual, parent: parent, scope: scope, name: name, node: node)
        try target.verify(current)
        // 元数据查询或提供方回调可能耗时。再次从根打开父目录，防止旧描述符已被移出作用域。
        let bound = try FolderDescriptor(root: scope.path, components: Array(parts.dropLast()))
        guard bound.identities == parent.identities else { throw FolderFailure.changed }
        return (bound, name, node, current)
    }

    func scan(root: URL, revision: UUID, expecting expected: FolderScope? = nil) throws -> FolderCatalog {
        if let expected {
            guard try FolderPath.same(raw(root), expected.path) else { throw FolderFailure.changed }
        }
        var queue: [(URL, [String])] = [(root, [])]
        var scope = expected
        var files: [FolderFile] = []
        var visited = Set<String>()
        while let (url, components) = queue.popLast() {
            try Task.checkCancellation()
            try access.coordinate(url, .metadata) { actual in
                let (current, parent) = try directory(root, revision: revision, actual: actual, components: components)
                guard scope == nil || current == scope, let last = parent.identities.last,
                      visited.insert(last).inserted else { throw FolderFailure.changed }
                scope = current
                for name in try parent.names() {
                    try Task.checkCancellation()
                    let node = try parent.node(name)
                    let child = actual.appendingPathComponent(name, isDirectory: node.directory)
                    if node.directory && !node.dataless {
                        queue.append((child, components + [name]))
                    } else if node.regular {
                        files.append(try inspect(child, parent: parent, scope: current, name: name, node: node))
                    }
                }
            }
        }
        guard let scope, !visited.isEmpty else { throw FolderFailure.coordination }

        var digests: [FolderDigest] = []
        for file in FolderCatalog.requiringHash(files) {
            try Task.checkCancellation()
            let url = URL(fileURLWithPath: file.path, isDirectory: false)
            // 候选可能已被逐出本机。先只协调元数据，无法证实本地可读则不申请内容读取。
            try access.coordinate(url, .metadata) { _ = try checked($0, root: root, target: file) }
            try access.coordinate(url, .contents) { actual in
                let (parent, name, node, before) = try checked(actual, root: root, target: file)
                let (count, digest) = try access.hash { try parent.stream(name, expected: node, consume: $0) }
                let after = try checked(actual, root: root, target: file).file
                digests.append(try FolderDigest(before: before, after: after, bytesRead: count, sha256: digest))
            }
        }
        return try FolderCatalog(scope: scope, files: files, digests: digests)
    }

    func delete(_ target: FolderFile, root: URL) throws -> FolderBatch.Receipt {
        var deleted = false
        do {
            try access.coordinate(URL(fileURLWithPath: target.path, isDirectory: false), .delete) { actual in
                guard !deleted else { throw FolderFailure.coordination }
                guard !Task.isCancelled else { throw FolderFailure.cancelled }
                let (parent, name, node, _) = try checked(actual, root: root, target: target)
                try parent.unlink(name, expected: node)
                deleted = true
            }
            guard deleted else { throw FolderFailure.coordination }
            return .deleted
        } catch {
            if deleted { return .deletedThenCoordinationFailed }
            throw error
        }
    }
}
