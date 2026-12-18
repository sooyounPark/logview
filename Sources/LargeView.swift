import AppKit

/// 줄 수와 상관없이 화면에 보이는 줄만 그리는 보기. (기본 표 컨트롤은 줄 수에 비례해 메모리를 씀)
final class LinesView: NSView {
    var provider: (Int) -> String = { _ in "" }
    var onSelectionChange: (() -> Void)?
    var onCopy: (() -> Void)?
    /// 사용자가 직접 스크롤·이동했을 때(따라가기 자동 멈춤·재개에 씀)
    var onUserScroll: (() -> Void)?

    private(set) var lineCount = 0
    private(set) var topLine = 0
    private var xOffset: CGFloat = 0
    private var pendingScrollY: CGFloat = 0
    private(set) var anchor: Int?
    private(set) var cursor: Int?
    var highlight = "" { didSet { if oldValue != highlight { needsDisplay = true } } }
    var ignoreCase = false { didSet { if oldValue != ignoreCase { needsDisplay = true } } }
    /// 찾기로 고른 줄. 이 줄의 첫 일치만 진하게 칠한다.
    var currentMatchLine: Int? { didSet { if oldValue != currentMatchLine { needsDisplay = true } } }
    /// 줄이 하나도 없을 때 가운데에 보일 글
    var emptyText: String? { didSet { if oldValue != emptyText { needsDisplay = true } } }
    var levelColors = Prefs.levelColors { didSet { if oldValue != levelColors { needsDisplay = true } } }

    private let vScroller = NSScroller()
    private let hScroller = NSScroller()
    private var hShown = false
    private var cache: [Int: String] = [:]
    /// 가장 긴 줄의 칸 수(한글 등 넓은 글자는 2칸)
    private var maxUnits = 0
    private var font = Prefs.font
    private var numFont = Style.gutterFont
    private(set) var rowHeight: CGFloat = 17
    private var lineHeight: CGFloat = 15
    private var charWidth: CGFloat = 8
    private var gutter: CGFloat = 50

    override init(frame: NSRect) {
        super.init(frame: frame)
        for s in [vScroller, hScroller] {
            s.scrollerStyle = .legacy
            s.isEnabled = true
            s.target = self
            addSubview(s)
        }
        hScroller.isHidden = true
        vScroller.action = #selector(vScrolled(_:))
        hScroller.action = #selector(hScrolled(_:))
        registerForDraggedTypes([.fileURL])
        applyFont()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        droppedFileURLs(sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard !droppedFileURLs(sender).isEmpty else { return false }
        openDroppedFiles(sender)
        return true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    // macOS 14부터 기본값이 false라 마지막 줄 번호가 아래 상태 표시줄까지 그려졌다
    override var clipsToBounds: Bool { get { true } set {} }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }

    private var sw: CGFloat { NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) }
    private var textHeight: CGFloat { max(0, bounds.height - (hShown ? sw : 0)) }
    var visibleRows: Int { max(1, Int(textHeight / rowHeight)) }
    private var maxTop: Int { max(0, lineCount - visibleRows) }
    var isAtBottom: Bool { topLine >= maxTop }
    private var contentWidth: CGFloat { gutter + 1 + Style.textLeftPad + CGFloat(maxUnits) * charWidth + 24 }
    private var viewWidth: CGFloat { max(0, bounds.width - sw) }

    func applyFont() {
        font = Prefs.font
        numFont = Style.gutterFont
        lineHeight = ceil(NSLayoutManager().defaultLineHeight(for: font))
        rowHeight = lineHeight + Style.lineGap
        charWidth = ("M" as NSString).size(withAttributes: [.font: font]).width
        levelColors = Prefs.levelColors
        updateGutter()
        updateScrollers()
        needsDisplay = true
    }

    private func updateGutter() {
        gutter = Style.gutterWidth(lines: lineCount)
    }

    override func layout() {
        super.layout()
        vScroller.frame = NSRect(x: bounds.width - sw, y: 0, width: sw, height: textHeight)
        hScroller.frame = NSRect(x: 0, y: bounds.height - sw, width: viewWidth, height: sw)
        updateScrollers()
    }

