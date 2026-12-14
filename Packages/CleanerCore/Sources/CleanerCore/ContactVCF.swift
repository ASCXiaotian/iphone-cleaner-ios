import Foundation

/// 只接受本次逐张序列化的原始字节。文件里是一次性 UID，系统 ID 与容器映射只保存在内存。
public struct ContactVCF: Sendable {
    private struct Entry: Sendable {
        let original: ContactCard
        let bytes: Data
    }

    public let data: Data
    private let entries: [String: Entry]

    public init(cards: [ContactCard], serialize: (ContactCard) throws -> Data) throws {
        try validateIDs(cards.map(\.id))
        guard !cards.isEmpty else { throw ContactMergeError.invalidBackup }
        var result = Data()
        var table: [String: Entry] = [:]
        for card in cards {
            let uid = "UID:" + UUID().uuidString
            let bytes = try Self.bind(serialize(card), uid: uid)
            guard table[uid] == nil else { throw ContactMergeError.invalidBackup }
            table[uid] = Entry(original: card, bytes: bytes)
            result.append(bytes)
        }
        data = result
        entries = table
    }

    /// 单独调用系统序列化器，一次只允许一张卡。保留物理折行，只替换身份字段。
    private static func bind(_ data: Data, uid: String) throws -> Data {
        guard let text = String(data: data, encoding: .utf8) else { throw ContactMergeError.invalidBackup }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n")
        guard lines.first == "BEGIN:VCARD", lines.last == "END:VCARD",
              lines.contains("VERSION:3.0") || lines.contains("VERSION:4.0")
        else { throw ContactMergeError.invalidBackup }
        var result = "BEGIN:VCARD\r\n"
        var skipping = false
        for line in lines.dropFirst().dropLast() {
            if !line.hasPrefix(" ") && !line.hasPrefix("\t") {
                guard !line.contains("\r"), let colon = line.firstIndex(of: ":"),
                      let field = line[..<colon].split(separator: ";").first?.split(separator: ".").last
                else { throw ContactMergeError.invalidBackup }
                let key = field.uppercased()
                guard !["BEGIN", "END", "NOTE"].contains(key) else { throw ContactMergeError.invalidBackup }
                skipping = key == "UID"
            }
            if !skipping { result += line + "\r\n" }
        }
        return Data((result + uid + "\r\nEND:VCARD\r\n").utf8)
    }

    /// 先核对每张卡与 UID 的绑定，再逐张交给系统解码。即使内容完全相同也不能互相替代。
    public func verify(_ stored: Data, decode: (Data, String, String) throws -> ContactCard) throws -> [ContactCard] {
        guard stored.count == data.count, let text = String(data: stored, encoding: .utf8)
        else { throw ContactMergeError.invalidBackup }
        let end = "\r\nEND:VCARD\r\n"
        let blocks = text.components(separatedBy: end)
        guard blocks.count == entries.count + 1, blocks.last == "" else { throw ContactMergeError.invalidBackup }
        var remaining = entries
        var result: [ContactCard] = []
        for block in blocks.dropLast() {
            guard let uid = block.components(separatedBy: "\r\n").last,
                  let entry = remaining.removeValue(forKey: uid) else { throw ContactMergeError.invalidBackup }
            let bytes = Data((block + end).utf8)
            guard bytes == entry.bytes else { throw ContactMergeError.invalidBackup }
            let card = try decode(bytes, entry.original.id, entry.original.containerID)
            guard card == entry.original else { throw ContactMergeError.invalidBackup }
            result.append(card)
        }
        return result
    }
}
