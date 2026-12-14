import CleanerCore
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

private func issue() -> FolderFailure {
    errno == EACCES || errno == EPERM ? .permission : .changed
}

private func openChild(_ parent: Int32, _ name: String, _ flags: Int32) -> Int32 {
    #if os(iOS)
    return CleanerOpenChild(parent, name, flags)
    #else
    return openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | flags)
    #endif
}

struct FolderNode: Equatable {
    let identity: String
    let version: String
    let bytes: UInt64?
    let modified: Date
    let directory: Bool
    let regular: Bool
    let dataless: Bool

    init(_ info: stat) {
        #if canImport(Darwin)
        let time = info.st_mtimespec
        let change = info.st_ctimespec
        let birth = info.st_birthtimespec
        dataless = info.st_flags & UInt32(SF_DATALESS) != 0
        let generation = "\(birth.tv_sec).\(birth.tv_nsec).\(info.st_gen)"
        #else
        let time = info.st_mtim
        let change = info.st_ctim
        dataless = false
        let generation = ""
        #endif
        identity = "\(info.st_dev):\(info.st_ino):\(generation)"
        version = "\(time.tv_sec).\(time.tv_nsec):\(change.tv_sec).\(change.tv_nsec)"
        bytes = UInt64(exactly: info.st_size)
        modified = Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
        let type = info.st_mode & mode_t(S_IFMT)
        directory = type == mode_t(S_IFDIR) && info.st_ino != 0
        regular = type == mode_t(S_IFREG) && info.st_nlink == 1 && info.st_ino != 0
    }

    static func read(_ fd: Int32) throws -> Self {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw issue() }
        return Self(info)
    }
}

/// 从授权根重新打开，逐层绑定描述符。绝不把候选绝对路径交给递归枚举或删除 API。
final class FolderDescriptor {
    private let fd: Int32
    let identities: [String]

    init(root: String, components: [String]) throws {
        _ = try FolderPath.components(root)
        #if canImport(Darwin)
        var opened = open(root, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        #else
        guard try FolderPath.same(root, URL(fileURLWithPath: root).resolvingSymlinksInPath().path)
        else { throw FolderFailure.unsafePath }
        var opened = open(root, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        #endif
        guard opened >= 0 else { throw issue() }
        do {
            let base = try FolderNode.read(opened)
            guard base.directory, !base.dataless else { throw FolderFailure.unsafePath }
            var chain = [base.identity]
            for name in components {
                guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.utf8.contains(0)
                else { throw FolderFailure.unsafePath }
                let next = openChild(opened, name, O_DIRECTORY)
                guard next >= 0 else { throw issue() }
                close(opened)
                opened = next
                let nextNode = try FolderNode.read(opened)
                guard nextNode.directory, !nextNode.dataless else { throw FolderFailure.unsafePath }
                chain.append(nextNode.identity)
            }
            identities = chain
            fd = opened
        } catch {
            close(opened)
            throw error
        }
    }

    deinit { close(fd) }

    func names() throws -> [String] {
        let copy = dup(fd)
        guard copy >= 0 else { throw issue() }
        guard let directory = fdopendir(copy) else {
            close(copy)
            throw issue()
        }
        defer { closedir(directory) }
        var result: [String] = []
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(directory) else {
                guard errno == 0 else { throw issue() }
                return result
            }
            let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                String(bytes: $0.prefix { $0 != 0 }, encoding: .utf8)
            }
            if let name, !name.isEmpty, !name.hasPrefix("."), !name.contains("/") {
                result.append(name)
            }
        }
    }

    func node(_ name: String) throws -> FolderNode {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.utf8.contains(0)
        else { throw FolderFailure.unsafePath }
        var info = stat()
        guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw issue() }
        return FolderNode(info)
    }

    func createBackup(_ data: Data, named name: String) throws {
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.utf8.contains(0)
        else { throw FolderFailure.unsafePath }
        #if os(iOS)
        let file = CleanerCreateBackup(fd, name)
        #else
        let file = openat(fd, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        #endif
        guard file >= 0 else { throw issue() }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
    }

    func stream(_ name: String, expected: FolderNode, consume: (Data) -> Void) throws -> UInt64 {
        guard expected.regular, !expected.dataless, try node(name) == expected else { throw FolderFailure.changed }
        let file = openChild(fd, name, 0)
        guard file >= 0 else { throw issue() }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { try? handle.close() }
        guard try FolderNode.read(file) == expected else { throw FolderFailure.changed }
        var read: UInt64 = 0
        while true {
            try Task.checkCancellation()
            #if canImport(Darwin)
            let data = try autoreleasepool { try handle.read(upToCount: 256 * 1024) }
            #else
            let data = try handle.read(upToCount: 256 * 1024)
            #endif
            guard let chunk = data, !chunk.isEmpty else { break }
            read += UInt64(chunk.count)
            guard let size = expected.bytes, read <= size else { throw FolderFailure.changed }
            consume(chunk)
        }
        guard try FolderNode.read(file) == expected else { throw FolderFailure.changed }
        return read
    }

    func unlink(_ name: String, expected: FolderNode) throws {
        guard expected.regular, !expected.dataless, try node(name) == expected else { throw FolderFailure.changed }
        guard !Task.isCancelled else { throw FolderFailure.cancelled }
        // 固定父目录，只传单个名字，不跟随末级链接。flags = 0 时内核不能删除目录。
        guard unlinkat(fd, name, 0) == 0 else { throw issue() }
    }
}