    func setLineCount(_ n: Int) {
        let oldDigits = String(max(1, lineCount)).count
        lineCount = n
        if String(max(1, n)).count != oldDigits { updateGutter() }
        if topLine > maxTop { topLine = maxTop }
        if n == 0 { anchor = nil; cursor = nil; currentMatchLine = nil }
        updateScrollers()
        needsDisplay = true
    }

    func invalidateLines() {
        cache.removeAll()
        maxUnits = 0
        needsDisplay = true
    }

    /// 마지막 줄은 자라고 있을 수 있어 캐시에서 뺀다
    func invalidateLine(_ n: Int) {
        cache.removeValue(forKey: n)
        needsDisplay = true
    }

    private func updateScrollers() {
        // 가로 막대는 정말 넘칠 때만 보인다
        let cw = contentWidth
        let needH = cw > viewWidth + 1
        if needH != hShown {
            hShown = needH
            hScroller.isHidden = !needH
            if !needH { xOffset = 0 }
            needsLayout = true
            needsDisplay = true
        }
        if lineCount <= visibleRows {
            vScroller.knobProportion = 1
            vScroller.doubleValue = 0
            vScroller.isEnabled = false
        } else {
            vScroller.isEnabled = true
            vScroller.knobProportion = max(0.02, CGFloat(visibleRows) / CGFloat(lineCount))
            vScroller.doubleValue = Double(topLine) / Double(maxTop)
        }
        if needH {
            hScroller.isEnabled = true
            xOffset = min(xOffset, cw - viewWidth)
            hScroller.knobProportion = max(0.02, viewWidth / cw)
            hScroller.doubleValue = Double(xOffset / (cw - viewWidth))
        }
    }

    func scroll(toTop n: Int) {
        let t = min(max(0, n), maxTop)
        if t != topLine {
            topLine = t
            if cache.count > 2000 { cache.removeAll() }
            needsDisplay = true
        }
        updateScrollers()
    }

    private func userScroll(toTop n: Int) {
        scroll(toTop: n)
        onUserScroll?()
    }

    func scrollToLine(_ n: Int, center: Bool) {
        if center { scroll(toTop: n - visibleRows / 2) }
        else if n < topLine { scroll(toTop: n) }
        else if n >= topLine + visibleRows { scroll(toTop: n - visibleRows + 1) }
    }

    func select(_ n: Int, center: Bool = true) {
        guard lineCount > 0 else { return }
        let n = min(max(0, n), lineCount - 1)
        anchor = n
        cursor = n
        scrollToLine(n, center: center)
        needsDisplay = true
        onSelectionChange?()
    }

    var selection: ClosedRange<Int>? {
        guard let a = anchor, let c = cursor else { return nil }
        return min(a, c)...max(a, c)
    }

    @objc private func vScrolled(_ s: NSScroller) {
        switch s.hitPart {
        case .decrementPage: scroll(toTop: topLine - visibleRows)
        case .incrementPage: scroll(toTop: topLine + visibleRows)
        case .decrementLine: scroll(toTop: topLine - 1)
        case .incrementLine: scroll(toTop: topLine + 1)
        default:
            topLine = Int((s.doubleValue * Double(maxTop)).rounded())
            needsDisplay = true
        }
        onUserScroll?()
    }

    @objc private func hScrolled(_ s: NSScroller) {
        let range = max(0, contentWidth - viewWidth)
        switch s.hitPart {
        case .decrementPage: xOffset = max(0, xOffset - viewWidth * 0.8)
        case .incrementPage: xOffset = min(range, xOffset + viewWidth * 0.8)
        default: xOffset = CGFloat(s.doubleValue) * range
        }
        updateScrollers()
        needsDisplay = true
    }

    override func scrollWheel(with e: NSEvent) {
        var dy = e.scrollingDeltaY
        var dx = e.scrollingDeltaX
        if !e.hasPreciseScrollingDeltas { dy *= rowHeight * 3; dx *= charWidth * 3 }
        pendingScrollY -= dy
        let lines = Int(pendingScrollY / rowHeight)
        if lines != 0 {
            pendingScrollY -= CGFloat(lines) * rowHeight
            userScroll(toTop: topLine + lines)
        }
        if dx != 0, hShown {
            xOffset = min(max(0, contentWidth - viewWidth), max(0, xOffset - dx))
            updateScrollers()
            needsDisplay = true
        }
    }

