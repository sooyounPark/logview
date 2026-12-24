import AppKit
import Quartz
import WebKit
import UniformTypeIdentifiers

/// 오피스 문서(pptx·xlsx·docx 등)는 macOS 미리 보기(Finder 스페이스바와 같은 Quick Look)로 본다.
/// PowerPoint·Excel·Word 를 띄우지 않아 가볍다. 크게 고칠 때는 위쪽 버튼으로 원래 앱에서 연다.
/// Word(docx)는 "글자 고치기"로 바꾸면 문단 글자를 고쳐 저장할 수 있다(표·그림·서식은 그대로 둠, Docx.swift).
final class OfficeViewController: NSViewController, TabContent, NSSearchFieldDelegate {

    static let extensions: Set<String> = ["pptx", "ppt", "pptm", "ppsx", "xlsx", "xls", "xlsm", "docx", "doc", "docm",
                                          "key", "numbers", "pages", "odt", "ods", "odp", "rtf"]

    /// 미리 보기로 열 파일인지
    static func handles(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    let tabID: String
    let fileURL: URL?
    var onTitleChange: (() -> Void)?
    private(set) var isDirty = false { didSet { if oldValue != isDirty { onTitleChange?(); updateStatus() } } }
    var displayName: String { fileURL?.lastPathComponent ?? "?" }
    var subtitle: String {
        fileURL.map { ($0.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath } ?? ""
    }

    private var preview: QLPreviewView?
    private let status = StatusBar(frame: .zero)
    private let openButton = NSButton(title: "", target: nil, action: nil)
    private let note = NSTextField(labelWithString: "")
    private let searchField = NSSearchField()
    /// 입력하는 대로 찾기: 마지막 글자 뒤 잠깐 기다렸다 찾는다
    private var typeTimer: Timer?
    /// 마지막으로 찾은 말(같은 말이면 입력만으로는 다음으로 넘기지 않음)
    private var lastQuery = ""
    /// 슬라이드 찾기: 마지막으로 찾은 말·쪽·몇 번째
    private var slideFind: (query: String, page: Int, index: Int, count: Int)?
    private var modeSwitch: NSSegmentedControl?
    private var previewHost = NSView()
    private let zoomSeg = NSSegmentedControl(labels: ["−", "100%", "+"], trackingMode: .momentary, target: nil, action: nil)
    /// 슬라이드(PDF) 미리 보기의 배율. 미리 보기가 알려 주지 않아 직접 센다(1 = 창 너비에 맞춤)
    private var pdfZoom: CGFloat = 1
    private var magnifyMonitor: Any?
    private var fileSize = 0
    private var modified: Date?
    /// 이 파일을 열 수 있는 다른 앱(로그뷰 제외). 크게 고칠 때 쓴다
    private var editorApp: URL?

    // Word 글자 고치기
    private let isDocx: Bool
    private var docx: DocxDocument?
    private var editView: DocxEditView?
    private var editing = false
    private var bufferTimer: Timer?
    private var backedUp = false
    private var message = ""

    private var bufferURL: URL { SessionStore.shared.buffers.appendingPathComponent(tabID + ".docx") }

    init?(url: URL, tabID: String) {
        self.tabID = tabID
        self.fileURL = url
        self.isDocx = url.pathExtension.lowercased() == "docx"
        super.init(nibName: nil, bundle: nil)
        guard FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        readAttrs()
        editorApp = Self.otherApp(for: url)
        if isDocx {
            // 저장 안 하고 껐던 고친 내용이 있으면 이어서
            if FileManager.default.fileExists(atPath: bufferURL.path), let d = try? DocxDocument(url: bufferURL) {
                docx = d; isDirty = true; editing = true
            } else {
                editing = UserDefaults.standard.string(forKey: "docxMode") == "edit"
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        bufferTimer?.invalidate()
        if let m = magnifyMonitor { NSEvent.removeMonitor(m) }
        typeTimer?.invalidate()
    }

    /// 로그뷰가 아닌 앱 중 이 파일을 열 앱. Microsoft 앱 → Apple 앱 → 그 밖 순서
    static func otherApp(for url: URL) -> URL? {
        let me = Bundle.main.bundleIdentifier ?? "local.memopad"
        let apps = NSWorkspace.shared.urlsForApplications(toOpen: url).filter { Bundle(url: $0)?.bundleIdentifier != me }
        func id(_ u: URL) -> String { Bundle(url: u)?.bundleIdentifier ?? "" }
        return apps.first { id($0).hasPrefix("com.microsoft.") }
            ?? apps.first { id($0).hasPrefix("com.apple.iWork") || id($0).hasPrefix("com.apple.Keynote") || id($0).hasPrefix("com.apple.Numbers") || id($0).hasPrefix("com.apple.Pages") }
            ?? apps.first { id($0) != "com.apple.Preview" && id($0) != "com.apple.TextEdit" }
            ?? apps.first
    }

    private func readAttrs() {
        guard let url = fileURL else { return }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        fileSize = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        modified = attrs?[.modificationDate] as? Date
    }

    override func loadView() {
        let root = NSView(frame: NSRect(origin: .zero, size: Style.defaultWindowSize()))

        let bar = NSView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        note.translatesAutoresizingMaskIntoConstraints = false
        openButton.bezelStyle = .rounded
        openButton.controlSize = .small
        openButton.font = .systemFont(ofSize: 11)
        openButton.target = self
        openButton.action = #selector(openInApp(_:))
        openButton.translatesAutoresizingMaskIntoConstraints = false
        if let app = editorApp {
            let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
            openButton.title = "\(name)에서 열기"
            openButton.keyEquivalent = "e"
            openButton.keyEquivalentModifierMask = [.command, .shift]
            openButton.toolTip = "표·그림·서식까지 고칠 때 (⇧⌘E)"
        } else {
            openButton.title = "고칠 앱 없음"
            openButton.isEnabled = false
        }
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        zoomSeg.controlSize = .small
        zoomSeg.font = .systemFont(ofSize: 11)
        zoomSeg.target = self
        zoomSeg.action = #selector(zoomClicked(_:))
        zoomSeg.setToolTip("축소 (⌘-)", forSegment: 0)
        zoomSeg.setToolTip("원래 크기 (⌘0)", forSegment: 1)
        zoomSeg.setToolTip("확대 (⌘+)", forSegment: 2)
        zoomSeg.setWidth(44, forSegment: 1)
        zoomSeg.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholderString = "미리 보기에서 찾기"
        searchField.controlSize = .small
        searchField.font = .systemFont(ofSize: 11)
        searchField.sendsWholeSearchString = true
        searchField.sendsSearchStringImmediately = false
        searchField.target = self
        searchField.action = #selector(searchEntered(_:))
        searchField.delegate = self
        searchField.isHidden = true
        searchField.translatesAutoresizingMaskIntoConstraints = false
        for v in [note, searchField, zoomSeg, openButton, line] as [NSView] { bar.addSubview(v) }

        var leading = bar.leadingAnchor
        var leadGap: CGFloat = 10
        if isDocx {
            let seg = NSSegmentedControl(labels: ["미리 보기", "글자 고치기"], trackingMode: .selectOne, target: self, action: #selector(modeChanged(_:)))
            seg.controlSize = .small
            seg.font = .systemFont(ofSize: 11)
            seg.selectedSegment = editing ? 1 : 0
            seg.setToolTip("Word 와 똑같이 보기", forSegment: 0)
            seg.setToolTip("문단 글자를 고쳐 저장(⌘S). 표·그림·서식은 그대로 둡니다", forSegment: 1)
            seg.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(seg)
            NSLayoutConstraint.activate([
                seg.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 8),
                seg.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            ])
            modeSwitch = seg
            leading = seg.trailingAnchor
            leadGap = 10
        }

        if let pv = QLPreviewView(frame: .zero, style: .normal) {
            pv.autostarts = true
            pv.shouldCloseWithWindow = false
            preview = pv
            previewHost = pv
        } else {
            let msg = NSTextField(labelWithString: "이 Mac 에서는 미리 보기를 쓸 수 없습니다.")
            msg.alignment = .center
            previewHost = msg
        }
        previewHost.translatesAutoresizingMaskIntoConstraints = false
        let content = FocusView()
        content.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(previewHost)
        pin(previewHost, to: content)

        for v in [bar, content, status] as [NSView] { root.addSubview(v) }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 30),
            note.leadingAnchor.constraint(equalTo: leading, constant: leadGap),
            searchField.leadingAnchor.constraint(equalTo: leading, constant: leadGap),
            searchField.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            searchField.widthAnchor.constraint(equalToConstant: 240),
            note.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            note.trailingAnchor.constraint(lessThanOrEqualTo: zoomSeg.leadingAnchor, constant: -8),
            zoomSeg.trailingAnchor.constraint(equalTo: openButton.leadingAnchor, constant: -8),
            zoomSeg.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            openButton.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -8),
            openButton.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            line.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            content.topAnchor.constraint(equalTo: bar.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            status.topAnchor.constraint(equalTo: content.bottomAnchor),
            status.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            status.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        // ⌘+휠은 확대·축소로 쓰고, 트랙패드 두 손가락 벌리기·오므리기도 배율 표시에 반영
        magnifyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.magnify, .scrollWheel]) { [weak self] e in
            guard let self else { return e }
            if e.type == .scrollWheel { return self.commandScrolled(e) ? nil : e }
            self.pinched(e)
            return e
        }
        if editing { showEditor() } else { updateStatus() }
    }

    private func pin(_ v: NSView, to p: NSView) {
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: p.topAnchor), v.bottomAnchor.constraint(equalTo: p.bottomAnchor),
            v.leadingAnchor.constraint(equalTo: p.leadingAnchor), v.trailingAnchor.constraint(equalTo: p.trailingAnchor),
        ])
    }

    // 미리 보기는 창에 붙은 뒤에 파일을 줘야 그려진다
    override func viewDidAppear() {
        super.viewDidAppear()
        if editing { view.window?.makeFirstResponder(editView?.textView); return }
        loadPreview()
        if let host = previewHost.superview { view.window?.makeFirstResponder(host) }
    }

    private func loadPreview() {
        guard let pv = preview, let url = fileURL, pv.window != nil else { return }
        if (pv.previewItem as? NSURL) as URL? != url { pv.previewItem = url as NSURL }
        else { pv.refreshPreviewItem() }
        pdfZoom = 1
        updateStatus()
        // 미리 보기는 조금 뒤에 그려지므로 배율 표시를 한 번 더
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.updateStatus() }
    }

    // MARK: 확대·축소 (보기 메뉴 ⌘+ ⌘- ⌘0, 위쪽 [− 100% +], 트랙패드 벌리기)
    // 미리 보기는 엑셀·워드처럼 웹 화면(WKWebView)으로 그리거나, 파워포인트처럼 슬라이드(PDF) 층으로 그린다.
    // 웹 화면은 magnification 으로, 슬라이드는 트랙패드 벌리기와 같은 이벤트를 보내 확대한다(창 너비보다 작게는 안 됨).

    private static func descendant(of v: NSView, where test: (NSView) -> Bool) -> NSView? {
        if test(v) { return v }
        for s in v.subviews { if let r = descendant(of: s, where: test) { return r } }
        return nil
    }
    private var webView: WKWebView? {
        preview.flatMap { Self.descendant(of: $0) { $0 is WKWebView } } as? WKWebView
    }
    private var slideView: NSView? {
        preview.flatMap { Self.descendant(of: $0) { NSStringFromClass(type(of: $0)).contains("PDFContainer") } }
    }

    /// 지금 배율(1 = 기본). 아직 그려지기 전이면 nil
    private var zoomLevel: CGFloat? {
        if let wk = webView { return wk.magnification }
        if slideView != nil { return pdfZoom }
        return nil
    }

    /// 웹 화면 확대 단계
    private static let webSteps: [CGFloat] = [0.25, 0.33, 0.5, 0.67, 0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4, 5]

    private func zoom(_ dir: Int, at point: NSPoint? = nil, quiet: Bool = false) {
        guard !editing else {
            // 글자 고치기 화면에서는 원래대로 글자 크기
            switch dir { case 1: AppDelegate.shared.biggerFont(nil); case -1: AppDelegate.shared.smallerFont(nil); default: AppDelegate.shared.resetFont(nil) }
            return
        }
        if let wk = webView {
            wk.allowsMagnification = true
            let now = wk.magnification
            let m: CGFloat = dir == 0 ? 1
                : dir > 0 ? (Self.webSteps.first { $0 > now + 0.01 } ?? now)
                : (Self.webSteps.last { $0 < now - 0.01 } ?? now)
            if abs(m - now) < 0.001 { if !quiet { NSSound.beep() }; return }
            wk.setMagnification(m, centeredAt: center(of: wk, at: point))
        } else if let sv = slideView {
            let target: CGFloat = dir == 0 ? 1 : min(5, max(1, pdfZoom + 0.25 * CGFloat(dir)))
            if target == pdfZoom { if !quiet { NSSound.beep() }; return }
            // 줄일 때 넉넉히 빼면 창 너비에 맞춤에서 멈춘다
            sendMagnify(to: sv, amount: target == 1 ? -100 : target - pdfZoom, at: point)
            pdfZoom = target
        } else {
            NSSound.beep()
            return
        }
        updateStatus()
    }

    /// 트랙패드로 부드럽게 ⌘+스크롤할 때: 조금씩 계속 바꾼다(amount 0.1 = 약 10%)
    private func zoomSmooth(_ amount: CGFloat, at point: NSPoint) {
        if let wk = webView {
            wk.allowsMagnification = true
            let m = min(5, max(0.25, wk.magnification * (1 + amount)))
            guard abs(m - wk.magnification) > 0.0001 else { return }
            wk.setMagnification(m, centeredAt: center(of: wk, at: point))
        } else if let sv = slideView {
            let target = min(5, max(1, pdfZoom * (1 + amount)))
            guard abs(target - pdfZoom) > 0.0001 else { return }
            sendMagnify(to: sv, amount: target == 1 ? -100 : target - pdfZoom, at: point)
            pdfZoom = target
        } else { return }
        updateStatus()
    }

    /// 확대 기준점(창 좌표 → 그 보기 좌표). 없으면 가운데
    private func center(of v: NSView, at point: NSPoint?) -> NSPoint {
        point.map { v.convert($0, from: nil) } ?? NSPoint(x: v.bounds.midX, y: v.bounds.midY)
    }

    /// ⌘ 를 누른 채 휠·트랙패드로 스크롤하면 확대·축소(마우스가 있는 곳 기준). 처리했으면 true
    private func commandScrolled(_ e: NSEvent) -> Bool {
        guard e.modifierFlags.contains(.command), !editing, let win = view.window, e.window === win,
              let pv = preview, !previewHost.isHidden,
              pv.bounds.contains(pv.convert(e.locationInWindow, from: nil)) else { return false }
        var d = e.scrollingDeltaY
        if e.isDirectionInvertedFromDevice { d = -d }   // 손가락·휠을 위로 밀면 확대
        guard d != 0 else { return true }
        if e.hasPreciseScrollingDeltas {
            zoomSmooth(max(-0.2, min(0.2, d * 0.005)), at: e.locationInWindow)
        } else {
            zoom(d > 0 ? 1 : -1, at: e.locationInWindow, quiet: true)   // 마우스 휠 한 칸 = 한 단계
        }
        return true
    }

    /// 트랙패드 벌리기와 같은 이벤트를 만들어 보낸다
    private func sendMagnify(to v: NSView, amount: CGFloat, at point: NSPoint? = nil) {
        guard let win = v.window else { return }
        let inWin = point ?? v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
        let scr = win.convertPoint(toScreen: inWin)
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        for (phase, m) in [(NSEvent.Phase.began, 0.0), (.changed, Double(amount)), (.ended, 0.0)] {
            guard let cg = CGEvent(source: nil), let type = CGEventType(rawValue: 29) else { return }
            cg.type = type                                                            // 제스처
            cg.setIntegerValueField(CGEventField(rawValue: 110)!, value: 8)            // 종류: 확대
            cg.setDoubleValueField(CGEventField(rawValue: 113)!, value: m)             // 배율 변화
            cg.setIntegerValueField(CGEventField(rawValue: 132)!, value: Int64(phase.rawValue))
            cg.location = CGPoint(x: scr.x, y: top - scr.y)
            guard let e = NSEvent(cgEvent: cg), e.type == .magnify else { return }
            v.magnify(with: e)
        }
    }

    private func pinched(_ e: NSEvent) {
        guard !editing, let win = view.window, e.window === win, let pv = preview,
              pv.bounds.contains(pv.convert(e.locationInWindow, from: nil)) else { return }
        if webView == nil, slideView != nil { pdfZoom = min(5, max(1, pdfZoom + e.magnification)) }
        DispatchQueue.main.async { [weak self] in self?.updateStatus() }
    }

    @objc private func zoomClicked(_ sender: NSSegmentedControl) {
        zoom([-1, 0, 1][sender.selectedSegment])
    }
    @objc func biggerFont(_ sender: Any?) { zoom(1) }
    @objc func smallerFont(_ sender: Any?) { zoom(-1) }
    @objc func resetFont(_ sender: Any?) { zoom(0) }

    // MARK: 미리 보기 ↔ 글자 고치기

    @objc private func modeChanged(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 1 { showEditor() } else { showPreview() }
        UserDefaults.standard.set(editing ? "edit" : "preview", forKey: "docxMode")
    }

    private func showEditor() {
        guard let url = fileURL else { return }
        if docx == nil {
            do { docx = try DocxDocument(url: url) }
            catch {
                modeSwitch?.selectedSegment = 0
                editing = false
                NSAlert(error: error).runModal()
                return
            }
        }
        if editView == nil, let doc = docx {
            let ev = DocxEditView(frame: .zero)
            ev.translatesAutoresizingMaskIntoConstraints = false
            ev.onChange = { [weak self] in self?.edited() }
            ev.onBlocked = { [weak self] in
                NSSound.beep()
                self?.flash("회색 줄(그림·링크·자동 번호가 있는 줄)은 여기서 고칠 수 없어요. Word 에서 열어 고쳐 주세요.")
            }
            ev.show(doc)
            editView = ev
        }
        guard let ev = editView, let content = previewHost.superview else { return }
        previewHost.isHidden = true
        if ev.superview == nil { content.addSubview(ev); pin(ev, to: content) }
        ev.isHidden = false
        editing = true
        modeSwitch?.selectedSegment = 1
        view.window?.makeFirstResponder(ev.textView)
        updateStatus()
    }

    private func showPreview() {
        editing = false
        editView?.isHidden = true
        previewHost.isHidden = false
        modeSwitch?.selectedSegment = 0
        loadPreview()
        if let host = previewHost.superview { view.window?.makeFirstResponder(host) }
        updateStatus()
    }

    private func edited() {
        isDirty = true
        message = ""
        bufferTimer?.invalidate()
        bufferTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in self?.flushBuffer(sync: false) }
    }

    private func flash(_ s: String) {
        message = s
        updateStatus()
    }

    /// 화면 글을 원본(또는 보관본)에 반영한 새 문서를 만든다
    private func build(lines: [String], from src: URL, to dest: URL) throws {
        let d = try DocxDocument(url: src)
        try d.apply(lines: lines)
        try d.write(to: dest)
    }

    // MARK: 저장

    @objc func saveDocument(_ sender: Any?) { _ = save() }

    @discardableResult
    func save() -> Bool {
        guard isDocx, let url = fileURL, let doc = docx, let ev = editView else { return true }
        guard isDirty else { return true }
        let lines = ev.lines()
        do {
            if !backedUp { try backup(url); backedUp = true }
            try build(lines: lines, from: doc.source, to: url)
            let fresh = try DocxDocument(url: url)
            docx = fresh
            ev.show(fresh, keepPosition: true)
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
        bufferTimer?.invalidate()
        try? FileManager.default.removeItem(at: bufferURL)
        readAttrs()
        isDirty = false
        flash("저장했어요. 처음 저장 전 원본은 ~/Library/Application Support/Memopad/backups 에 있어요")
        preview?.refreshPreviewItem()
        AppDelegate.shared.scheduleSessionSave()
        return true
    }

    /// 처음 저장하기 전에 원본을 한 부 남긴다
    private func backup(_ url: URL) throws {
        let dir = SessionStore.shared.dir.appendingPathComponent("backups")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let name = url.deletingPathExtension().lastPathComponent + "-" + f.string(from: Date()) + "." + url.pathExtension
        try FileManager.default.copyItem(at: url, to: dir.appendingPathComponent(name))
    }

    @objc func openInApp(_ sender: Any?) {
        guard let url = fileURL, let app = editorApp else { return }
        if isDirty {
            let a = NSAlert()
            a.messageText = "고친 내용을 먼저 저장할까요?"
            a.informativeText = "저장하지 않으면 Word 에는 고치기 전 내용이 열립니다."
            a.addButton(withTitle: "저장하고 열기")
            a.addButton(withTitle: "취소")
            a.addButton(withTitle: "그냥 열기")
            switch a.runModal() {
            case .alertFirstButtonReturn: guard save() else { return }
            case .alertSecondButtonReturn: return
            default: break
            }
        }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, err in
            if let err { DispatchQueue.main.async { NSAlert(error: err).runModal() } }
        }
    }

    // MARK: 찾기 (편집 메뉴)

    private func finder(_ action: NSTextFinder.Action) {
        guard editing, let tv = editView?.textView else { NSSound.beep(); return }
        let item = NSMenuItem()
        item.tag = action.rawValue
        tv.performTextFinderAction(item)
    }
    @objc func memoFind(_ sender: Any?) {
        if editing { finder(.showFindInterface); return }
        note.isHidden = true
        searchField.isHidden = false
        view.window?.makeFirstResponder(searchField)
        searchField.currentEditor()?.selectAll(nil)
    }
    @objc func memoReplace(_ sender: Any?) { finder(.showReplaceInterface) }
    @objc func memoFindNext(_ sender: Any?) { editing ? finder(.nextMatch) : previewFind(backwards: false) }
    @objc func memoFindPrevious(_ sender: Any?) { editing ? finder(.previousMatch) : previewFind(backwards: true) }

    // MARK: 미리 보기에서 찾기 (⌘F·Ctrl+F, Enter 다음, ⇧Enter 이전, Esc 닫기)

    // Enter 는 아래 doCommandBy 에서 처리하므로, 여기로 오는 건 X 버튼으로 지웠을 때 등
    @objc private func searchEntered(_ sender: NSSearchField) {
        if sender.stringValue.isEmpty { clearFind() }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSSearchField) === searchField else { return }
        typeTimer?.invalidate()
        typeTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            guard let self else { return }
            let q = self.searchField.stringValue
            if q.isEmpty { self.clearFind() }
            else if q != self.lastQuery { self.previewFind(backwards: false) }
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        guard control === searchField else { return false }
        if sel == #selector(NSResponder.cancelOperation(_:)) { closeSearch(); return true }
        if sel == #selector(NSResponder.insertNewline(_:)) {
            typeTimer?.invalidate()
            previewFind(backwards: NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
            return true
        }
        return false
    }

    private func closeSearch() {
        clearFind()
        searchField.isHidden = true
        note.isHidden = false
        if let host = previewHost.superview { view.window?.makeFirstResponder(host) }
    }

    /// 칠한 것·찾던 위치를 모두 지운다
    private func clearFind() {
        typeTimer?.invalidate()
        lastQuery = ""
        if let wk = webView { webFind(wk, "", dir: 1) }
        if let sv = slideView, slideFind != nil, sv.responds(to: NSSelectorFromString("displayBundle")),
           let b = sv.value(forKey: "displayBundle") as? NSObject,
           let setHi = Self.imp(b, "setHighlightedOccurrences:", "v@:@", as: SetObj.self) {
            setHi(b, NSSelectorFromString("setHighlightedOccurrences:"), NSArray())
        }
        slideFind = nil
        flash("")
    }

    private func previewFind(backwards: Bool) {
        let q = searchField.stringValue
        guard !q.isEmpty else { memoFind(nil); return }
        lastQuery = q
        if let wk = webView {
            webFind(wk, q, dir: backwards ? -1 : 1)
        } else if let sv = slideView {
            findInSlides(sv, q, backwards: backwards)
        } else {
            NSSound.beep()
        }
    }

    // 웹 화면(엑셀·워드): 찾은 곳을 <mark> 로 칠한다. 엑셀 시트는 다른 출처의 iframe 이라
    // 시트 안에 찾기 도우미(사용자 스크립트)를 넣고 postMessage 로 주고받는다. 모두 격리된 세계(.defaultClient)에서 돈다.
    private static let findCoreJS = #"""
