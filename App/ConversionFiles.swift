import CleanerCore
import Foundation

/// GEN-05。日志从不保存照片内容、位置、文件路径。重启只报告，不据此发起图库操作。
struct ConversionLog: Codable, Equatable {
    enum Stage: String, Codable { case exporting, writing, saved, removing, moved }
    let id: UUID
    let original: String
    let live: Bool
    var stage = Stage.exporting
    var copy: String?

    var notice: String {
        switch stage {
        case .exporting: return (live ? "静态图导出" : "压缩") + "没有完成，原件还在。"
        case .writing: return "上次写入回执未知，副本可能已在相册，未删除原件。请到系统「照片」核对。"
        case .saved: return "副本已在相册，原件还在。请到系统「照片」核对副本。"
        case .removing: return "副本已在相册，移入原件的回执未知。请核对系统「照片」和「最近删除」。"
        case .moved: return "原件已移入「最近删除」，请核对本机空间记录。" + PhotoNotice.destination
        }
    }
}

/// 每个进程只做一次启动清扫。运行中只能删除本操作 UUID 对应的普通文件。
@MainActor
final class ConversionFiles {
    static let shared = ConversionFiles()
    private let manager = FileManager.default
    private let support: URL?
    private let temp: URL
    private var started = false
    private var owner: UUID?

    init(support: URL? = nil, temporary: URL = FileManager.default.temporaryDirectory) {
        self.support = support
        temp = temporary.appendingPathComponent("iPhoneCleaner-Conversion", isDirectory: true)
    }

    private func journal() throws -> URL {
        let base = try support ?? manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: false)
        return base.appendingPathComponent("SpaceMeasurements/conversion.json")
    }

    private func load() throws -> ConversionLog? {
        do { return try JSONDecoder().decode(ConversionLog.self, from: Data(contentsOf: journal())) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    private func requireDirectory(_ folder: URL) throws {
        let attributes = try manager.attributesOfItem(atPath: folder.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory
        else { throw CocoaError(.fileReadNoPermission) }
    }

    private func remove(_ url: URL) throws {
        do {
            try requireDirectory(temp)
            let attributes = try manager.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular
            else { throw CocoaError(.fileWriteNoPermission) }
            try manager.removeItem(at: url)
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {}
    }

    func recover() -> String? {
        guard !started else { return nil }
        started = true
        var messages: [String] = []
        do {
            if let log = try load() { messages.append(log.notice + "不会自动重试。") }
        } catch {
            messages.append("上次转换日志无法读取，结果未知。请先到系统「照片」核对。")
        }
        do {
            try requireDirectory(temp)
            for url in try manager.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil)
                where ["jpg", "mov"].contains(url.pathExtension) &&
                UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil {
                do { try remove(url) }
                catch { messages.append("临时文件清理失败：" + error.localizedDescription) }
            }
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
        } catch { messages.append("临时文件清理失败：" + error.localizedDescription) }
        return messages.isEmpty ? nil : messages.joined(separator: "\n")
    }

    func acknowledge() throws {
        guard owner == nil else { throw SpaceHistory.Failure.alreadyStarted }
        do {
            let url = try journal()
            let attributes = try manager.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular
            else { throw CocoaError(.fileWriteNoPermission) }
            try manager.removeItem(at: url)
        }
        catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile {}
    }

    private func file(_ log: ConversionLog) -> URL {
        temp.appendingPathComponent(log.id.uuidString).appendingPathExtension(log.live ? "jpg" : "mov")
    }

    func begin(_ log: ConversionLog) throws -> URL {
        guard started, owner == nil, try load() == nil else { throw SpaceHistory.Failure.alreadyStarted }
        try manager.createDirectory(at: temp, withIntermediateDirectories: true)
        try requireDirectory(temp)
        let url = file(log)
        guard !manager.fileExists(atPath: url.path) else { throw CocoaError(.fileWriteFileExists) }
        var folder = try journal().deletingLastPathComponent()
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        try requireDirectory(folder)
        #if os(iOS)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        #endif
        owner = log.id
        try save(log)
        return url
    }

    func save(_ log: ConversionLog) throws {
        guard owner == log.id else { throw SpaceHistory.Failure.staleMeasurement }
        try JSONEncoder().encode(log).write(to: journal(), options: .atomic)
        guard try load() == log else { throw HistoryProblem.unreadable }
    }

    func finish(_ log: ConversionLog) -> (ConversionReview.Cleanup, String) {
        guard owner == log.id else { return (.complete, "") }
        defer { owner = nil }
        let cleanup: ConversionReview.Cleanup
        do { try remove(file(log)); cleanup = .complete }
        catch { cleanup = .failed(reason: error.localizedDescription) }
        do {
            if try load()?.id == log.id { try manager.removeItem(at: journal()) }
            return (cleanup, "")
        } catch {
            return (cleanup, "转换日志未能清除，重启时请核对系统「照片」。")
        }
    }
}