    private func text(_ n: Int) -> String {
        if let s = cache[n] { return s }
        let s = provider(n)
        cache[n] = s
        var units = 0
        for u in s.utf16 {
            if u >= 0xDC00 && u < 0xE000 { continue }          // 서로게이트 뒷부분은 앞에서 셌음
            units += (u >= 0x1100 && (u <= 0x115F || u >= 0x2E80)) ? 2 : 1
            if units >= 200_000 { break }
        }
        if units > maxUnits { maxUnits = units; updateScrollers() }
        return s
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        let w = viewWidth
        NSColor.separatorColor.setFill()
        NSRect(x: gutter, y: 0, width: 1, height: textHeight).fill()

        if lineCount == 0, let msg = emptyText {
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.tertiaryLabelColor]
            let sz = (msg as NSString).size(withAttributes: a)
            let area = NSRect(x: gutter + 1, y: 0, width: max(0, w - gutter - 1), height: textHeight)
            (msg as NSString).draw(at: NSPoint(x: area.midX - sz.width / 2, y: area.midY - sz.height / 2), withAttributes: a)
        }

        let isKey = window?.firstResponder === self && window?.isKeyWindow == true
        let selColor = isKey ? NSColor.selectedTextBackgroundColor : NSColor.unemphasizedSelectedTextBackgroundColor
        let sel = selection
        let numAttrs: [NSAttributedString.Key: Any] = [.font: numFont, .foregroundColor: NSColor.tertiaryLabelColor]
        var numSelAttrs = numAttrs
        numSelAttrs[.foregroundColor] = NSColor.secondaryLabelColor
        let textAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.textColor]
        let maxVisibleChars = Int((xOffset + w) / charWidth) + 40
        let numH = ("8" as NSString).size(withAttributes: numAttrs).height
        let textX = gutter + 1
        let textClip = NSRect(x: textX, y: 0, width: max(0, w - textX), height: textHeight)
        // 대소문자 무시는 찾기(LineIndex.foldASCII)와 똑같이 영문 A-Z만 접는다
        let needle = ignoreCase ? foldASCII(highlight) : highlight
        let current = Style.currentMatch
        let other = Style.otherMatch

        NSGraphicsContext.saveGraphicsState()
        NSRect(x: 0, y: 0, width: w, height: textHeight).clip()
        for i in 0...visibleRows {
            let n = topLine + i
            if n >= lineCount { break }
            let y = CGFloat(i) * rowHeight
            if y > textHeight { break }
            let selected = sel?.contains(n) == true
            if selected {
                selColor.setFill()
                NSRect(x: textX, y: y, width: max(0, w - textX), height: rowHeight).fill()
            }
            let num = String(n + 1) as NSString
            let na = selected ? numSelAttrs : numAttrs
            let nw = num.size(withAttributes: na).width
            num.draw(at: NSPoint(x: gutter - nw - Style.gutterRightPad, y: y + (rowHeight - numH) / 2), withAttributes: na)

            var s = text(n)
            let ns = s as NSString
            if ns.length > maxVisibleChars { s = ns.substring(to: maxVisibleChars) }
            let ss = s as NSString
            let a = NSMutableAttributedString(string: s, attributes: textAttrs)
            if levelColors, let (r, c) = Style.levelRange(in: ss) {
                a.addAttribute(.foregroundColor, value: c, range: r)
            }
            if !highlight.isEmpty {
                let hay = ignoreCase ? foldASCII(s) as NSString : ss
                var r = hay.range(of: needle, options: .literal)
                var first = n == currentMatchLine
                while r.location != NSNotFound {
                    a.addAttributes(first ? current : other, range: r)
                    first = false
                    let next = NSMaxRange(r)
                    r = hay.range(of: needle, options: .literal, range: NSRange(location: next, length: hay.length - next))
                }
            }
            NSGraphicsContext.saveGraphicsState()
            textClip.clip()
            a.draw(at: NSPoint(x: textX + Style.textLeftPad - xOffset, y: y + floor(Style.lineGap / 2)))
            NSGraphicsContext.restoreGraphicsState()
        }
        NSGraphicsContext.restoreGraphicsState()
        if hShown {
            // 오른쪽 아래 모서리
            NSColor.windowBackgroundColor.setFill()
            NSRect(x: bounds.width - sw, y: bounds.height - sw, width: sw, height: sw).fill()
        }
    }

    // MARK: 마우스·키보드

    private func line(at p: NSPoint) -> Int {
        let n = topLine + Int(max(0, min(p.y, textHeight - 1)) / rowHeight)
        return min(max(0, n), max(0, lineCount - 1))
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        guard lineCount > 0 else { return }
        let p = convert(e.locationInWindow, from: nil)
        let n = line(at: p)
        if e.modifierFlags.contains(.shift), anchor != nil { cursor = n } else { anchor = n; cursor = n }
        needsDisplay = true
        onSelectionChange?()
    }

    override func mouseDragged(with e: NSEvent) {
        guard lineCount > 0, anchor != nil else { return }
        let p = convert(e.locationInWindow, from: nil)
        if p.y < 0 { userScroll(toTop: topLine - 1) } else if p.y > textHeight { userScroll(toTop: topLine + 1) }
        cursor = line(at: p)
        needsDisplay = true
        onSelectionChange?()
    }

    override func keyDown(with e: NSEvent) { interpretKeyEvents([e]) }
    override func insertText(_ insertString: Any) {}

    private func move(_ delta: Int, extend: Bool) {
        guard lineCount > 0 else { return }
        let c = min(max(0, (cursor ?? topLine) + delta), lineCount - 1)
        if !extend || anchor == nil { anchor = c }
        cursor = c
        scrollToLine(c, center: false)
        needsDisplay = true
        onSelectionChange?()
        onUserScroll?()
    }

    override func moveUp(_ sender: Any?) { move(-1, extend: false) }
    override func moveDown(_ sender: Any?) { move(1, extend: false) }
    override func moveUpAndModifySelection(_ sender: Any?) { move(-1, extend: true) }
    override func moveDownAndModifySelection(_ sender: Any?) { move(1, extend: true) }
    override func pageUp(_ sender: Any?) { move(-visibleRows, extend: false) }
    override func pageDown(_ sender: Any?) { move(visibleRows, extend: false) }
    override func pageUpAndModifySelection(_ sender: Any?) { move(-visibleRows, extend: true) }
    override func pageDownAndModifySelection(_ sender: Any?) { move(visibleRows, extend: true) }
    override func scrollPageUp(_ sender: Any?) { userScroll(toTop: topLine - visibleRows) }
    override func scrollPageDown(_ sender: Any?) { userScroll(toTop: topLine + visibleRows) }
    override func moveToBeginningOfDocument(_ sender: Any?) { move(-Int.max / 2, extend: false) }
    override func moveToEndOfDocument(_ sender: Any?) { move(Int.max / 2, extend: false) }
    override func scrollToBeginningOfDocument(_ sender: Any?) { userScroll(toTop: 0) }
    override func scrollToEndOfDocument(_ sender: Any?) { userScroll(toTop: maxTop) }
    override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) { move(-Int.max / 2, extend: true) }
    override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) { move(Int.max / 2, extend: true) }
    override func moveLeft(_ sender: Any?) {
        guard hShown else { return }
        xOffset = max(0, xOffset - charWidth * 4); updateScrollers(); needsDisplay = true
    }
    override func moveRight(_ sender: Any?) {
        guard hShown else { return }
        xOffset = min(max(0, contentWidth - viewWidth), xOffset + charWidth * 4); updateScrollers(); needsDisplay = true
    }

    override func selectAll(_ sender: Any?) {
        guard lineCount > 0 else { return }
        anchor = 0
        cursor = lineCount - 1
        needsDisplay = true
        onSelectionChange?()
    }

    @objc func copy(_ sender: Any?) { onCopy?() }
}

