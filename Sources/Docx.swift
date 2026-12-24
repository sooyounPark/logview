import AppKit

/// Word(docx) 글자만 고치기.
/// 파일 구조(표·그림·머리글·번호 매기기·스타일)는 그대로 두고 word/document.xml 안 문단 글자만 바꾼다.
/// macOS 기본 docx 저장(NSAttributedString)은 표·그림·머리글을 지워 버려서 쓰지 않는다.
enum DocxError: LocalizedError {
    case unreadable(String)
    case locked
    var errorDescription: String? {
        switch self {
        case .unreadable(let s): return "Word 문서를 읽지 못했습니다: \(s)"
        case .locked: return "그림·링크·자동 번호 같은 항목이 있는 줄은 여기서 고칠 수 없어 저장하지 않았습니다. Word 에서 고쳐 주세요."
        }
    }
}

final class DocxDocument {
    static let W = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    static let MC = "http://schemas.openxmlformats.org/markup-compatibility/2006"

    /// 한 문단(한 줄로 보여 줌)
    struct Para {
        let el: XMLElement
        /// 보여 주는 글자(그림은 [그림] 같은 자리 표시)
        let text: String
        let styled: NSAttributedString
        /// 그림·필드·링크·변경 추적 등이 있어 고치면 안 되는 문단
        let locked: Bool
        /// 표 안이면 (표 번호, 행 번호)
        let table: (Int, Int)?
        let cellStart: Bool
        let heading: Bool
        /// 글자 하나짜리 실행(run): 고친 곳이 한 run 안이면 그 run 만 바꿔 서식을 지킨다
        let runs: [(t: XMLElement, start: Int, end: Int)]
    }

    let source: URL
    private(set) var xml: XMLDocument
    private(set) var paras: [Para] = []

    init(url: URL) throws {
        source = url
        let data = try Self.unzipEntry(url, "word/document.xml")
        // 정상 Word 문서에는 DTD 가 없다. DTD 가 있으면(외부 개체·개체 폭탄 공격) 파싱 전에 거절.
        // 다른 인코딩(UTF-16 등)으로 검사를 피하지 못하게 UTF-8 만 받는다
        guard !data.contains(0), Self.declaresUTF8(data) else { throw DocxError.unreadable("UTF-8 이 아닌 문서는 열지 않습니다") }
        if data.range(of: Data("<!DOCTYPE".utf8)) != nil || data.range(of: Data("<!ENTITY".utf8)) != nil {
            throw DocxError.unreadable("DTD 가 들어 있는 문서는 열지 않습니다")
        }
        do { xml = try XMLDocument(data: data, options: [.nodePreserveWhitespace, .nodeLoadExternalEntitiesNever]) }
        catch { throw DocxError.unreadable(error.localizedDescription) }
        guard xml.dtd == nil else { throw DocxError.unreadable("DTD 가 들어 있는 문서는 열지 않습니다") }
        paras = collect()
    }

    // MARK: 압축(zip) - 시스템 unzip·zip 사용

    /// XML 선언에 인코딩이 없거나 UTF-8 이면 참
    static func declaresUTF8(_ data: Data) -> Bool {
        var head = data.prefix(300)
        if head.starts(with: [0xEF, 0xBB, 0xBF]) { head = head.dropFirst(3) }
        guard let s = String(data: head, encoding: .utf8) ?? String(data: head.prefix(200), encoding: .ascii) else { return false }
        guard s.hasPrefix("<?xml"), let end = s.range(of: "?>") else { return !s.hasPrefix("<?xml") }
        let decl = s[..<end.lowerBound].lowercased()
        guard let r = decl.range(of: "encoding") else { return true }
        let rest = decl[r.upperBound...].drop { $0 == " " || $0 == "=" || $0 == "\"" || $0 == "'" }
        return rest.hasPrefix("utf-8") || rest.hasPrefix("utf8")
    }

    /// 풀었을 때 이보다 크면 비정상 파일(압축 폭탄)로 보고 멈춘다
    static let maxEntryBytes = 256 << 20