function lvFindCore(q, dir) {
  // 찾은 곳은 노랑, 지금 위치는 주황 <mark> 로 감싼다(미리 보기 화면에서는 CSS Highlight 가 칠해지지 않음)
  const d = document;
  const st = window.__lvFind || (window.__lvFind = { q: null, marks: [], i: -1 });
  const ALL = '#ffe14d', CUR = '#ff9632';
  function clear() {
    const parents = new Set();
    for (const m of d.querySelectorAll('mark[data-lvf]')) {
      const p = m.parentNode;
      while (m.firstChild) p.insertBefore(m.firstChild, m);
      p.removeChild(m);
      parents.add(p);
    }
    for (const p of parents) p.normalize();
    st.marks = []; st.i = -1;
  }
  function wrap(needle) {
    const nodes = [], starts = [];
    let text = '';
    const w = d.createTreeWalker(d.body || d.documentElement, NodeFilter.SHOW_TEXT, {
      acceptNode: n => /^(SCRIPT|STYLE|NOSCRIPT|TEXTAREA)$/.test(n.parentNode.nodeName) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT
    });
    for (let n; (n = w.nextNode());) { nodes.push(n); starts.push(text.length); text += n.data; }
    const low = text.toLowerCase(), hits = [];
    for (let p = low.indexOf(needle); p >= 0 && hits.length < 3000; p = low.indexOf(needle, p + needle.length)) hits.push(p);
    const at = pos => { let lo = 0, hi = nodes.length - 1; while (lo < hi) { const m = (lo + hi + 1) >> 1; if (starts[m] <= pos) lo = m; else hi = m - 1; } return lo; };
    const marks = hits.map(() => []);
    // 뒤에서부터 감싸야 앞쪽 위치가 흐트러지지 않는다
    for (let h = hits.length - 1; h >= 0; h--) {
      const s = hits[h], e = s + needle.length;
      for (let k = at(e - 1); k >= at(s); k--) {
        const node = nodes[k], a = Math.max(s, starts[k]) - starts[k], b = Math.min(e, starts[k] + node.data.length) - starts[k];
        if (b <= a) continue;
        const r = d.createRange();
        r.setStart(node, a); r.setEnd(node, b);
        const m = d.createElement('mark');
        m.setAttribute('data-lvf', '');
        m.style.background = ALL; m.style.color = '#000'; m.style.padding = '0'; m.style.borderRadius = '2px';
        r.surroundContents(m);
        marks[h].unshift(m);
      }
    }
    return marks.filter(x => x.length);
  }
  const needle = String(q || '').toLowerCase();
  if (!needle) { clear(); st.q = null; return { count: 0, index: -1 }; }
  const fresh = st.q !== needle || !st.marks.length || !st.marks[0][0].isConnected;
  if (fresh) {
    clear();
    st.q = needle;
    st.marks = wrap(needle);
    st.i = dir < 0 ? st.marks.length - 1 : 0;
  } else {
    for (const m of st.marks[st.i] || []) m.style.background = ALL;
    st.i = (st.i + dir + st.marks.length) % st.marks.length;
  }
  const cur = st.marks[st.i];
  if (cur) {
    for (const m of cur) m.style.background = CUR;
    cur[0].scrollIntoView({ block: 'center', inline: 'center' });
  }
  return { count: st.marks.length, index: st.i };
}
"""#
    private static let frameListenerJS = #"""
