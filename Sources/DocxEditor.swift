import AppKit

/// 붙여넣기는 글자만(다른 곳 서식이 섞여 들어오지 않게)
final class DocxTextView: NSTextView {
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
    override func pasteAsRichText(_ sender: Any?) { pasteAsPlainText(sender) }
}

/// Word 문서 글자 고치기 화면. 문단 하나가 한 줄이고, 표 칸은 칸마다 옅은 상자로 보인다.
/// 그림·링크·자동 번호 같은 항목이 있는 줄은 회색으로 두고 고치지 못하게 막는다.
final class DocxEditView: NSView, NSTextViewDelegate {
    static let lockKey = NSAttributedString.Key("logviewDocxLocked")

    let scroll = NSScrollView()
    let textView: DocxTextView
    var onChange: (() -> Void)?
    var onBlocked: (() -> Void)?

    override init(frame: NSRect) {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 800, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        textView = DocxTextView(frame: .zero, textContainer: container)
        super.init(frame: frame)

        textView.delegate = self
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.usesFontPanel = false
        textView.usesRuler = false
        // 글자를 몰래 바꾸는 자동 기능은 모두 끈다(따옴표·대시·맞춤법 자동 고침)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        // 문서는 종이처럼 흰 바탕에 검은 글자(어두운 모드에서도)
        textView.appearance = NSAppearance(named: .aqua)
        textView.drawsBackground = true
        textView.backgroundColor = .white
        textView.insertionPointColor = .black
        textView.textContainerInset = NSSize(width: 36, height: 24)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .white
        scroll.appearance = NSAppearance(named: .aqua)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 문서를 화면에 그린다. keepPosition 이면 커서·스크롤 위치를 지킨다
    func show(_ doc: DocxDocument, keepPosition: Bool = false) {
        let sel = textView.selectedRange()
        let origin = scroll.contentView.bounds.origin
        let out = NSMutableAttributedString()
        var cellBlock: NSTextBlock?
        let rowColors = [NSColor(calibratedRed: 0.94, green: 0.96, blue: 0.99, alpha: 1),
                         NSColor(calibratedRed: 0.97, green: 0.97, blue: 0.97, alpha: 1)]
        let border = NSColor(calibratedWhite: 0.82, alpha: 1)
        let gray = NSColor(calibratedWhite: 0.55, alpha: 1)
        let plain = NSFont.systemFont(ofSize: 13)
        for (i, p) in doc.paras.enumerated() {
            let line = NSMutableAttributedString(attributedString: p.styled)
            if i < doc.paras.count - 1 {
                line.append(NSAttributedString(string: "\n", attributes: [.font: plain, .foregroundColor: NSColor.black]))
            }
            let ps = NSMutableParagraphStyle()
            ps.paragraphSpacing = 3
            ps.lineSpacing = 1
            if p.heading { ps.paragraphSpacingBefore = 10 }
            if let t = p.table {
                if p.cellStart || cellBlock == nil {
                    let b = NSTextBlock()
                    b.backgroundColor = rowColors[t.1 % 2]
                    b.setValue(100, type: .percentageValueType, for: .width)
                    b.setWidth(6, type: .absoluteValueType, for: .padding)
                    b.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                    b.setBorderColor(border)
                    b.setWidth(t.1 == 1 && p.cellStart ? 6 : 0, type: .absoluteValueType, for: .margin, edge: .minY)
                    cellBlock = b
                }
                ps.textBlocks = [cellBlock!]
            } else {
                cellBlock = nil
            }
            line.addAttribute(.paragraphStyle, value: ps, range: NSRange(location: 0, length: line.length))
            if p.locked {
                let r = NSRange(location: 0, length: (p.text as NSString).length)
                line.addAttribute(Self.lockKey, value: true, range: r)
                line.addAttribute(.foregroundColor, value: gray, range: r)
                line.addAttribute(.toolTip, value: "그림·링크·자동 번호 같은 항목이 있어 여기서는 고칠 수 없어요. Word 에서 고쳐 주세요.", range: r)
            }
            out.append(line)
        }
        textView.textStorage?.setAttributedString(out)
        textView.undoManager?.removeAllActions()
        textView.typingAttributes = [.font: plain, .foregroundColor: NSColor.black]
        if keepPosition {
            textView.setSelectedRange(NSRange(location: min(sel.location, out.length), length: 0))
            scroll.contentView.scroll(to: origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        } else {
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            textView.scroll(.zero)
        }
    }

    /// 화면의 줄들(문단마다 한 줄)
    func lines() -> [String] { textView.string.components(separatedBy: "\n") }

    // MARK: NSTextViewDelegate

    func textView(_ tv: NSTextView, shouldChangeTextIn r: NSRange, replacementString s: String?) -> Bool {
        guard let s, let st = tv.textStorage else { return false }        // 서식만 바꾸기는 저장되지 않으므로 막는다
        let ns = st.string as NSString
        guard ns.length > 0 else { return true }
        let lr = ns.paragraphRange(for: r)   // 문단(\n) 단위. lineRange 는 줄 바꿈 문자(U+2028)에서도 끊는다
        var locked = false
        st.enumerateAttribute(Self.lockKey, in: lr, options: []) { v, _, stop in
            if v != nil { locked = true; stop.pointee = true }
        }
        guard locked else { return true }
        if r.length == 0 {
            // 잠긴 줄 끝에서 Enter 로 새 줄 만들기, 줄 맨 앞에서 위에 새 줄 넣기는 된다
            let atEnd = r.location == ns.length || ns.character(at: r.location) == 10
            let atStart = r.location == 0 || ns.character(at: r.location - 1) == 10
            if atEnd && s.hasPrefix("\n") { return true }
            if atStart && s.hasSuffix("\n") { return true }
        }
        onBlocked?()
        return false
    }

    func textDidChange(_ notification: Notification) { onChange?() }

    func textViewDidChangeSelection(_ notification: Notification) {
        // 잠긴 줄 서식(회색·잠금 표시)이 새로 치는 글자에 옮지 않게
        var t = textView.typingAttributes
        if t[Self.lockKey] != nil || t[.toolTip] != nil {
            t[Self.lockKey] = nil
            t[.toolTip] = nil
            t[.foregroundColor] = NSColor.black
            textView.typingAttributes = t
        }
    }
}
