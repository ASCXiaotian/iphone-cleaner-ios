import Foundation

/// 只判定调用方传入的单条陌生号码新短信。不依赖扩展、通讯录、共享容器或网络。
public struct MessageFilter: Sendable {
    public enum Reason: Hashable, Sendable {
        case blockedSender, customKeyword, highRisk, gambling, marketing
    }

    /// 只返回分类原因，不回传发件人、正文或命中的私有关键词。
    public enum Decision: Equatable, Sendable {
        case allow
        case junk(Reason)
    }

    private let allowed: Set<String>
    private let blocked: Set<String>
    private let keywords: Set<String>
    private let enabledPresets: Set<Reason>

    public init(allowedSenders: [String] = [], blockedSenders: [String] = [], keywords: [String] = [],
                enabledPresets: Set<Reason> = [.highRisk, .gambling, .marketing]) {
        self.enabledPresets = enabledPresets
        allowed = Set(allowedSenders.compactMap(Self.senderKey))
        blocked = Set(blockedSenders.compactMap(Self.senderKey))
        self.keywords = Set(keywords.compactMap(Self.keywordKey))
    }

    static func keywordKey(_ raw: String) -> String? {
        let word = normalize(raw)
        return word.unicodeScalars.contains {
            let p = $0.properties
            return !p.isWhitespace && !p.isDefaultIgnorableCodePoint && p.generalCategory != .control
        } ? word : nil
    }

    /// 白名单优先于黑名单，显式规则优先于预设。缺少发件人时仅检查正文，缺少正文时仅检查名单。
    public func classifyIncomingUnknown(sender: String?, body: String?) -> Decision {
        if let sender, let key = Self.senderKey(sender) {
            if allowed.contains(key) { return .allow }
            if blocked.contains(key) { return .junk(.blockedSender) }
        }
        let text = Self.normalize(body ?? "")
        guard !text.isEmpty else { return .allow }
        if keywords.contains(where: { Self.matches($0, in: text) }) { return .junk(.customKeyword) }

        // 预设只匹配具体短语。反诈提醒可能引用原话，不用“验证码”“银行”等普通词判垃圾。
        if Self.warnings.contains(where: { text.contains($0) }) { return .allow }
        for (reason, phrases) in Self.presets where enabledPresets.contains(reason) {
            if phrases.contains(where: { Self.matches($0, in: text) }) { return .junk(reason) }
        }
        return .allow
    }

    private static let warnings = ["反诈提醒", "反诈中心提醒", "防骗提醒", "谨防诈骗", "切勿参与", "请勿相信"]
    private static let presets: [(Reason, [String])] = [
        (.highRisk, ["刷单返利", "刷单返现", "垫付返佣", "转入安全账户", "转账至安全账户",
                     "点击链接解冻", "先交保证金", "无抵押秒放款"]),
        (.gambling, ["真人博彩", "在线博彩", "体育博彩", "澳门赌场", "线上赌场", "博彩平台", "投注送彩金", "棋牌送彩金"]),
        (.marketing, ["限时抢购", "限时秒杀", "限时优惠", "领券立减", "领取优惠券", "回复t退订", "回t退订",
                      "回复td退订", "退订回t", "退订回td", "退订回复t", "退订回复td"])
    ]

    // 统一宽度、大小写与空白，不移除标点或把分开的词拼起来。
    private static func normalize(_ raw: String) -> String {
        raw.folding(options: .widthInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .lowercased().precomposedStringWithCanonicalMapping
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // 仅完整数字号码忽略排版符，保留加号、国家码、前导零与短码。文字签名按完整名称匹配。
    static func senderKey(_ raw: String) -> String? {
        let name = normalize(raw)
        let number = name.filter { !" ()-".contains($0) }
        let digits = number.dropFirst(number.hasPrefix("+") ? 1 : 0)
        if !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }) { return number }
        return name.contains(where: \.isLetter) ? name : nil
    }

    // 逐字匹配，不执行正则。英文和数字要有词界，例如 sale 不匹配 wholesale。
    private static func matches(_ phrase: String, in text: String) -> Bool {
        func isWord(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber || c == "_") }
        var start = text.startIndex
        while let hit = text.range(of: phrase, options: .literal, range: start..<text.endIndex) {
            let left = hit.lowerBound == text.startIndex || !isWord(text[hit.lowerBound])
                || !isWord(text[text.index(before: hit.lowerBound)])
            let right = hit.upperBound == text.endIndex || !isWord(text[text.index(before: hit.upperBound)])
                || !isWord(text[hit.upperBound])
            if left && right { return true }
            start = hit.upperBound
        }
        return false
    }
}
