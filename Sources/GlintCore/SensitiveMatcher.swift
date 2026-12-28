import Foundation

/// Finds things that shouldn't end up in a shared screenshot.
///
/// Numbers with a checksum (IBAN, card) are validated, so an order number or a
/// timestamp that happens to look similar doesn't get blurred.
public enum SensitiveMatcher {
    public enum Kind: String, CaseIterable, Sendable {
        case email, phone, iban, card, apiKey, jwt, ipAddress, custom

        public var title: String {
            switch self {
            case .email: "Email addresses"
            case .phone: "Phone numbers"
            case .iban: "Bank account numbers (IBAN)"
            case .card: "Credit card numbers"
            case .apiKey: "Passwords and secret keys"
            case .jwt: "Login tokens"
            case .ipAddress: "Internet addresses (IP)"
            case .custom: "Your own words"
            }
        }
    }

    public struct Match: Equatable, Sendable {
        public let kind: Kind
        public let range: Range<String.Index>
    }

    private static let patterns: [(Kind, NSRegularExpression)] = ([
        (.jwt, #"eyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}"#),
        (.apiKey, #"\b(?:sk-(?:proj-|ant-)?[A-Za-z0-9_-]{20,}|[sr]k_(?:live|test)_[A-Za-z0-9]{16,}|pk_live_[A-Za-z0-9]{16,}|gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{40,}|AKIA[0-9A-Z]{16}|xox[abprs]-[A-Za-z0-9-]{10,}|AIza[0-9A-Za-z_-]{35}|sbp_[a-f0-9]{40}|sb_secret_[A-Za-z0-9_-]{20,}|glpat-[A-Za-z0-9_-]{20,}|re_[A-Za-z0-9]{8,}_[A-Za-z0-9]{16,})"#),
        (.apiKey, #"(?i)\bbearer\s+(?=\S*\d)(\S{8,})"#),
        // A labelled secret: only the value (group 1) is covered, the label stays readable.
        // Names run together in code (dbPassword, PGPASSWORD, SECRET_KEY_BASE), a passphrase has
        // spaces, and text recognition reads the colon after a quoted label as a dot.
        (.apiKey, #"(?i)(?:password|passwd|passphrase|passcode|pwd|wachtwoord)(?:_[A-Z]+)*(?:["']\s*[.;:=]|\s*[:=])\s*("[^"]+"|'[^']+'|\S.{2,}\S)"#),
        // "Token: expired" and "Secret: optional" are ordinary UI text, so these need a digit.
        (.apiKey, #"(?i)(?:secret|token|(?:ap[il1]|access|secret|private)[ _-]?key)(?:_[A-Z]+)*(?:["']\s*[.;:=]|\s*[:=])\s*(?=\S*\d)("[^"\s]{8,}"|'[^'\s]{8,}'|\S{8,})"#),
        // Label and value read as one line, without a colon: "Password   Xk9mQ2zT7".
        (.apiKey, #"(?i)^(?:[\p{L}-]+ ){0,2}(?:password|passphrase|passcode|wachtwoord)\s+(?=\S*\d)(\S{4,})$"#),
        (.apiKey, #"(?i)^(?:[\p{L}-]+ ){0,2}(?:secret|token|(?:ap[il1]|access|secret|private)[ _-]?key)\s+(?=\S*\d)(\S{8,})$"#),
        (.email, #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#),
        (.iban, #"\b[A-Z]{2}\d{2}(?: ?[A-Z0-9]{4}){2,7}(?: ?[A-Z0-9]{1,3})?\b"#),
        (.card, #"\b\d(?:[ -]?\d){12,18}\b"#),
        (.phone, #"(?:\+|\b00|\b0)\d(?:[ ./-]?\(?\d\)?){7,13}\b"#),
        (.ipAddress, #"\b(?:25[0-5]|2[0-4]\d|1?\d?\d)(?:\.(?:25[0-5]|2[0-4]\d|1?\d?\d)){3}\b"#),
    ] as [(Kind, String)]).map { ($0.0, try! NSRegularExpression(pattern: $0.1)) }

    /// The matches of one pattern. IBANs and card numbers are checked and trimmed one by one:
    /// their patterns also swallow what follows on the line ("… 7034 BIC", "… 1111 12/27"),
    /// and the checksum of that longer string says nothing about the number at its start.
    private static func ranges(_ kind: Kind, _ regex: NSRegularExpression, in text: String) -> [Range<String.Index>] {
        guard kind == .iban || kind == .card else {
            return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
                Range($0.range(at: $0.numberOfRanges > 1 ? 1 : 0), in: text)
            }
        }
        var found: [Range<String.Index>] = []
        var start = text.startIndex
        // Transparent bounds: `\b` has to see the character before `start`.
        while start < text.endIndex,
              let result = regex.firstMatch(in: text, options: .withTransparentBounds, range: NSRange(start..., in: text)),
              let candidate = Range(result.range, in: text) {
            if let range = kind == .iban ? iban(in: candidate, of: text) : card(in: candidate, of: text) {
                found.append(range)
                start = range.upperBound
            } else {
                start = text.index(after: candidate.lowerBound)
            }
        }
        return found
    }

    /// The IBAN at the start of `candidate`: as long as its country says, then checksummed.
    private static func iban(in candidate: Range<String.Index>, of text: String) -> Range<String.Index>? {
        guard let length = ibanLengths[String(text[candidate].prefix(2))] else {
            return ibanChecksumValid(String(text[candidate])) ? candidate : nil  // a country not in the table yet
        }
        guard let range = prefix(of: candidate, in: text, count: length, where: { $0 != " " }),
              ibanChecksumValid(String(text[range])) else { return nil }
        return range
    }

    /// The card number at the start of `candidate`: all of it when that passes Luhn, else the
    /// part a known card brand would have. One in ten random numbers passes Luhn, so a part
    /// also needs the brand's first digits and length.
    private static func card(in candidate: Range<String.Index>, of text: String) -> Range<String.Index>? {
        let digits = text[candidate].filter(\.isNumber)
        if luhnValid(digits) { return candidate }
        for length in cardLengths(digits) where length < digits.count {
            if let range = prefix(of: candidate, in: text, count: length, where: \.isNumber),
               luhnValid(text[range].filter(\.isNumber)) { return range }
        }
        return nil
    }

    /// The first `count` characters that pass `counts`, or nil when there are fewer or when
    /// the number runs on past them without a break.
    private static func prefix(of range: Range<String.Index>, in text: String, count: Int,
                               where counts: (Character) -> Bool) -> Range<String.Index>? {
        var seen = 0
        for i in text[range].indices where counts(text[i]) {
            seen += 1
            guard seen == count else { continue }
            let end = text.index(after: i)
            if end < text.endIndex, text[end].isLetter || text[end].isNumber { return nil }
            return range.lowerBound..<end
        }
        return nil
    }

    /// Possible lengths for a card number starting like `digits`, longest first.
    static func cardLengths(_ digits: String) -> [Int] {
        guard digits.count >= 4, let four = Int(digits.prefix(4)) else { return [] }
        switch four {
        case 4000...4999: return [19, 16, 13]                            // Visa
        case 5100...5599, 2221...2720: return [16]                       // Mastercard
        case 3400...3499, 3700...3799: return [15]                       // American Express
        case 3000...3059, 3600...3699, 3800...3999: return [16, 14]      // Diners Club
        case 3528...3589: return [16]                                    // JCB
        case 5000...5099, 5600...6999: return [19, 18, 17, 16]           // Maestro, Discover, UnionPay
        default: return []
        }
    }

    /// Lengths from the SWIFT IBAN registry.
    static let ibanLengths: [String: Int] = [
        "AD": 24, "AE": 23, "AL": 28, "AT": 20, "AZ": 28, "BA": 20, "BE": 16, "BG": 22, "BH": 22, "BI": 27,
        "BR": 29, "BY": 28, "CH": 21, "CR": 22, "CY": 28, "CZ": 24, "DE": 22, "DJ": 27, "DK": 18, "DO": 28,
        "EE": 20, "EG": 29, "ES": 24, "FI": 18, "FK": 18, "FO": 18, "FR": 27, "GB": 22, "GE": 22, "GI": 23,
        "GL": 18, "GR": 27, "GT": 28, "HN": 28, "HR": 21, "HU": 28, "IE": 22, "IL": 23, "IQ": 23, "IS": 26, "IT": 27,
        "JO": 30, "KW": 30, "KZ": 20, "LB": 28, "LC": 32, "LI": 21, "LT": 20, "LU": 20, "LV": 21, "LY": 25,
        "MC": 27, "MD": 24, "ME": 22, "MK": 19, "MN": 20, "MR": 27, "MT": 31, "MU": 30, "NI": 28, "NL": 18,
        "NO": 15, "OM": 23, "PK": 24, "PL": 28, "PS": 29, "PT": 25, "QA": 29, "RO": 24, "RS": 22, "RU": 33,
        "SA": 24, "SC": 31, "SD": 18, "SE": 24, "SI": 19, "SK": 24, "SM": 27, "SO": 23, "ST": 25, "SV": 28,
        "TL": 23, "TN": 24, "TR": 26, "UA": 29, "VA": 22, "VG": 24, "XK": 20, "YE": 30,
    ]

    /// - Parameter customTerms: extra things to hide — names, customer IDs, project codes.
    ///   Plain terms match case-insensitively; `/…/` is a regular expression.
    public static func matches(in text: String, kinds: Set<Kind> = Set(Kind.allCases), customTerms: [String] = []) -> [Match] {
        var found: [Match] = []
        let custom = kinds.contains(.custom) ? customTerms.compactMap(customPattern).map { (Kind.custom, $0) } : []
        for (kind, regex) in custom + patterns where kinds.contains(kind) {
            for range in ranges(kind, regex, in: text) {
                guard !range.isEmpty, isValid(kind, String(text[range])) else { continue }
                // Earlier (more specific) patterns win: a card number inside an IBAN,
                // or digits inside an API key, aren't reported twice. A match that sticks out
                // is merged, never dropped: "acme" as your own word must not leave the rest
                // of jan@acme.com readable.
                let overlapping = found.filter { $0.range.overlaps(range) }
                if overlapping.contains(where: { $0.range.lowerBound <= range.lowerBound && $0.range.upperBound >= range.upperBound }) { continue }
                let merged = overlapping.reduce(range) {
                    min($0.lowerBound, $1.range.lowerBound)..<max($0.upperBound, $1.range.upperBound)
                }
                found.removeAll { $0.range.overlaps(range) }
                found.append(Match(kind: kind, range: merged))
            }
        }
        return found.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private static let passwordLabel = try! NSRegularExpression(
        pattern: #"(?i)^(?:[\p{L}-]+ ){0,2}(?:password|passphrase|passcode|wachtwoord)\s*:?$"#)
    private static let keyLabel = try! NSRegularExpression(
        pattern: #"(?i)^(?:[\p{L}-]+ ){0,2}(?:secret|token|(?:api|access|secret|private)[ _-]?key)\s*:?$"#)

    private static func fits(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// A line that is only a label: "Password", "Secret API key:".
    static func isSecretLabel(_ text: String) -> Bool { fits(passwordLabel, text) || fits(keyLabel, text) }

    /// Whether `value`, found next to `label`, looks like the secret and not like a button or
    /// the next column's header ("Password   Change", "Token   Created").
    static func isSecret(_ value: String, labelled label: String) -> Bool {
        if fits(passwordLabel, label) {
            if label.hasSuffix(":") { return value.count >= 4 }
            return value.count >= 4 && !value.contains(" ") && value.contains { !$0.isLetter }
        }
        return value.count >= 8 && !value.contains(" ") && value.contains(where: \.isNumber)
    }

    static func customPattern(_ term: String) -> NSRegularExpression? {
        let t = term.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        if t.count > 2, t.hasPrefix("/"), t.hasSuffix("/") {
            return try? NSRegularExpression(pattern: String(t.dropFirst().dropLast()))
        }
        return try? NSRegularExpression(pattern: NSRegularExpression.escapedPattern(for: t), options: .caseInsensitive)
    }

    static func isValid(_ kind: Kind, _ value: String) -> Bool {
        let digits = value.filter(\.isNumber)
        switch kind {
        case .iban: return ibanChecksumValid(value)
        case .card: return (13...19).contains(digits.count) && luhnValid(digits)
        case .phone: return (9...15).contains(digits.count)
        default: return true
        }
    }

    /// ISO 13616: move the first four characters to the end, letters to numbers, mod 97 == 1.
    static func ibanChecksumValid(_ value: String) -> Bool {
        let compact = value.replacingOccurrences(of: " ", with: "").uppercased()
        guard compact.count >= 15, compact.count <= 34 else { return false }
        let rearranged = compact.dropFirst(4) + compact.prefix(4)
        var remainder = 0
        for ch in rearranged {
            guard let v = ch.isNumber ? ch.wholeNumberValue : ch.isLetter ? Int(ch.asciiValue ?? 0) - 55 : nil else { return false }
            for d in String(v) { remainder = (remainder * 10 + d.wholeNumberValue!) % 97 }
        }
        return remainder == 1
    }

    static func luhnValid(_ digits: String) -> Bool {
        var sum = 0
        for (i, ch) in digits.reversed().enumerated() {
            guard var d = ch.wholeNumberValue else { return false }
            if i % 2 == 1 { d *= 2; if d > 9 { d -= 9 } }
            sum += d
        }
        return sum % 10 == 0
    }
}
