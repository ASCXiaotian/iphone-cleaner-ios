/// 十进制单位，保留最多两位小数。整数运算也适用于 Int64.min 的绝对值。
public enum SpaceFormat {
    public static func change(_ bytes: Int64) -> String {
        let sign = bytes > 0 ? "+" : (bytes < 0 ? "−" : "")
        return sign + size(bytes.magnitude)
    }

    public static func size(_ bytes: UInt64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB", "PB", "EB"]
        var unit = 0
        var scale: UInt64 = 1
        while bytes / scale >= 1000 {
            scale *= 1000
            unit += 1
        }
        let whole = bytes / scale
        let fraction = scale == 1 ? 0 : (bytes % scale) / (scale / 100)
        var number = String(whole)
        if fraction > 0 {
            let digits = fraction % 10 == 0 ? String(fraction / 10) :
                (fraction < 10 ? "0\(fraction)" : String(fraction))
            number += "." + digits
        }
        return "\(number) \(units[unit])"
    }
}
