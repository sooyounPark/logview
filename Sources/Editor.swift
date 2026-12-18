import AppKit

/// 왼쪽 줄 번호
final class LineNumberRuler: NSRulerView {
    weak var textView: NSTextView?
    private(set) var lineStarts: [Int] = [0]
    private var stale = true
    private var digits = 0

    init(textView: NSTextView, scrollView: NSScrollView) {
        self.textView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 40
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(redraw),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    }

    required init(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    @objc private func redraw() { needsDisplay = true }

    func invalidate() { stale = true; needsDisplay = true }

    func ensure() {
        guard stale, let tv = textView else { return }
        stale = false
        let s = tv.string as NSString
        let len = s.length
        var starts = [0]
        starts.reserveCapacity(max(16, lineStarts.count))
        let chunk = 1 << 16
        var buf = [unichar](repeating: 0, count: chunk)
        var pos = 0
        while pos < len {
            let n = min(chunk, len - pos)
            s.getCharacters(&buf, range: NSRange(location: pos, length: n))
            for i in 0..<n where buf[i] == 10 { starts.append(pos + i + 1) }
            pos += n
        }
        lineStarts = starts
        let d = max(3, String(starts.count).count)
        if d != digits {
            digits = d
            let w = ("8" as NSString).size(withAttributes: [.font: labelFont]).width
            ruleThickness = ceil(CGFloat(d) * w + 14)
        }
    }

    var lineCount: Int { ensure(); return lineStarts.count }

    /// 글자 위치 → 줄 번호(0부터)
    func line(forChar c: Int) -> Int {
        ensure()
        var lo = 0, hi = lineStarts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineStarts[mid] <= c { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    func rangeOfLine(_ i: Int) -> NSRange {
        ensure()
        let i = min(max(0, i), lineStarts.count - 1)
        let start = lineStarts[i]
        let end = i + 1 < lineStarts.count ? lineStarts[i + 1] - 1 : (textView?.string as NSString?)?.length ?? start
        return NSRange(location: start, length: max(0, end - start))
    }

    private var labelFont: NSFont { .monospacedDigitSystemFont(ofSize: max(9, Prefs.fontSize - 2), weight: .regular) }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
        ensure()
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.maxX - 1, y: rect.minY, width: 1, height: rect.height).fill()

        let attrs: [NSAttributedString.Key: Any] = [.font: labelFont, .foregroundColor: NSColor.tertiaryLabelColor]
        let len = (tv.string as NSString).length
        let visible = tv.visibleRect
        let glyphs = lm.glyphRange(forBoundingRect: visible, in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var i = line(forChar: chars.location)
        let inset = tv.textContainerOrigin.y
        let selLine = line(forChar: tv.selectedRange().location)
        while i < lineStarts.count {
            let start = lineStarts[i]
            if start > NSMaxRange(chars) && start != len { break }
            var r: NSRect
            if start >= len {
                if len > 0 && !(tv.string as NSString).hasSuffix("\n") { break }
                r = lm.extraLineFragmentRect
                if r == .zero && len > 0 { break }
            } else {
                r = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: start), effectiveRange: nil)
            }
            let y = convert(NSPoint(x: 0, y: r.minY + inset), from: tv).y
            let label = String(i + 1) as NSString
            var a = attrs
            if i == selLine { a[.foregroundColor] = NSColor.secondaryLabelColor }
            let size = label.size(withAttributes: a)
            let fontH = tv.font.map { lm.defaultLineHeight(for: $0) } ?? size.height
            label.draw(at: NSPoint(x: bounds.maxX - size.width - 7, y: y + (fontH - size.height) / 2), withAttributes: a)
            if start >= len { break }
            i += 1
        }
    }
}

/// 파일을 끌어다 놓으면 경로를 글자로 넣는 대신 새 탭으로 연다
final class DropTextView: NSTextView {
    private var droppingFiles = false
    private var dropOp: NSDragOperation = []

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        // 파일 URL 이 하나라도 있으면 글자로 넣지 않는다. 전부 폴더면 아무것도 안 한다.
        droppingFiles = hasFileURLs(sender)
        guard droppingFiles else { return super.draggingEntered(sender) }
        dropOp = droppedFileURLs(sender).isEmpty ? [] : .copy
        return dropOp
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        droppingFiles ? dropOp : super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        if droppingFiles { droppingFiles = false } else { super.draggingExited(sender) }
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        droppingFiles ? true : super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard droppingFiles else { return super.performDragOperation(sender) }
        openDroppedFiles(sender)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        if droppingFiles { droppingFiles = false } else { super.concludeDragOperation(sender) }
    }
}

