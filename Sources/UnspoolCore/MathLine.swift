import Foundation

/// Apple Notes' Math Results: "120*3=" → "360". Finds the sum just before an "=" and works it out.
/// Plain arithmetic only: + − × ÷ (or * / x), ^, %, parentheses, decimals and 1,200-style numbers.
public enum MathLine {
    /// The answer for the text right before an "=" the caret just typed, or nil if it isn't a sum
    /// (it needs at least one operation, so a date like "2026=" or "a = b" shows nothing).
    public static func answer(before text: String) -> String? {
        let allowed = Set("0123456789.,+-−*/×÷x^%() \t")
        var tail = ""
        for ch in text.reversed() {
            guard allowed.contains(ch) else { break }
            tail.insert(ch, at: tail.startIndex)
        }
        var expr = tail.trimmingCharacters(in: .whitespaces)
        // Don't start halfway through a word like "box 3" or "max(": only real operators lead.
        while let f = expr.first, "x".contains(f) { expr.removeFirst() }
        expr = expr.trimmingCharacters(in: .whitespaces)
        guard !expr.isEmpty, expr.first!.isNumber || expr.first == "(" || expr.first == "-" || expr.first == "−" else { return nil }
        var p = Parser(expr)
        guard let value = p.parse(), p.operations > 0, value.isFinite else { return nil }
        return format(value, grouped: expr.contains(","))
    }

    static func format(_ v: Double, grouped: Bool) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = grouped
        f.maximumFractionDigits = abs(v) < 1 ? 8 : 6
        f.minimumFractionDigits = 0
        return f.string(from: NSNumber(value: v)) ?? String(v)
    }

    struct Parser {
        let chars: [Character]
        var i = 0
        var operations = 0

        init(_ s: String) {
            chars = Array(s.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\t", with: ""))
        }

        mutating func parse() -> Double? {
            guard let v = sum(), i == chars.count else { return nil }
            return v
        }

        private var peek: Character? { i < chars.count ? chars[i] : nil }

        private mutating func sum() -> Double? {
            guard var v = product() else { return nil }
            while let c = peek, "+-−".contains(c) {
                i += 1
                guard let r = product() else { return nil }
                v = c == "+" ? v + r : v - r
                operations += 1
            }
            return v
        }

        private mutating func product() -> Double? {
            guard var v = power() else { return nil }
            while let c = peek, "*/×÷x".contains(c) {
                i += 1
                guard let r = power() else { return nil }
                if c == "/" || c == "÷" { guard r != 0 else { return nil }; v /= r } else { v *= r }
                operations += 1
            }
            return v
        }

        private mutating func power() -> Double? {
            guard let base = unary() else { return nil }
            if peek == "^" {
                i += 1
                guard let e = power() else { return nil }
                operations += 1
                return pow(base, e)
            }
            return base
        }

        private mutating func unary() -> Double? {
            if let c = peek, c == "-" || c == "−" {
                i += 1
                return unary().map { -$0 }
            }
            return percent()
        }

        private mutating func percent() -> Double? {
            guard var v = atom() else { return nil }
            while peek == "%" { i += 1; v /= 100; operations += 1 }
            return v
        }

        private mutating func atom() -> Double? {
            if peek == "(" {
                i += 1
                guard let v = sum(), peek == ")" else { return nil }
                i += 1
                return v
            }
            var digits = ""
            while let c = peek, c.isNumber || c == "." || c == "," {
                if c != "," { digits.append(c) }
                i += 1
            }
            return Double(digits)
        }
    }
}