/// 영문 대문자만 소문자로(UTF-16 길이 그대로라 범위를 원문에 그대로 쓸 수 있다)
func foldASCII(_ s: String) -> String {
    guard s.utf16.contains(where: { $0 >= 65 && $0 <= 90 }) else { return s }
    return String(decoding: s.utf16.map { $0 >= 65 && $0 <= 90 ? $0 + 32 : $0 }, as: UTF16.self)
}

/// 큰 파일 전용 읽기 화면. 보이는 줄만 그때그때 읽는다.
final class LargeFileViewController: NSViewController, TabContent, MemoFindActions, NSMenuItemValidation {

    let tabID: String
    private(set) var fileURL: URL?
    private var encoding: String.Encoding
    private var index: LineIndex
    private var job = ScanJob()
    private var scanning = false
    private var rescanNeeded = false
    private var displayedCount = 0
    private var pendingTop: Int?
    private var lastProgressUI = Date.distantPast
    private var source: DispatchSourceFileSystemObject?
    private var searchJob = ScanJob()
    private let binary: Bool
    /// 사용자가 위로 스크롤해서 따라가기가 저절로 멈춘 상태
    private var followPaused = false
    private var newLinesWhilePaused = 0
    private var missing = false

    private let lines = LinesView(frame: .zero)
    private let searchField = NSSearchField()
    private let spinner = NSProgressIndicator()
    private let result = NSTextField(labelWithString: "")
    private let nav = NSSegmentedControl()
    private let lineField = NSTextField()
    private let follow = NSButton(checkboxWithTitle: "끝까지 따라가기", target: nil, action: nil)
    private let notice = NoticeBar(frame: .zero)
    private let status = StatusBar(frame: .zero)