    static func unzipEntry(_ url: URL, _ entry: String) throws -> Data {
        // unzip 은 파일 이름의 [ ] * ? 를 와일드카드로 읽는다 → 고정 이름의 링크를 만들어 넘긴다
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("logview-docx-" + UUID().uuidString)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let link = work.appendingPathComponent("in.zip")
        try fm.createSymbolicLink(at: link, withDestinationURL: url)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-p", link.path, entry]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        var data = Data()
        let h = out.fileHandleForReading
        while true {
            let chunk = h.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
            if data.count > maxEntryBytes {
                p.terminate()
                p.waitUntilExit()
                throw DocxError.unreadable("문서 내용이 비정상적으로 큽니다")
            }
        }
        p.waitUntilExit()
        guard p.terminationStatus == 0, !data.isEmpty else { throw DocxError.unreadable("word/document.xml 이 없습니다") }
        return data
    }

    /// 원본 압축 파일을 복사하고 word/document.xml 하나만 바꿔 넣는다(다른 항목·순서 그대로)
    func write(to dest: URL) throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("logview-docx-" + UUID().uuidString)
        try fm.createDirectory(at: work.appendingPathComponent("word"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let zipURL = work.appendingPathComponent("out.docx")
        try fm.copyItem(at: source, to: zipURL)
        let data = Self.serialize(xml)
        try data.write(to: work.appendingPathComponent("word/document.xml"))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        p.currentDirectoryURL = work
        p.arguments = ["-q", "-X", "out.docx", "word/document.xml"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw DocxError.unreadable("압축하지 못했습니다") }
        if fm.fileExists(atPath: dest.path) {
            _ = try fm.replaceItemAt(dest, withItemAt: zipURL)
        } else {
            try fm.moveItem(at: zipURL, to: dest)
        }
    }

    /// 빈 요소는 <w:b/> 처럼 짧게 쓰되, 공백만 든 요소(<w:t xml:space="preserve"> </w:t>)를 Apple XML 이
    /// <w:t xml:space="preserve" /> 처럼 공백을 태그 안에 넣어 망가뜨리는 버그를 되돌린다
    static func serialize(_ xml: XMLDocument) -> Data {
        let raw = xml.xmlData(options: [.nodePreserveWhitespace, .nodeCompactEmptyElement])
        guard var s = String(data: raw, encoding: .utf8) else { return raw }
        let re = try! NSRegularExpression(pattern: #"<([A-Za-z_][\w.:-]*)((?:\s+[\w.:-]+="[^"]*")*)(\s+)/>"#)
        s = re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "<$1$2>$3</$1>")
        return Data(s.utf8)
    }

    // MARK: 문단 모으기

    private static func isW(_ n: XMLNode?, _ local: String) -> Bool {
        guard let e = n as? XMLElement else { return false }
        return e.localName == local && e.uri == W
    }

    private func collect() -> [Para] {
        guard let root = xml.rootElement(),
              let body = root.children?.first(where: { Self.isW($0, "body") }) as? XMLElement else { return [] }
        var out: [Para] = []
        var tableNo = 0
        func walk(_ e: XMLElement, table: (Int, Int)?) {
            var row = 0
            for c in e.children ?? [] {
                guard let ce = c as? XMLElement, ce.uri == Self.W else { continue }
                switch ce.localName {
                case "p":
                    out.append(Self.para(ce, table: table, cellStart: false))
                case "tbl":
                    tableNo += 1
                    walk(ce, table: (tableNo, 0))
                case "tr":
                    row += 1
                    walk(ce, table: (table?.0 ?? 0, row))
                case "tc":
                    let first = out.count
                    walk(ce, table: table)
                    if first < out.count { out[first] = out[first].withCellStart() }
                case "sdt", "sdtContent", "customXml":
                    walk(ce, table: table)
                default: break
                }
            }
        }
        walk(body, table: nil)
        return out
    }

    private static let lockNames: Set<String> = ["hyperlink", "fldSimple", "fldChar", "instrText", "ins", "del", "moveFrom", "moveTo",
                                                 "footnoteReference", "endnoteReference", "commentReference", "sym", "object", "ruby",
                                                 // 콘텐츠 컨트롤·사용자 XML·방향 지정 안의 글은 통째로 바꾸면 중복되므로 잠근다
                                                 "sdt", "customXml", "bdo", "dir"]

    private static func para(_ p: XMLElement, table: (Int, Int)?, cellStart: Bool) -> Para {
        var text = ""
        let styled = NSMutableAttributedString()
        var locked = false
        var runs: [(XMLElement, Int, Int)] = []
        let style = (p.children?.first { isW($0, "pPr") } as? XMLElement)?
            .children?.first { isW($0, "pStyle") } as? XMLElement
        let styleName = (style?.attribute(forLocalName: "val", uri: W)?.stringValue ?? "").lowercased()
        let heading = styleName.contains("heading") || styleName.contains("title") || styleName.contains("제목")
        let baseSize: CGFloat = heading ? 16 : 13

        func add(_ s: String, _ rPr: XMLElement?, placeholder: Bool = false) {
            text += s
            var font = NSFont.systemFont(ofSize: baseSize, weight: heading ? .semibold : .regular)
            var attrs: [NSAttributedString.Key: Any] = [:]
            if let rPr {
                let on = { (n: String) -> Bool in
                    guard let e = rPr.children?.first(where: { isW($0, n) }) as? XMLElement else { return false }
                    let v = e.attribute(forLocalName: "val", uri: W)?.stringValue ?? "true"
                    return !(v == "0" || v == "false" || v == "none")
                }
                var traits: NSFontDescriptor.SymbolicTraits = []
                if on("b") { traits.insert(.bold) }
                if on("i") { traits.insert(.italic) }
                if !traits.isEmpty { font = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: baseSize) ?? font }
                if on("u") { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
                if on("strike") { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            }
            attrs[.font] = font
            attrs[.foregroundColor] = placeholder ? NSColor.systemGray : NSColor.black
            styled.append(NSAttributedString(string: s, attributes: attrs))
        }

        // 문단 안을 순서대로 훑는다
        func visit(_ n: XMLNode, rPr: XMLElement?, direct: Bool) {
            guard let e = n as? XMLElement else { return }
            if e.uri == MC && e.localName == "AlternateContent" { locked = true; add("[개체]", nil, placeholder: true); return }
            guard e.uri == W else { return }
            let name = e.localName ?? ""
            if lockNames.contains(name) { locked = true }
            switch name {
            case "pPr", "rPr", "del", "moveFrom", "instrText": return
            case "drawing", "pict": locked = true; add("[그림]", nil, placeholder: true); return
            case "object": add("[개체]", nil, placeholder: true); return
            case "r":
                let r = e.children?.first { isW($0, "rPr") } as? XMLElement
                let content = (e.children ?? []).filter { !isW($0, "rPr") }
                if direct, content.count == 1, let t = content.first as? XMLElement, isW(t, "t") {
                    let s = t.stringValue ?? ""
                    runs.append((t, (text as NSString).length, (text as NSString).length + (s as NSString).length))
                }
                for c in e.children ?? [] { visit(c, rPr: r, direct: false) }
                return
            case "t": add(e.stringValue ?? "", rPr); return
            case "tab": add("\t", rPr); return
            case "br", "cr": add("\u{2028}", rPr); return
            case "noBreakHyphen": add("-", rPr); return
            default: break
            }
            for c in e.children ?? [] { visit(c, rPr: rPr, direct: false) }
        }
        for c in p.children ?? [] { visit(c, rPr: nil, direct: true) }
        return Para(el: p, text: text, styled: styled, locked: locked, table: table, cellStart: cellStart, heading: heading, runs: runs)
    }

    // MARK: 고친 글을 문서에 반영

    /// 화면의 줄들(문단마다 한 줄)을 받아 바뀐 문단만 고친다
    func apply(lines new: [String]) throws {
        let old = paras.map(\.text)
        let diff = new.difference(from: old)
        var removed = Set<Int>(), inserted = Set<Int>()
        for ch in diff {
            switch ch {
            case .remove(let o, _, _): removed.insert(o)
            case .insert(let o, _, _): inserted.insert(o)
            }
        }
        // 먼저 잠긴 문단이 바뀌는지 본다(바뀌면 아무것도 건드리지 않고 멈춤)
        var plan: [(kind: Int, para: Int, line: Int)] = []   // 0 고치기, 1 넣기(para 뒤), 2 지우기
        var i = 0, j = 0, guardCount = 0
        var lastPara = -1                                      // 결과에서 바로 앞에 남는 원래 문단
        while i < old.count || j < new.count {
            guardCount += 1; if guardCount > (old.count + new.count) * 2 + 10 { break }
            if i < old.count, j < new.count, !removed.contains(i), !inserted.contains(j) {
                lastPara = i; i += 1; j += 1; continue
            }
            var R: [Int] = [], I: [Int] = []
            while i < old.count, removed.contains(i) { R.append(i); i += 1 }
            while j < new.count, inserted.contains(j) { I.append(j); j += 1 }
            if R.isEmpty && I.isEmpty { break }
            for k in 0..<max(R.count, I.count) {
                if k < R.count, k < I.count {
                    if paras[R[k]].locked && old[R[k]] != new[I[k]] { throw DocxError.locked }
                    plan.append((0, R[k], I[k])); lastPara = R[k]
                } else if k < I.count {
                    plan.append((1, lastPara, I[k]))
                } else {
                    if paras[R[k]].locked { throw DocxError.locked }
                    plan.append((2, R[k], -1))
                }
            }
        }
        // 넣을 문단은 같은 기준 뒤에 차례로 붙도록 기준을 이어 간다
        var after: [Int: XMLElement] = [:]
        for step in plan {
            switch step.kind {
            case 0:
                let p = paras[step.para]
                if p.text != new[step.line] { setText(p, new[step.line]) }
                after[step.para] = p.el
            case 1:
                let refIndex = step.para
                let ref = refIndex >= 0 ? paras[refIndex].el : paras.first?.el
                guard let ref, let parent = ref.parent as? XMLElement else { continue }
                let el = emptyClone(of: ref)
                fill(el, new[step.line], template: firstRunProps(ref))
                if refIndex >= 0 {
                    let anchor = after[refIndex] ?? ref
                    parent.insertChild(el, at: anchor.index + 1)
                    after[refIndex] = el
                } else {
                    parent.insertChild(el, at: ref.index)
                }
            default:
                let p = paras[step.para]
                guard let parent = p.el.parent as? XMLElement else { continue }
                let siblingsP = (parent.children ?? []).filter { Self.isW($0, "p") }.count
                let lastInBody = Self.isW(parent, "body") && siblingsP <= 1
                // 구역 나누기(pPr 안 sectPr)가 든 문단은 지우면 그 구역의 용지·여백 설정이 사라지므로 글자만 비운다
                let pPr = p.el.children?.first { Self.isW($0, "pPr") } as? XMLElement
                let hasSect = pPr?.children?.contains { Self.isW($0, "sectPr") } == true
                if (Self.isW(parent, "tc") && siblingsP <= 1) || lastInBody || hasSect { setText(p, "") }   // 표 칸에는 문단이 하나는 있어야 함
                else { p.el.detach() }
            }
        }
        paras = collect()
    }

    private func firstRunProps(_ p: XMLElement) -> XMLElement? {
        for c in p.children ?? [] where Self.isW(c, "r") {
            let r = c as! XMLElement
            if r.children?.contains(where: { Self.isW($0, "t") }) == true {
                return (r.children?.first { Self.isW($0, "rPr") } as? XMLElement)?.copy() as? XMLElement
            }
        }
        return nil
    }

    /// 문단 서식(pPr)만 남긴 빈 문단. 구역 나누기(sectPr)는 빼서 쪽 설정이 겹치지 않게
    private func emptyClone(of p: XMLElement) -> XMLElement {
        let el = XMLElement(name: "w:p", uri: Self.W)
        if let pPr = (p.children?.first { Self.isW($0, "pPr") } as? XMLElement)?.copy() as? XMLElement {
            for c in pPr.children ?? [] where Self.isW(c, "sectPr") { c.detach() }
            el.addChild(pPr)
        }
        return el
    }

    private func setText(_ p: Para, _ s: String) {
        let old = p.text as NSString, new = s as NSString
        // 바뀐 곳이 글자 run 하나 안이면 그 run 글자만 바꾼다(굵게 등 섞인 서식 유지)
        var pre = 0
        while pre < old.length, pre < new.length, old.character(at: pre) == new.character(at: pre) { pre += 1 }
        // 이모지·확장 한자(서로게이트 쌍)·조합 글자 가운데에서 자르지 않게 글자 경계로 맞춘다
        func startsInside(_ str: NSString, _ i: Int) -> Bool {
            i > 0 && i < str.length && str.rangeOfComposedCharacterSequence(at: i).location < i
        }
        while pre > 0, startsInside(old, pre) || startsInside(new, pre) { pre -= 1 }
        var suf = 0
        while suf < old.length - pre, suf < new.length - pre,
              old.character(at: old.length - 1 - suf) == new.character(at: new.length - 1 - suf) { suf += 1 }
        while suf > 0, startsInside(old, old.length - suf) || startsInside(new, new.length - suf) { suf -= 1 }
        let oldEnd = old.length - suf
        let mid = new.substring(with: NSRange(location: pre, length: new.length - suf - pre))
        if !mid.contains("\t"), !mid.contains("\u{2028}"),
           let run = p.runs.first(where: { $0.start <= pre && oldEnd <= $0.end }) {
            let rt = (run.t.stringValue ?? "") as NSString
            let piece = rt.substring(to: pre - run.start) + mid + rt.substring(from: oldEnd - run.start)
            run.t.stringValue = piece
            Self.preserveSpace(run.t, piece)
            return
        }
        let template = firstRunProps(p.el)
        for c in p.el.children ?? [] {
            guard let e = c as? XMLElement else { continue }
            if e.uri == Self.W, ["r", "hyperlink", "smartTag", "proofErr", "fldSimple"].contains(e.localName ?? "") { e.detach() }
        }
        fill(p.el, s, template: template)
    }

    /// 문단 끝에 글자 run 을 붙인다(탭 → w:tab, 줄 바꿈 → w:br)
    private func fill(_ p: XMLElement, _ s: String, template: XMLElement?) {
        guard !s.isEmpty else { return }
        let r = XMLElement(name: "w:r", uri: Self.W)
        if let template { r.addChild(template) }
        var buf = ""
        func flush() {
            guard !buf.isEmpty else { return }
            let t = XMLElement(name: "w:t", uri: Self.W)
            t.stringValue = buf
            Self.preserveSpace(t, buf)
            r.addChild(t); buf = ""
        }
        for ch in s {
            if ch == "\t" { flush(); r.addChild(XMLElement(name: "w:tab", uri: Self.W)) }
            else if ch == "\u{2028}" { flush(); r.addChild(XMLElement(name: "w:br", uri: Self.W)) }
            else { buf.append(ch) }
        }
        flush()
        p.addChild(r)
    }

    private static func preserveSpace(_ t: XMLElement, _ s: String) {
        if s.first == " " || s.last == " " || s.contains("  ") {
            t.removeAttribute(forName: "xml:space")
            if let a = XMLNode.attribute(withName: "xml:space", uri: "http://www.w3.org/XML/1998/namespace", stringValue: "preserve") as? XMLNode {
                t.addAttribute(a)
            }
        }
    }
}

private extension DocxDocument.Para {
    func withCellStart() -> DocxDocument.Para {
        DocxDocument.Para(el: el, text: text, styled: styled, locked: locked, table: table, cellStart: true, heading: heading, runs: runs)
    }
}