func hasFileURLs(_ info: NSDraggingInfo) -> Bool {
    info.draggingPasteboard.canReadObject(forClasses: [NSURL.self],
        options: [.urlReadingFileURLsOnly: true])
}

func droppedFileURLs(_ info: NSDraggingInfo) -> [URL] {
    let urls = (info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
        options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    // 폴더는 열 수 없으니 뺀다(여러 개 놓을 때 오류 창이 줄줄이 뜨지 않게)
    return urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true }
}

func openDroppedFiles(_ info: NSDraggingInfo) {
    let urls = droppedFileURLs(info)
    // 끌기가 끝난 뒤에 연다(빈 새 문서 탭이 열린 파일로 바뀌며 닫힐 수 있음)
    DispatchQueue.main.async { for u in urls { AppDelegate.shared.openFile(u) } }
}

final class EditorViewController: NSViewController, TabContent, NSTextViewDelegate, MemoFindActions {
    let tabID: String
    private(set) var fileURL: URL?
    var untitledName: String
    var encoding: String.Encoding
    var bom: Bool
    var lineEnding: LineEnding
    private var savedMTime: Date?
    private(set) var isDirty: Bool { didSet { if oldValue != isDirty { onTitleChange?() } } }
    var onTitleChange: (() -> Void)?

    private var initialText: String
    private var initialSelection: Int
    private let storage = NSTextStorage()
    private(set) var textView: NSTextView!
    private var scrollView: NSScrollView!
    private var ruler: LineNumberRuler!
    private let status = NSTextField(labelWithString: "")
    private var bufferTimer: Timer?
    private var askingExternal = false

