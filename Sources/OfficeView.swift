import AppKit
import Quartz
import UniformTypeIdentifiers

/// 오피스 문서(pptx·xlsx·docx 등)는 macOS 미리 보기(Finder 스페이스바와 같은 Quick Look)로 본다.
/// PowerPoint·Excel·Word 를 띄우지 않아 가볍다. 크게 고칠 때는 위쪽 버튼으로 원래 앱에서 연다.
/// Word(docx)는 "글자 고치기"로 바꾸면 문단 글자를 고쳐 저장할 수 있다(표·그림·서식은 그대로 둠, Docx.swift).
final class OfficeViewController: NSViewController, TabContent {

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
    private var modeSwitch: NSSegmentedControl?
    private var previewHost = NSView()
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

    deinit { bufferTimer?.invalidate() }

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
        for v in [note, openButton, line] as [NSView] { bar.addSubview(v) }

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
        let content = NSView()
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
            note.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            note.trailingAnchor.constraint(lessThanOrEqualTo: openButton.leadingAnchor, constant: -8),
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
    }

    private func loadPreview() {
        guard let pv = preview, let url = fileURL, pv.window != nil else { return }
        if (pv.previewItem as? NSURL) as URL? != url { pv.previewItem = url as NSURL }
        else { pv.refreshPreviewItem() }
    }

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
    @objc func memoFind(_ sender: Any?) { finder(.showFindInterface) }
    @objc func memoReplace(_ sender: Any?) { finder(.showReplaceInterface) }
    @objc func memoFindNext(_ sender: Any?) { finder(.nextMatch) }
    @objc func memoFindPrevious(_ sender: Any?) { finder(.previousMatch) }

    private func updateStatus() {
        var parts = [ByteCountFormatter.string(fromByteCount: Int64(fileSize), countStyle: .file)]
        if let ext = fileURL?.pathExtension, !ext.isEmpty { parts.append(ext.uppercased()) }
        if editing, let doc = docx {
            parts.append(isDirty ? "수정됨 · ⌘S 저장" : "저장됨")
            let locked = doc.paras.filter(\.locked).count
            parts.append("문단 \(doc.paras.count)개" + (locked > 0 ? " · 고칠 수 없는 회색 줄 \(locked)개" : ""))
            note.stringValue = "문단 글자만 고칩니다. 표·그림·서식은 그대로"
        } else {
            parts.append("미리 보기")
            note.stringValue = isDocx ? (isDirty ? "미리 보기는 저장한 내용 기준이에요" : "보기만 됩니다. 고치려면 '글자 고치기'") : "미리 보기 - 보기만 됩니다"
        }
        if !message.isEmpty { parts.append(message) }
        status.set(parts)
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