    var onTitleChange: (() -> Void)?
    var isDirty: Bool { false }
    var displayName: String { fileURL?.lastPathComponent ?? "?" }
    var subtitle: String {
        fileURL.map { ($0.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath } ?? ""
    }

    init?(url: URL, tabID: String, topLine: Int, encoding override: String.Encoding?) {
        guard let reader = FileReader(path: url.path) else { return nil }
        self.tabID = tabID
        self.fileURL = url
        self.index = LineIndex(reader: reader)
        let sample = reader.read(0, 4 << 20)
        self.binary = TextCodec.looksBinary(sample)
        self.encoding = override ?? TextCodec.detect(sample, truncated: reader.size > sample.count).0
        self.pendingTop = topLine > 0 ? topLine : nil
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        job.cancelled = true
        searchJob.cancelled = true
        source?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    override func loadView() {
        let size = Style.defaultWindowSize()
        let root = NSView(frame: NSRect(origin: .zero, size: size))

        searchField.placeholderString = "찾기 (Enter 다음, ⇧Enter 이전)"
        searchField.sendsWholeSearchString = true
        searchField.target = self
        searchField.action = #selector(searchEntered(_:))
        let menu = NSMenu(title: "찾기 설정")
        let ic = NSMenuItem(title: "대소문자 무시", action: #selector(toggleIgnoreCase(_:)), keyEquivalent: "")
        ic.target = self
        menu.addItem(ic)
        searchField.searchMenuTemplate = menu

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        result.font = .systemFont(ofSize: 12)
        result.textColor = .secondaryLabelColor
        result.lineBreakMode = .byTruncatingTail
        result.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        nav.segmentCount = 2
        nav.trackingMode = .momentary
        nav.segmentStyle = .rounded
        nav.setImage(NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "이전 결과"), forSegment: 0)
        nav.setImage(NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "다음 결과"), forSegment: 1)
        nav.setToolTip("이전 결과 ⇧⌘G", forSegment: 0)
        nav.setToolTip("다음 결과 ⌘G", forSegment: 1)
        nav.setWidth(30, forSegment: 0)
        nav.setWidth(30, forSegment: 1)
        nav.target = self
        nav.action = #selector(navClicked(_:))

        lineField.placeholderString = "줄 번호로 이동 ⌘L"
        lineField.target = self
        lineField.action = #selector(lineEntered(_:))
        follow.target = self
        follow.action = #selector(followToggled(_:))
        follow.toolTip = "파일 끝에 새 줄이 붙으면 따라 내려갑니다. 위로 스크롤하면 멈추고, ⌘↓로 다시 켭니다."

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let bar = NSStackView(views: [searchField, spinner, result, nav, spacer, lineField, follow])
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 8
        bar.setCustomSpacing(6, after: searchField)
        bar.setCustomSpacing(4, after: spinner)
        bar.setCustomSpacing(16, after: lineField)
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 12)
        bar.translatesAutoresizingMaskIntoConstraints = false
        let sfw = searchField.widthAnchor.constraint(equalToConstant: 320)
        sfw.priority = .defaultLow
        NSLayoutConstraint.activate([
            bar.heightAnchor.constraint(equalToConstant: 38),
            searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
            sfw,
            result.widthAnchor.constraint(lessThanOrEqualToConstant: 220),
            lineField.widthAnchor.constraint(equalToConstant: 150),
        ])
        for v in [searchField, nav, lineField, follow] as [NSView] {
            v.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        }

        lines.translatesAutoresizingMaskIntoConstraints = false
        lines.provider = { [weak self] n in self?.lineText(n) ?? "" }
        lines.onSelectionChange = { [weak self] in self?.updateStatus() }
        lines.onCopy = { [weak self] in self?.copySelection() }
        lines.onUserScroll = { [weak self] in self?.userScrolled() }
        lines.ignoreCase = ignoreCaseActive

        let sep = NSBox(); sep.boxType = .separator; sep.translatesAutoresizingMaskIntoConstraints = false

        for v in [bar, sep, notice, lines, status] as [NSView] { root.addSubview(v) }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            sep.topAnchor.constraint(equalTo: bar.bottomAnchor),
            sep.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            notice.topAnchor.constraint(equalTo: sep.bottomAnchor),
            notice.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            notice.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            lines.topAnchor.constraint(equalTo: notice.bottomAnchor),
            lines.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            lines.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            status.topAnchor.constraint(equalTo: lines.bottomAnchor),
            status.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            status.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        if binary { notice.show("글자 파일이 아닌 것 같습니다. 읽을 수 없는 바이트는 ·로 바꿔 보여 줍니다.") }
        NotificationCenter.default.addObserver(self, selector: #selector(applyPrefs), name: Prefs.changed, object: nil)
        startScan()
        watch()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(lines)
    }

    @objc private func applyPrefs() { lines.applyFont() }

    private func lineText(_ n: Int) -> String {
        var s = index.lineText(n, encoding: encoding)
        if s.unicodeScalars.contains(where: { $0.value < 32 && $0.value != 9 }) {
            s = String(String.UnicodeScalarView(s.unicodeScalars.map { $0.value < 32 && $0.value != 9 ? "·" : $0 }))
        }
        return s.replacingOccurrences(of: "\t", with: "    ")
    }

    // MARK: 색인

    private func startScan() {
        if scanning { rescanNeeded = true; return }
        scanning = true
        let job = self.job
        let idx = index
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            idx.scan(progress: {
                DispatchQueue.main.async { self?.progressTick(final: false) }
            }, isCancelled: { job.cancelled })
            DispatchQueue.main.async {
                guard let self, self.job === job else { return }
                self.scanning = false
                self.progressTick(final: true)
                if self.rescanNeeded {
                    self.rescanNeeded = false
                    self.index.reader.refreshSize()
                    self.startScan()
                }
            }
        }
    }