    init(tabID: String, fileURL: URL?, untitledName: String, text: String, encoding: String.Encoding,
         bom: Bool, lineEnding: LineEnding, dirty: Bool, selection: Int) {
        self.tabID = tabID
        self.fileURL = fileURL
        self.untitledName = untitledName
        self.initialText = text
        self.encoding = encoding
        self.bom = bom
        self.lineEnding = lineEnding
        self.isDirty = dirty
        self.initialSelection = selection
        self.savedMTime = fileURL.flatMap(fileMTime)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { NotificationCenter.default.removeObserver(self) }

    var displayName: String { fileURL?.lastPathComponent ?? untitledName }

    var subtitle: String {
        fileURL.map { ($0.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath } ?? "저장 안 한 새 문서"
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 960, height: 680))

        let lm = NSLayoutManager()
        lm.allowsNonContiguousLayout = true
        storage.addLayoutManager(lm)
        let tc = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        tc.widthTracksTextView = true
        lm.addTextContainer(tc)
        let tv = DropTextView(frame: .zero, textContainer: tc)
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.textContainerInset = NSSize(width: 6, height: 6)
        tv.drawsBackground = true
        tv.backgroundColor = .textBackgroundColor
        tv.textColor = .textColor
        textView = tv

        let sv = NSScrollView()
        sv.documentView = tv
        sv.hasVerticalScroller = true
        sv.borderType = .noBorder
        sv.translatesAutoresizingMaskIntoConstraints = false
        scrollView = sv

        tv.string = initialText
        initialText = ""

        ruler = LineNumberRuler(textView: tv, scrollView: sv)
        sv.verticalRulerView = ruler
        sv.hasVerticalRuler = true
        sv.rulersVisible = true

        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(sv)
        root.addSubview(line)
        root.addSubview(status)
        NSLayoutConstraint.activate([
            sv.topAnchor.constraint(equalTo: root.topAnchor),
            sv.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sv.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            line.topAnchor.constraint(equalTo: sv.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            status.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 3),
            status.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            status.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -10),
            status.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -4),
        ])
        view = root

        applyPrefs()
        tv.delegate = self
        let len = (tv.string as NSString).length
        tv.setSelectedRange(NSRange(location: min(max(0, initialSelection), len), length: 0))
        NotificationCenter.default.addObserver(self, selector: #selector(applyPrefs), name: Prefs.changed, object: nil)
        updateStatus()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(textView)
        textView.scrollRangeToVisible(textView.selectedRange())
    }

    @objc func applyPrefs() {
        textView.font = Prefs.font
        textView.typingAttributes[.font] = Prefs.font
        setWrap(Prefs.wrap)
        ruler.invalidate()
    }

    private func setWrap(_ on: Bool) {
        guard let tc = textView.textContainer else { return }
        if on {
            scrollView.hasHorizontalScroller = false
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            tc.widthTracksTextView = true
            tc.containerSize = NSSize(width: scrollView.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
            textView.frame.size.width = scrollView.contentSize.width
        } else {
            scrollView.hasHorizontalScroller = true
            tc.widthTracksTextView = false
            tc.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            textView.isHorizontallyResizable = true
            textView.autoresizingMask = []
        }
        textView.needsDisplay = true
    }

    // MARK: 변경 추적

    func textDidChange(_ notification: Notification) {
        isDirty = fileURL != nil ? true : !textView.string.isEmpty
        ruler.invalidate()
        updateStatus()
        bufferTimer?.invalidate()
        bufferTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in
            self?.flushBuffer(sync: false)
            AppDelegate.shared.scheduleSessionSave()
        }
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        updateStatus()
        ruler.needsDisplay = true
    }

    func flushBuffer(sync: Bool) {
        bufferTimer?.invalidate()
        bufferTimer = nil
        guard isViewLoaded else { return }
        if isDirty {
            SessionStore.shared.writeBuffer(tabID, textView.string, sync: sync)
        } else {
            SessionStore.shared.removeBuffer(tabID)
        }
    }

    private func updateStatus() {
        guard isViewLoaded else { return }
        let sel = textView.selectedRange()
        let line = ruler.line(forChar: sel.location)
        let col = sel.location - ruler.lineStarts[line] + 1
        var parts = ["줄 \(line + 1), 칸 \(col)"]
        if sel.length > 0 { parts.append("\(sel.length.formatted())자 선택") }
        parts.append("\(ruler.lineCount.formatted())줄")
        parts.append(TextCodec.name(encoding) + (bom ? " (BOM)" : ""))
        parts.append(lineEnding.label)
        parts.append(isDirty ? "수정됨 · 자동 보관 중" : "저장됨")
        status.stringValue = parts.joined(separator: "  ·  ")
    }

    func makeState() -> TabState {
        TabState(id: tabID, path: fileURL?.path, untitledName: fileURL == nil ? untitledName : nil, dirty: isDirty,
                 encoding: encoding.rawValue, bom: bom, lineEnding: lineEnding.rawValue,
                 selection: isViewLoaded ? textView.selectedRange().location : initialSelection,
                 topLine: 0, large: false)
    }

    // MARK: 저장

    @objc func saveDocument(_ sender: Any?) { _ = save() }
    @objc func saveDocumentAs(_ sender: Any?) { _ = saveAs() }

    func save() -> Bool {
        guard let url = fileURL else { return saveAs() }
        return write(to: url)
    }

    func saveAs() -> Bool {
        let p = NSSavePanel()
        p.nameFieldStringValue = fileURL?.lastPathComponent ?? untitledName + ".txt"
        if let d = fileURL?.deletingLastPathComponent() { p.directoryURL = d }
        p.isExtensionHidden = false
        guard p.runModal() == .OK, let url = p.url else { return false }
        guard write(to: url) else { return false }
        fileURL = url
        savedMTime = fileMTime(url)
        onTitleChange?()
        updateStatus()
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        AppDelegate.shared.scheduleSessionSave()
        return true
    }

    private func write(to url: URL) -> Bool {
        var data = TextCodec.encode(textView.string, encoding: encoding, bom: bom, lineEnding: lineEnding)
        if data == nil {
            let a = NSAlert()
            a.messageText = "\(TextCodec.name(encoding))(으)로는 저장할 수 없는 글자가 있습니다."
            a.informativeText = "UTF-8로 바꿔서 저장할까요?"
            a.addButton(withTitle: "UTF-8로 저장")
            a.addButton(withTitle: "취소")
            guard a.runModal() == .alertFirstButtonReturn else { return false }
            encoding = .utf8
            bom = false
            data = TextCodec.encode(textView.string, encoding: .utf8, bom: false, lineEnding: lineEnding)
        }
        guard let d = data else { return false }
        do {
            try d.write(to: url, options: .atomic)
        } catch {
            do { try d.write(to: url) } catch {
                showError("저장하지 못했습니다", error.localizedDescription)
                return false
            }
        }
        savedMTime = fileMTime(url)
        isDirty = false
        SessionStore.shared.removeBuffer(tabID)
        updateStatus()
        AppDelegate.shared.scheduleSessionSave()
        return true
    }

    func confirmClose() -> Bool {
        guard isDirty else { return true }
        let a = NSAlert()
        a.messageText = "‘\(displayName)’의 변경 내용을 저장할까요?"
        a.informativeText = "저장하지 않으면 변경 내용이 사라집니다."
        a.addButton(withTitle: "저장")
        a.addButton(withTitle: "취소")
        a.addButton(withTitle: "저장 안 함")
        switch a.runModal() {
        case .alertFirstButtonReturn: return save()
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    func didClosePermanently() {
        bufferTimer?.invalidate()
        SessionStore.shared.removeBuffer(tabID)
    }

    // MARK: 디스크에서 다시 읽기

    func checkExternalChange() {
        guard let url = fileURL, !askingExternal, let m = fileMTime(url), m != savedMTime else { return }
        if !isDirty {
            reload(encoding: encoding)
            return
        }
        askingExternal = true
        defer { askingExternal = false }
        let a = NSAlert()
        a.messageText = "‘\(displayName)’ 파일이 다른 곳에서 바뀌었습니다."
        a.informativeText = "디스크의 내용으로 다시 읽을까요? 다시 읽으면 여기서 고친 내용은 사라집니다."
        a.addButton(withTitle: "그대로 두기")
        a.addButton(withTitle: "다시 읽기")
        if a.runModal() == .alertSecondButtonReturn { reload(encoding: encoding) } else { savedMTime = m }
    }

    private func reload(encoding override: String.Encoding?) {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return }
        let dec = TextCodec.decode(data, override: override)
        let sel = textView.selectedRange().location
        textView.string = dec.text
        encoding = dec.encoding
        bom = dec.bom
        lineEnding = dec.lineEnding
        savedMTime = fileMTime(url)
        isDirty = false
        textView.undoManager?.removeAllActions()
        SessionStore.shared.removeBuffer(tabID)
        ruler.invalidate()
        textView.setSelectedRange(NSRange(location: min(sel, (dec.text as NSString).length), length: 0))
        updateStatus()
    }

    @objc func revertDocumentToSaved(_ sender: Any?) {
        guard fileURL != nil else { return }
        if isDirty {
            let a = NSAlert()
            a.messageText = "저장한 내용으로 되돌릴까요?"
            a.informativeText = "여기서 고친 내용은 사라집니다."
            a.addButton(withTitle: "되돌리기")
            a.addButton(withTitle: "취소")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        reload(encoding: encoding)
    }

    @objc func reopenWithEncoding(_ sender: NSMenuItem) {
        guard fileURL != nil, sender.tag < TextCodec.choices.count else { return }
        if isDirty {
            let a = NSAlert()
            a.messageText = "다른 인코딩으로 다시 읽을까요?"
            a.informativeText = "여기서 고친 내용은 사라집니다."
            a.addButton(withTitle: "다시 읽기")
            a.addButton(withTitle: "취소")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        reload(encoding: TextCodec.choices[sender.tag].enc)
    }

    @objc func setSaveEncoding(_ sender: NSMenuItem) {
        guard sender.tag < TextCodec.choices.count else { return }
        encoding = TextCodec.choices[sender.tag].enc
        bom = false
        isDirty = true
        updateStatus()
        flushBuffer(sync: false)
    }

    @objc func setLineEnding(_ sender: NSMenuItem) {
        lineEnding = sender.tag == 1 ? .crlf : .lf
        isDirty = true
        updateStatus()
        flushBuffer(sync: false)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(reopenWithEncoding(_:)):
            return fileURL != nil
        case #selector(revertDocumentToSaved(_:)):
            return fileURL != nil
        case #selector(setSaveEncoding(_:)):
            item.state = item.tag < TextCodec.choices.count && TextCodec.choices[item.tag].enc == encoding ? .on : .off
            return true
        case #selector(setLineEnding(_:)):
            item.state = (item.tag == 1) == (lineEnding == .crlf) ? .on : .off
            return true
        default:
            return true
        }
    }

    // MARK: 찾기·줄 이동

    private func finder(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        textView.performTextFinderAction(item)
    }

    @objc func memoFind(_ sender: Any?) { finder(.showFindInterface) }
    @objc func memoFindNext(_ sender: Any?) { finder(.nextMatch) }
    @objc func memoFindPrevious(_ sender: Any?) { finder(.previousMatch) }
    @objc func memoReplace(_ sender: Any?) { finder(.showReplaceInterface) }
    @objc func memoUseSelection(_ sender: Any?) { finder(.setSearchString) }

    @objc func goToLine(_ sender: Any?) {
        guard let n = askLineNumber(maxLine: ruler.lineCount) else { return }
        let r = ruler.rangeOfLine(n - 1)
        view.window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: r.location, length: 0))
        textView.scrollRangeToVisible(r)
        textView.showFindIndicator(for: r.length > 0 ? r : NSRange(location: r.location, length: 0))
    }
}
