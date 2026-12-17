import AppKit

/// 줄 수와 상관없이 화면에 보이는 줄만 그리는 보기. (기본 표 컨트롤은 줄 수에 비례해 메모리를 씀)
final class LinesView: NSView {
    var provider: (Int) -> String = { _ in "" }
    var onSelectionChange: (() -> Void)?
    var onCopy: (() -> Void)?

    private(set) var lineCount = 0
    private(set) var topLine = 0
    private var xOffset: CGFloat = 0
    private var pendingScrollY: CGFloat = 0
    private(set) var anchor: Int?
    private(set) var cursor: Int?
    var highlight = "" { didSet { if oldValue != highlight { needsDisplay = true } } }

    private let vScroller = NSScroller()
    private let hScroller = NSScroller()
    private var cache: [Int: String] = [:]
    private var maxChars = 0
    private var font = Prefs.font
    private var numFont = Prefs.font
    private(set) var rowHeight: CGFloat = 17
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
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }

    private var sw: CGFloat { NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) }
    private var textHeight: CGFloat { max(0, bounds.height - sw) }
    var visibleRows: Int { max(1, Int(textHeight / rowHeight)) }
    private var maxTop: Int { max(0, lineCount - visibleRows) }
    private var contentWidth: CGFloat { gutter + 12 + CGFloat(maxChars) * charWidth * 1.8 }
    private var viewWidth: CGFloat { max(0, bounds.width - sw) }

    func applyFont() {
        font = Prefs.font
        numFont = .monospacedDigitSystemFont(ofSize: max(9, Prefs.fontSize - 1), weight: .regular)
        rowHeight = ceil(NSLayoutManager().defaultLineHeight(for: font)) + 2
        charWidth = ("M" as NSString).size(withAttributes: [.font: font]).width
        updateGutter()
        updateScrollers()
        needsDisplay = true
    }

    private func updateGutter() {
        let digits = max(4, String(max(1, lineCount)).count)
        gutter = ceil(CGFloat(digits) * ("8" as NSString).size(withAttributes: [.font: numFont]).width + 16)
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
        updateScrollers()
        needsDisplay = true
    }

    func invalidateLines() {
        cache.removeAll()
        needsDisplay = true
    }

    /// 마지막 줄은 자라고 있을 수 있어 캐시에서 뺀다
    func invalidateLine(_ n: Int) {
        cache.removeValue(forKey: n)
        needsDisplay = true
    }

    private func updateScrollers() {
        if lineCount <= visibleRows {
            vScroller.knobProportion = 1
            vScroller.doubleValue = 0
            vScroller.isEnabled = false
        } else {
            vScroller.isEnabled = true
            vScroller.knobProportion = max(0.02, CGFloat(visibleRows) / CGFloat(lineCount))
            vScroller.doubleValue = Double(topLine) / Double(maxTop)
        }
        let cw = contentWidth
        if cw <= viewWidth {
            hScroller.isEnabled = false
            hScroller.knobProportion = 1
            xOffset = 0
        } else {
            hScroller.isEnabled = true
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
            scroll(toTop: topLine + lines)
        }
        if dx != 0 {
            xOffset = min(max(0, contentWidth - viewWidth), max(0, xOffset - dx))
            updateScrollers()
            needsDisplay = true
        }
    }

    private func text(_ n: Int) -> String {
        if let s = cache[n] { return s }
        let s = provider(n)
        cache[n] = s
        let c = (s as NSString).length
        if c > maxChars { maxChars = min(c, 120_000); updateScrollers() }
        return s
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        let w = viewWidth
        NSColor.separatorColor.setFill()
        NSRect(x: gutter, y: 0, width: 1, height: textHeight).fill()

        let isKey = window?.firstResponder === self && window?.isKeyWindow == true
        let selColor = isKey ? NSColor.selectedTextBackgroundColor : NSColor.unemphasizedSelectedTextBackgroundColor
        let sel = selection
        let numAttrs: [NSAttributedString.Key: Any] = [.font: numFont, .foregroundColor: NSColor.tertiaryLabelColor]
        let textAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.textColor]
        let maxVisibleChars = Int((xOffset + w) / charWidth) + 20
        let numH = ("8" as NSString).size(withAttributes: numAttrs).height
        let textClip = NSRect(x: gutter + 1, y: 0, width: max(0, w - gutter - 1), height: textHeight)

        for i in 0...visibleRows {
            let n = topLine + i
            if n >= lineCount { break }
            let y = CGFloat(i) * rowHeight
            if y > textHeight { break }
            if let sel, sel.contains(n) {
                selColor.setFill()
                NSRect(x: 0, y: y, width: w, height: rowHeight).fill()
            }
            let num = String(n + 1) as NSString
            let nw = num.size(withAttributes: numAttrs).width
            num.draw(at: NSPoint(x: gutter - nw - 7, y: y + (rowHeight - numH) / 2), withAttributes: numAttrs)

            var s = text(n)
            let ns = s as NSString
            if ns.length > maxVisibleChars { s = ns.substring(to: maxVisibleChars) }
            let a = NSMutableAttributedString(string: s, attributes: textAttrs)
            if !highlight.isEmpty {
                let ss = s as NSString
                var r = ss.range(of: highlight)
                while r.location != NSNotFound {
                    a.addAttribute(.backgroundColor, value: NSColor.findHighlightColor, range: r)
                    a.addAttribute(.foregroundColor, value: NSColor.black, range: r)
                    let next = NSMaxRange(r)
                    r = ss.range(of: highlight, range: NSRange(location: next, length: ss.length - next))
                }
            }
            NSGraphicsContext.saveGraphicsState()
            textClip.clip()
            a.draw(at: NSPoint(x: gutter + 8 - xOffset, y: y + 1))
            NSGraphicsContext.restoreGraphicsState()
        }
        // 오른쪽 아래 모서리
        NSColor.windowBackgroundColor.setFill()
        NSRect(x: bounds.width - sw, y: bounds.height - sw, width: sw, height: sw).fill()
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
        if p.y < 0 { scroll(toTop: topLine - 1) } else if p.y > textHeight { scroll(toTop: topLine + 1) }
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
    }

    override func moveUp(_ sender: Any?) { move(-1, extend: false) }
    override func moveDown(_ sender: Any?) { move(1, extend: false) }
    override func moveUpAndModifySelection(_ sender: Any?) { move(-1, extend: true) }
    override func moveDownAndModifySelection(_ sender: Any?) { move(1, extend: true) }
    override func pageUp(_ sender: Any?) { move(-visibleRows, extend: false) }
    override func pageDown(_ sender: Any?) { move(visibleRows, extend: false) }
    override func pageUpAndModifySelection(_ sender: Any?) { move(-visibleRows, extend: true) }
    override func pageDownAndModifySelection(_ sender: Any?) { move(visibleRows, extend: true) }
    override func scrollPageUp(_ sender: Any?) { scroll(toTop: topLine - visibleRows) }
    override func scrollPageDown(_ sender: Any?) { scroll(toTop: topLine + visibleRows) }
    override func moveToBeginningOfDocument(_ sender: Any?) { move(-Int.max / 2, extend: false) }
    override func moveToEndOfDocument(_ sender: Any?) { move(Int.max / 2, extend: false) }
    override func scrollToBeginningOfDocument(_ sender: Any?) { scroll(toTop: 0) }
    override func scrollToEndOfDocument(_ sender: Any?) { scroll(toTop: maxTop) }
    override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) { move(-Int.max / 2, extend: true) }
    override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) { move(Int.max / 2, extend: true) }
    override func moveLeft(_ sender: Any?) { xOffset = max(0, xOffset - charWidth * 4); updateScrollers(); needsDisplay = true }
    override func moveRight(_ sender: Any?) { xOffset = min(max(0, contentWidth - viewWidth), xOffset + charWidth * 4); updateScrollers(); needsDisplay = true }

    override func selectAll(_ sender: Any?) {
        guard lineCount > 0 else { return }
        anchor = 0
        cursor = lineCount - 1
        needsDisplay = true
        onSelectionChange?()
    }

    @objc func copy(_ sender: Any?) { onCopy?() }
}