    private func progressTick(final: Bool) {
        let now = Date()
        if !final && now.timeIntervalSince(lastProgressUI) < 0.15 { return }
        lastProgressUI = now
        let c = index.lineCount
        if c != displayedCount {
            let old = displayedCount
            displayedCount = c
            if old > 0 { lines.invalidateLine(old - 1) }
            lines.setLineCount(c)
            if follow.state == .on, c > 0 { lines.scroll(toTop: c) }
            if followPaused, old > 0, c > old { newLinesWhilePaused += c - old }
        } else if final, c > 0 {
            lines.invalidateLine(c - 1)
        }
        if let top = pendingTop, top < c {
            pendingTop = nil
            lines.scroll(toTop: top)
        }
        if index.isDone {
            lines.emptyText = index.reader.size == 0 ? "빈 파일입니다" : nil
        }
        updateStatus()
    }

    private func updateStatus() {
        let size = index.reader.size
        let counting = !index.isDone && size > 0
        var parts: [String] = []
        if let sel = lines.selection {
            parts.append(sel.count > 1 ? "\(sel.count.formatted())줄 선택" : "줄 \((sel.lowerBound + 1).formatted())")
        }
        parts.append((counting ? "약 " : "") + "\(displayedCount.formatted())줄")
        parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
        parts.append(binary ? "바이너리" : TextCodec.name(encoding))
        parts.append("읽기 전용")
        if follow.state == .on {
            parts.append("따라가는 중")
        } else if followPaused {
            parts.append(newLinesWhilePaused > 0
                ? "따라가기 멈춤, 새 줄 +\(newLinesWhilePaused.formatted()) (⌘↓로 다시)"
                : "따라가기 멈춤 (⌘↓로 다시)")
        }
        status.setProgress(counting ? Double(index.scannedBytes) / Double(size) : nil)
        status.set(parts)
    }