window.addEventListener('message', e => {
  const m = e.data && e.data.__lvFind;
  if (!m || !e.source) return;
  e.source.postMessage({ __lvFindResult: lvFindCore(m.q, m.dir) }, '*');
});
"""#
    private static let mainCallJS = #"""
const f = [...document.querySelectorAll('iframe')].find(x => x.getClientRects().length && x.contentWindow);
if (!f) return lvFindCore(q, dir);
const ask = () => new Promise(res => {
  const h = e => { if (e.data && e.data.__lvFindResult) { removeEventListener('message', h); res(e.data.__lvFindResult); } };
  addEventListener('message', h);
  f.contentWindow.postMessage({ __lvFind: { q, dir } }, '*');
  setTimeout(() => { removeEventListener("message", h); res(null); }, 400);
});
let r = await ask();
if (!r) {
  // 찾기 도우미가 아직 안 들어간 시트: 한 번 다시 읽혀서 넣는다
  await new Promise(res => { f.addEventListener('load', res, { once: true }); f.src = f.src; setTimeout(res, 4000); });
  r = await ask();
}
return r || { count: -1, index: -1 };
"""#

    private func webFind(_ wk: WKWebView, _ q: String, dir: Int) {
        let ucc = wk.configuration.userContentController
        let helper = Self.findCoreJS + "\n" + Self.frameListenerJS
        if !ucc.userScripts.contains(where: { $0.source == helper }) {
            ucc.addUserScript(WKUserScript(source: helper, injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .defaultClient))
        }
        wk.callAsyncJavaScript(Self.findCoreJS + "\n" + Self.mainCallJS, arguments: ["q": q, "dir": dir], in: nil, in: .defaultClient) { [weak self] r in
            guard let self, !q.isEmpty else { return }
            let d = (try? r.get()) as? [String: Any]
            let count = (d?["count"] as? NSNumber)?.intValue ?? -1, idx = (d?["index"] as? NSNumber)?.intValue ?? -1
            if count < 0 { self.flash("이 문서에서는 찾기를 쓸 수 없어요"); NSSound.beep() }
            else if count == 0 { self.flash("‘\(q)’ 없음"); NSSound.beep() }
            else { self.flash("‘\(q)’ \(idx + 1)/\(count) · Enter 다음, ⇧Enter 이전") }
        }
    }

    // 슬라이드(PDF) 미리 보기에는 공개된 찾기가 없어, 미리 보기 안쪽 기능을 조심스럽게(있을 때만) 쓴다
    private typealias FindFn = @convention(c) (AnyObject, Selector, NSString, UInt, UInt) -> AnyObject?
    private typealias SetUInt = @convention(c) (AnyObject, Selector, UInt) -> Void
    private typealias SetObj = @convention(c) (AnyObject, Selector, AnyObject) -> Void
    private typealias GetUInt = @convention(c) (AnyObject, Selector) -> UInt

    /// 이름과 인자 모양이 예상대로일 때만 함수를 꺼낸다(macOS 가 바뀌면 nil → 찾기만 꺼짐)
    private static func imp<T>(_ obj: NSObject, _ name: String, _ types: String, as: T.Type) -> T? {
        let sel = NSSelectorFromString(name)
        guard let m = class_getInstanceMethod(type(of: obj), sel), let enc = method_getTypeEncoding(m),
              String(cString: enc).filter({ !$0.isNumber }) == types else { return nil }
        return unsafeBitCast(method_getImplementation(m), to: T.self)
    }

    private func findInSlides(_ sv: NSView, _ q: String, backwards: Bool) {
        guard sv.responds(to: NSSelectorFromString("displayBundle")),
              let b = sv.value(forKey: "displayBundle") as? NSObject,
              let find = Self.imp(b, "findOccurrencesOfString:inPage:withOptions:", "@@:@QQ", as: FindFn.self),
              let pages = Self.imp(b, "numberOfPages", "Q@:", as: GetUInt.self),
              let setPage = Self.imp(b, "setCurrentPage:", "v@:Q", as: SetUInt.self) else {
            flash("슬라이드에서는 찾기를 쓸 수 없어요")
            NSSound.beep()
            return
        }
        let setHi = Self.imp(b, "setHighlightedOccurrences:", "v@:@", as: SetObj.self)
        let setFocus = Self.imp(b, "setFocusedOccurrenceIndex:", "v@:Q", as: SetUInt.self)
        let getPage = Self.imp(b, "currentPage", "Q@:", as: GetUInt.self)
        let n = Int(pages(b, NSSelectorFromString("numberOfPages")))
        guard n > 0 else { return }
        func hits(_ p: Int) -> NSArray {
            (find(b, NSSelectorFromString("findOccurrencesOfString:inPage:withOptions:"), q as NSString, UInt(p),
                  UInt(NSString.CompareOptions.caseInsensitive.rawValue)) as? NSArray) ?? []
        }
        // 같은 쪽 안에서 다음·이전
        if var f = slideFind, f.query == q {
            let next = f.index + (backwards ? -1 : 1)
            if next >= 0, next < f.count {
                f.index = next; slideFind = f
                setFocus?(b, NSSelectorFromString("setFocusedOccurrenceIndex:"), UInt(next))
                flash("‘\(q)’ \(f.page + 1)쪽 \(next + 1)/\(f.count)")
                return
            }
        }
        let start: Int
        if let f = slideFind, f.query == q { start = f.page + (backwards ? -1 : 1) }
        else { start = getPage.map { Int($0(b, NSSelectorFromString("currentPage"))) } ?? 0 }
        for i in 0..<n {
            let p = ((start + (backwards ? -i : i)) % n + n) % n
            let h = hits(p)
            guard h.count > 0 else { continue }
            let idx = backwards ? h.count - 1 : 0
            slideFind = (q, p, idx, h.count)
            setPage(b, NSSelectorFromString("setCurrentPage:"), UInt(p))
            setHi?(b, NSSelectorFromString("setHighlightedOccurrences:"), h)
            setFocus?(b, NSSelectorFromString("setFocusedOccurrenceIndex:"), UInt(idx))
            flash("‘\(q)’ \(p + 1)쪽 \(idx + 1)/\(h.count) · Enter 다음, ⇧Enter 이전")
            return
        }
        slideFind = nil
        setHi?(b, NSSelectorFromString("setHighlightedOccurrences:"), NSArray())
        flash("‘\(q)’ 없음")
        NSSound.beep()
    }

    private func updateStatus() {
        var parts = [ByteCountFormatter.string(fromByteCount: Int64(fileSize), countStyle: .file)]
        if let ext = fileURL?.pathExtension, !ext.isEmpty { parts.append(ext.uppercased()) }
        if editing, let doc = docx {
            parts.append(isDirty ? "수정됨 · ⌘S 저장" : "저장됨")
            let locked = doc.paras.filter(\.locked).count
            parts.append("문단 \(doc.paras.count)개" + (locked > 0 ? " · 고칠 수 없는 회색 줄 \(locked)개" : ""))
            note.stringValue = "문단 글자만 고칩니다. 표·그림·서식은 그대로"
            note.toolTip = nil
            note.textColor = .secondaryLabelColor
        } else {
            parts.append("미리 보기")
            if let z = zoomLevel { parts.append("\(Int((z * 100).rounded()))%") }
            parts.append("⌘+ ⌘- 또는 ⌘+휠 확대·축소, ⌘0 원래 크기")
            let differ = "글꼴·쪽 나눔·칸 너비가 원본과 다를 수 있어요"
            note.stringValue = isDocx && isDirty ? "미리 보기는 저장한 내용 기준이에요 · " + differ : "미리 보기라 " + differ
            note.toolTip = "macOS 미리 보기(스페이스바 훑어보기)로 그린 화면이에요. 정확한 모양은 오른쪽 '\(openButton.title)' 로 확인하세요."
            note.textColor = .systemOrange
        }
        if !message.isEmpty { parts.append(message) }
        status.set(parts)
        zoomSeg.isHidden = editing
        zoomSeg.setLabel(zoomLevel.map { "\(Int(($0 * 100).rounded()))%" } ?? "100%", forSegment: 1)
    }

    // MARK: TabContent

    func makeState() -> TabState {
        TabState(id: tabID, path: fileURL?.path, untitledName: nil, dirty: false, encoding: String.Encoding.utf8.rawValue,
                 bom: false, lineEnding: LineEnding.lf.rawValue, selection: 0, topLine: 0, large: false)
    }

    /// 저장 안 한 고친 내용을 보관(껐다 켜도 이어서). 내용은 고친 docx 한 벌
    func flushBuffer(sync: Bool) {
        guard isDocx, let doc = docx, let ev = editView else { return }
        bufferTimer?.invalidate()
        let lines = ev.lines()
        if lines == doc.paras.map(\.text), doc.source == fileURL {
            isDirty = false
            try? FileManager.default.removeItem(at: bufferURL)
            return
        }
        guard isDirty else { return }
        let src = doc.source, dest = bufferURL
        let work = { [weak self] in
            let tmp = dest.deletingLastPathComponent().appendingPathComponent(dest.lastPathComponent + ".tmp")
            try? FileManager.default.removeItem(at: tmp)
            do {
                try self?.build(lines: lines, from: src, to: tmp)
                if FileManager.default.fileExists(atPath: dest.path) { _ = try FileManager.default.replaceItemAt(dest, withItemAt: tmp) }
                else { try FileManager.default.moveItem(at: tmp, to: dest) }
            } catch { try? FileManager.default.removeItem(at: tmp) }
        }
        if sync { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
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
        try? FileManager.default.removeItem(at: bufferURL)
        preview?.close()
        if let m = magnifyMonitor { NSEvent.removeMonitor(m); magnifyMonitor = nil }
        typeTimer?.invalidate()
    }

    /// 창으로 돌아왔을 때 파일이 바뀌었으면(Word 에서 고쳐 저장) 다시 읽는다. 고치는 중이면 건드리지 않는다
    func checkExternalChange() {
        guard let url = fileURL else { return }
        let m = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        guard let m, m != modified else { return }
        readAttrs()
        if isDocx, !isDirty, let d = try? DocxDocument(url: url) {
            docx = d
            editView?.show(d, keepPosition: true)
        }
        if !editing { loadPreview() }
        updateStatus()
    }
}

/// 미리 보기 칸. 눌러 둘 수 있어야 보기 메뉴(⌘+ ⌘- ⌘0)가 이 탭으로 온다
private final class FocusView: NSView {
    override var acceptsFirstResponder: Bool { true }
}
