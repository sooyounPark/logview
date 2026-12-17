import Foundation

enum LineEnding: String, Codable {
    case lf, crlf, cr

    var label: String {
        switch self {
        case .lf: return "LF"
        case .crlf: return "CRLF"
        case .cr: return "CR"
        }
    }

    var chars: String {
        switch self {
        case .lf: return "\n"
        case .crlf: return "\r\n"
        case .cr: return "\r"
        }
    }
}

enum TextCodec {
    static let cp949 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.dosKorean.rawValue)))

    static let choices: [(name: String, enc: String.Encoding)] = [
        ("UTF-8", .utf8),
        ("한국어 (EUC-KR / CP949)", cp949),
        ("UTF-16", .utf16),
        ("UTF-16 LE", .utf16LittleEndian),
        ("일본어 (Shift_JIS)", .shiftJIS),
        ("서유럽 (Latin-1)", .isoLatin1),
    ]

    static func name(_ e: String.Encoding) -> String {
        if e == cp949 { return "EUC-KR" }
        if e == .utf8 { return "UTF-8" }
        if e == .utf16 || e == .utf16LittleEndian || e == .utf16BigEndian { return "UTF-16" }
        if e == .shiftJIS { return "Shift_JIS" }
        if e == .isoLatin1 { return "Latin-1" }
        return String.localizedName(of: e)
    }

    static let utf8BOM: [UInt8] = [0xEF, 0xBB, 0xBF]

    /// UTF-8 검사. allowTruncatedTail 이면 샘플 끝에서 잘린 글자는 봐준다.
    static func isValidUTF8(_ data: Data, allowTruncatedTail: Bool) -> Bool {
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            let p = raw.bindMemory(to: UInt8.self)
            let n = p.count
            var i = 0
            while i < n {
                let c = p[i]
                if c < 0x80 { i += 1; continue }
                var need = 0
                if c >= 0xC2 && c <= 0xDF { need = 1 }
                else if c >= 0xE0 && c <= 0xEF { need = 2 }
                else if c >= 0xF0 && c <= 0xF4 { need = 3 }
                else { return false }
                var k = 1
                while k <= need {
                    if i + k >= n { return allowTruncatedTail }
                    if p[i + k] & 0xC0 != 0x80 { return false }
                    k += 1
                }
                i += need + 1
            }
            return true
        }
    }

    /// (인코딩, BOM 있음)
    static func detect(_ data: Data, truncated: Bool) -> (String.Encoding, Bool) {
        if data.starts(with: utf8BOM) { return (.utf8, true) }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return (.utf16, true) }
        if isValidUTF8(data, allowTruncatedTail: truncated) { return (.utf8, false) }
        // UTF-16 LE without BOM: many zero bytes at odd positions
        if data.count >= 4 {
            let sample = data.prefix(4096)
            var oddZeros = 0
            for (i, b) in sample.enumerated() where i % 2 == 1 && b == 0 { oddZeros += 1 }
            if oddZeros > sample.count / 4 {
                return (.utf16LittleEndian, false)
            }
        }
        var body = data
        if truncated, let nl = data.lastIndex(of: 0x0A) { body = data.prefix(upTo: nl) }
        if String(data: body, encoding: cp949) != nil { return (cp949, false) }
        return (.isoLatin1, false)
    }

    static func looksBinary(_ sample: Data) -> Bool {
        if sample.starts(with: [0xFF, 0xFE]) || sample.starts(with: [0xFE, 0xFF]) { return false }
        let head = sample.prefix(8192)
        var zeros = 0
        for b in head where b == 0 { zeros += 1 }
        if zeros == 0 { return false }
        // UTF-16 LE text without BOM has zeros at odd offsets only
        if detect(head, truncated: true).0 == .utf16LittleEndian { return false }
        return true
    }

    static func decodeLossy(_ data: Data, _ enc: String.Encoding) -> String {
        if let s = String(data: data, encoding: enc) { return s }
        if enc == .utf8 { return String(decoding: data, as: UTF8.self) }
        // 끝에서 잘린 멀티바이트 글자
        var d = data
        for _ in 0..<3 where !d.isEmpty {
            d.removeLast()
            if let s = String(data: d, encoding: enc) { return s + "…" }
        }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    struct Decoded {
        var text: String
        var encoding: String.Encoding
        var bom: Bool
        var lineEnding: LineEnding
    }

    static func decode(_ data: Data, override: String.Encoding?) -> Decoded {
        var (enc, bom) = detect(data, truncated: false)
        if let o = override {
            enc = o
            bom = (o == .utf8 && data.starts(with: utf8BOM))
                || ((o == .utf16) && (data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])))
        }
        var body = data
        if enc == .utf8 && data.starts(with: utf8BOM) { body = data.dropFirst(3) }
        var text = decodeLossy(body, enc)
        let le = detectLineEnding(text)
        if le != .lf { text = normalize(text) }
        return Decoded(text: text, encoding: enc, bom: bom, lineEnding: le)
    }

    static func detectLineEnding(_ text: String) -> LineEnding {
        let ns = text as NSString
        let r = ns.range(of: "\r")
        if r.location == NSNotFound { return .lf }
        if r.location + 1 < ns.length && ns.character(at: r.location + 1) == 10 { return .crlf }
        return .cr
    }

    static func normalize(_ text: String) -> String {
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    static func encode(_ text: String, encoding: String.Encoding, bom: Bool, lineEnding: LineEnding) -> Data? {
        let t = lineEnding == .lf ? text : text.replacingOccurrences(of: "\n", with: lineEnding.chars)
        guard var d = t.data(using: encoding, allowLossyConversion: false) else { return nil }
        if encoding == .utf8 && bom { d.insert(contentsOf: utf8BOM, at: 0) }
        return d
    }
}