    // MARK: 따라가기

    private func userScrolled() {
        if follow.state == .on, !lines.isAtBottom {
            follow.state = .off
            followPaused = true
            newLinesWhilePaused = 0
            updateStatus()
        } else if followPaused, lines.isAtBottom {
            follow.state = .on
            followPaused = false
            newLinesWhilePaused = 0
            updateStatus()
        }
    }

    @objc private func followToggled(_ sender: Any?) {
        followPaused = false
        newLinesWhilePaused = 0
        if follow.state == .on, displayedCount > 0 { lines.scroll(toTop: displayedCount) }
        updateStatus()
    }

    // MARK: 파일 감시(로그처럼 계속 커지는 파일)

    private func watch() {
        source?.cancel()
        source = nil
        guard let url = fileURL else { return }
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
            eventMask: [.write, .extend, .delete, .rename], queue: .main)
        src.setEventHandler { [weak self, weak src] in
            guard let self, let src else { return }
            self.fileEvent(src.data)
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    private func fileEvent(_ e: DispatchSource.FileSystemEvent) {
        if e.contains(.delete) || e.contains(.rename) {
            source?.cancel()
            source = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.reopen() }
            return
        }
        let old = index.reader.size
        let new = index.reader.refreshSize()
        if new < old {
            reopen()
        } else if new > old {
            index.invalidateCache()
            startScan()
        }
    }

    private func reopen() {
        guard let url = fileURL else { return }
        guard let reader = FileReader(path: url.path) else {
            if !missing {
                missing = true
                notice.show("파일이 없어졌습니다. 같은 이름으로 다시 생기면 이어서 읽습니다.")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in self?.reopen() }
            return
        }
        let keepTop = lines.topLine
        let wasMissing = missing
        missing = false
        job.cancelled = true
        job = ScanJob()
        scanning = false
        rescanNeeded = false
        index = LineIndex(reader: reader)
        displayedCount = 0
        if follow.state != .on, keepTop > 0 { pendingTop = keepTop }
        lines.setLineCount(0)
        lines.invalidateLines()
        notice.show(wasMissing ? "파일이 다시 생겨서 새로 읽었습니다." : "파일이 새로 만들어지거나 줄어들어 처음부터 다시 읽었습니다.",
                    autoHide: 6)
        startScan()
        watch()
    }

    private func copySelection() {
        guard let sel = lines.selection else { return }
        if sel.count > 200_000 {
            showError("너무 많은 줄을 골랐습니다", "한 번에 20만 줄까지 복사할 수 있습니다.")
            return
        }
        var out: [String] = []
        out.reserveCapacity(sel.count)
        for r in sel { out.append(index.lineText(r, encoding: encoding, maxBytes: 1 << 20)) }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(out.joined(separator: "\n"), forType: .string)
    }

    // MARK: 찾기·줄 이동

    private var searching = false