/// 큰 파일 전용 읽기 화면. 보이는 줄만 그때그때 읽는다.
final class LargeFileViewController: NSViewController, TabContent, MemoFindActions {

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
    private var message = ""
    private let binary: Bool

    private let lines = LinesView(frame: .zero)
    private let searchField = NSSearchField()
    private let lineField = NSTextField()
    private let follow = NSButton(checkboxWithTitle: "끝까지 따라가기", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")

    var onTitleChange: (() -> Void)?
    var isDirty: Bool { false }
    var displayName: String { fileURL?.lastPathComponent ?? "?" }
    var subtitle: String {
        let dir = fileURL.map { ($0.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath } ?? ""
        return "대용량 읽기 전용 · " + dir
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
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 960, height: 680))

        searchField.placeholderString = "찾기 — Enter: 다음"
        searchField.sendsWholeSearchString = true
        searchField.target = self
        searchField.action = #selector(searchEntered(_:))
        let prev = NSButton(title: "◀ 이전", target: self, action: #selector(memoFindPrevious(_:)))
        let next = NSButton(title: "다음 ▶", target: self, action: #selector(memoFindNext(_:)))
        lineField.placeholderString = "줄 번호"
        lineField.target = self
        lineField.action = #selector(lineEntered(_:))
        follow.target = self
        follow.action = #selector(followToggled(_:))
        let goLabel = NSTextField(labelWithString: "이동")
        goLabel.textColor = .secondaryLabelColor

        let bar = NSStackView(views: [searchField, prev, next, NSView(), goLabel, lineField, follow])
        bar.orientation = .horizontal
        bar.spacing = 8
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        bar.translatesAutoresizingMaskIntoConstraints = false
        searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        lineField.widthAnchor.constraint(equalToConstant: 100).isActive = true

        lines.translatesAutoresizingMaskIntoConstraints = false
        lines.provider = { [weak self] n in self?.lineText(n) ?? "" }
        lines.onSelectionChange = { [weak self] in self?.updateStatus() }
        lines.onCopy = { [weak self] in self?.copySelection() }

        let sep1 = NSBox(); sep1.boxType = .separator; sep1.translatesAutoresizingMaskIntoConstraints = false
        let sep2 = NSBox(); sep2.boxType = .separator; sep2.translatesAutoresizingMaskIntoConstraints = false
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.translatesAutoresizingMaskIntoConstraints = false

        for v in [bar, sep1, lines, sep2, status] as [NSView] { root.addSubview(v) }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            sep1.topAnchor.constraint(equalTo: bar.bottomAnchor),
            sep1.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sep1.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            lines.topAnchor.constraint(equalTo: sep1.bottomAnchor),
            lines.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            lines.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            sep2.topAnchor.constraint(equalTo: lines.bottomAnchor),
            sep2.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sep2.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            status.topAnchor.constraint(equalTo: sep2.bottomAnchor, constant: 3),
            status.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            status.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -10),
            status.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -4),
        ])
        view = root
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
        } else if final, c > 0 {
            lines.invalidateLine(c - 1)
        }
        if let top = pendingTop, top < c {
            pendingTop = nil
            lines.scroll(toTop: top)
        }
        updateStatus()
    }

    private func updateStatus() {
        let size = index.reader.size
        var parts = ["\(displayedCount.formatted())줄", ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)]
        parts.append(binary ? "바이너리 파일(글자로 보기)" : TextCodec.name(encoding))
        parts.append("읽기 전용")
        if !index.isDone && size > 0 {
            let pct = Int(Double(index.scannedBytes) / Double(size) * 100)
            parts.append("줄 세는 중 \(pct)%")
        }
        if let sel = lines.selection {
            parts.append(sel.count > 1 ? "\(sel.count.formatted())줄 선택" : "줄 \((sel.lowerBound + 1).formatted())")
        }
        if !message.isEmpty { parts.append(message) }
        status.stringValue = parts.joined(separator: "  ·  ")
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
            message = "파일이 없어졌습니다"
            updateStatus()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in self?.reopen() }
            return
        }
        job.cancelled = true
        job = ScanJob()
        scanning = false
        rescanNeeded = false
        index = LineIndex(reader: reader)
        displayedCount = 0
        message = ""
        lines.setLineCount(0)
        lines.invalidateLines()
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

    @objc private func searchEntered(_ sender: Any?) {
        lines.highlight = searchField.stringValue
        if !searchField.stringValue.isEmpty { runSearch(forward: true) }
    }

    private func runSearch(forward: Bool) {
        let q = searchField.stringValue
        lines.highlight = q
        guard !q.isEmpty else { view.window?.makeFirstResponder(searchField); return }
        guard let needle = q.data(using: encoding) else { NSSound.beep(); return }
        searchJob.cancelled = true
        let job = ScanJob()
        searchJob = job
        let idx = index
        var fwd: Int? = nil, bwd: Int? = nil
        if let c = lines.cursor, let r = idx.lineRange(c) {
            if forward { fwd = r.upperBound } else { bwd = r.lowerBound }
        } else if forward {
            fwd = 0
        }
        message = "찾는 중…"
        updateStatus()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let hit = idx.search(needle, forwardFrom: fwd, backwardFrom: bwd, cancel: { job.cancelled })
            let line = hit.map { idx.line(forOffset: $0.0) }
            DispatchQueue.main.async {
                guard let self, self.searchJob === job else { return }
                if let line, let hit {
                    self.message = hit.1 ? (forward ? "처음부터 다시 찾음" : "끝에서부터 다시 찾음") : ""
                    if line >= self.displayedCount { self.displayedCount = idx.lineCount; self.lines.setLineCount(self.displayedCount) }
                    self.lines.select(line)
                } else {
                    self.message = job.cancelled ? "" : "‘\(q)’ 없음"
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
        lines.select(min(max(1, n), displayedCount) - 1)
        view.window?.makeFirstResponder(lines)
    }

    @objc private func followToggled(_ sender: Any?) {
        if follow.state == .on, displayedCount > 0 { lines.scroll(toTop: displayedCount) }
    }

    @objc func reopenWithEncoding(_ sender: NSMenuItem) {
        guard sender.tag < TextCodec.choices.count else { return }
        encoding = TextCodec.choices[sender.tag].enc
        lines.invalidateLines()
        updateStatus()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(reopenWithEncoding(_:)) {
            item.state = item.tag < TextCodec.choices.count && TextCodec.choices[item.tag].enc == encoding ? .on : .off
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