    private func setResult(_ s: String, busy: Bool = false) {
        searching = busy
        result.stringValue = s
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    @objc private func searchEntered(_ sender: Any?) {
        let q = searchField.stringValue
        lines.highlight = q
        if q.isEmpty {
            searchJob.cancelled = true
            searchJob = ScanJob()
            lines.currentMatchLine = nil
            setResult("")
            return
        }
        let back = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
        runSearch(forward: !back)
    }

    @objc private func navClicked(_ sender: NSSegmentedControl) {
        runSearch(forward: sender.selectedSegment == 1)
    }

    /// 대소문자 무시는 영문 바이트가 늘 영문인 인코딩(UTF-8·Latin-1)에서만 쓴다.
    /// CP949·Shift_JIS 둘째 바이트나 UTF-16 에서는 다른 글자를 같은 글자로 잘못 맞출 수 있다.
    private var ignoreCaseActive: Bool {
        Prefs.ignoreCase && [String.Encoding.utf8, .ascii, .isoLatin1, .windowsCP1252].contains(encoding)
    }

    @objc private func toggleIgnoreCase(_ sender: Any?) {
        Prefs.ignoreCase.toggle()
        lines.ignoreCase = ignoreCaseActive
    }

    /// Esc: 찾는 중이면 멈춘다
    override func cancelOperation(_ sender: Any?) {
        guard searching else { return }
        searchJob.cancelled = true
        setResult("찾기 멈춤")
    }

    private func runSearch(forward: Bool) {
        let q = searchField.stringValue
        lines.highlight = q
        guard !q.isEmpty else { view.window?.makeFirstResponder(searchField); return }
        guard let needle = q.data(using: encoding) else {
            setResult("이 인코딩으로 찾을 수 없는 글자")
            NSSound.beep()
            return
        }
        searchJob.cancelled = true
        let job = ScanJob()
        searchJob = job
        let idx = index
        let ignore = ignoreCaseActive
        var fwd: Int? = nil, bwd: Int? = nil
        if let c = lines.cursor, let r = idx.lineRange(c) {
            if forward { fwd = r.upperBound } else { bwd = r.lowerBound }
        } else if forward {
            fwd = 0
        }
        setResult("찾는 중", busy: true)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let hit = idx.search(needle, forwardFrom: fwd, backwardFrom: bwd, ignoreCase: ignore, cancel: { job.cancelled })
            let line = hit.map { idx.line(forOffset: $0.0) }
            DispatchQueue.main.async {
                guard let self, self.searchJob === job else { return }
                if let line, let hit {
                    if line >= self.displayedCount { self.displayedCount = idx.lineCount; self.lines.setLineCount(self.displayedCount) }
                    self.lines.currentMatchLine = line
                    self.lines.select(line)
                    if self.follow.state == .on, !self.lines.isAtBottom {
                        self.follow.state = .off
                        self.followPaused = true
                        self.newLinesWhilePaused = 0
                    }
                    self.setResult(hit.1 ? (forward ? "처음부터 다시 찾음" : "끝에서부터 다시 찾음") : "줄 \((line + 1).formatted())")
                } else if job.cancelled {
                    self.setResult("찾기 멈춤")
                } else {
                    self.lines.currentMatchLine = nil
                    self.setResult("찾는 내용 없음")
                    NSSound.beep()
                }
                self.updateStatus()
            }
        }
    }

    @objc func memoFind(_ sender: Any?) { view.window?.makeFirstResponder(searchField) }
    @objc func memoFindNext(_ sender: Any?) { runSearch(forward: true) }
    @objc func memoFindPrevious(_ sender: Any?) { runSearch(forward: false) }
    @objc func goToLine(_ sender: Any?) { view.window?.makeFirstResponder(lineField) }

    @objc private func lineEntered(_ sender: Any?) {
        let s = lineField.stringValue.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")
        guard let n = Int(s), displayedCount > 0 else { return }
        if n > displayedCount {
            setResult("마지막 줄은 \(displayedCount.formatted())")
        } else if n < 1 {
            setResult("첫 줄로 이동")
        }
        lines.select(min(max(1, n), displayedCount) - 1)
        userScrolled()
        view.window?.makeFirstResponder(lines)
    }

    @objc func reopenWithEncoding(_ sender: NSMenuItem) {
        guard sender.tag < TextCodec.choices.count else { return }
        encoding = TextCodec.choices[sender.tag].enc
        lines.ignoreCase = ignoreCaseActive
        lines.invalidateLines()
        updateStatus()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(reopenWithEncoding(_:)) {
            item.state = item.tag < TextCodec.choices.count && TextCodec.choices[item.tag].enc == encoding ? .on : .off
        } else if item.action == #selector(toggleIgnoreCase(_:)) {
            item.state = Prefs.ignoreCase ? .on : .off
            item.title = ignoreCaseActive || !Prefs.ignoreCase ? "대소문자 무시" : "대소문자 무시 (이 인코딩에서는 안 됨)"
        }
        return true
    }

    // MARK: TabContent

    func makeState() -> TabState {
        let top = isViewLoaded ? lines.topLine : (pendingTop ?? 0)
        return TabState(id: tabID, path: fileURL?.path, untitledName: nil, dirty: false, encoding: encoding.rawValue,
                        bom: false, lineEnding: LineEnding.lf.rawValue, selection: 0, topLine: max(0, top), large: true)
    }

    func flushBuffer(sync: Bool) {}
    func confirmClose() -> Bool { true }
    func didClosePermanently() {
        job.cancelled = true
        searchJob.cancelled = true
        source?.cancel()
        source = nil
    }
    func checkExternalChange() {}
}
