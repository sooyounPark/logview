import AppKit
import Quartz
import UniformTypeIdentifiers

/// 오피스 문서(pptx·xlsx·docx 등)는 macOS 미리 보기(Finder 스페이스바와 같은 Quick Look)로 보기만 한다.
/// PowerPoint·Excel·Word 를 띄우지 않아 가볍다. 고칠 때는 위쪽 버튼으로 원래 앱에서 연다.
final class OfficeViewController: NSViewController, TabContent {

    static let extensions: Set<String> = ["pptx", "ppt", "pptm", "ppsx", "xlsx", "xls", "xlsm", "docx", "doc", "docm",
                                          "key", "numbers", "pages", "odt", "ods", "odp", "rtf"]

    /// 미리 보기로 열 파일인지
    static func handles(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    let tabID: String
    let fileURL: URL?
    var onTitleChange: (() -> Void)?
    var isDirty: Bool { false }
    var displayName: String { fileURL?.lastPathComponent ?? "?" }
    var subtitle: String {
        fileURL.map { ($0.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath } ?? ""
    }

    private var preview: QLPreviewView?
    private let status = StatusBar(frame: .zero)
    private let openButton = NSButton(title: "", target: nil, action: nil)
    private var fileSize = 0
    private var modified: Date?
    /// 이 파일을 열 수 있는 다른 앱(로그뷰 제외). 고칠 때 쓴다
    private var editorApp: URL?

    init?(url: URL, tabID: String) {
        self.tabID = tabID
        self.fileURL = url
        super.init(nibName: nil, bundle: nil)
        guard FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        readAttrs()
        editorApp = Self.otherApp(for: url)
    }

    required init?(coder: NSCoder) { fatalError() }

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
        let note = NSTextField(labelWithString: "미리 보기 - 보기만 됩니다")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.translatesAutoresizingMaskIntoConstraints = false
        openButton.bezelStyle = .rounded
        openButton.controlSize = .small
        openButton.font = .systemFont(ofSize: 11)
        openButton.target = self
        openButton.action = #selector(openInApp(_:))
        openButton.translatesAutoresizingMaskIntoConstraints = false
        if let app = editorApp {
            let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
            openButton.title = "\(name)에서 열어 고치기"
            openButton.keyEquivalent = "e"
            openButton.keyEquivalentModifierMask = [.command, .shift]
            openButton.toolTip = "⇧⌘E"
        } else {
            openButton.title = "고칠 앱 없음"
            openButton.isEnabled = false
        }
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        for v in [note, openButton, line] as [NSView] { bar.addSubview(v) }

        let content: NSView
        if let pv = QLPreviewView(frame: .zero, style: .normal) {
            pv.autostarts = true
            pv.shouldCloseWithWindow = false
            preview = pv
            content = pv
        } else {
            let msg = NSTextField(labelWithString: "이 Mac 에서는 미리 보기를 쓸 수 없습니다.")
            msg.alignment = .center
            content = msg
        }
        content.translatesAutoresizingMaskIntoConstraints = false

        for v in [bar, content, status] as [NSView] { root.addSubview(v) }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 30),
            note.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 10),
            note.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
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
        updateStatus()
    }

    // 미리 보기는 창에 붙은 뒤에 파일을 줘야 그려진다
    override func viewDidAppear() {
        super.viewDidAppear()
        guard let pv = preview, let url = fileURL else { return }
        if (pv.previewItem as? NSURL) as URL? != url { pv.previewItem = url as NSURL }
        else { pv.refreshPreviewItem() }
    }

    @objc func openInApp(_ sender: Any?) {
        guard let url = fileURL, let app = editorApp else { return }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, err in
            if let err { DispatchQueue.main.async { NSAlert(error: err).runModal() } }
        }
    }

    private func updateStatus() {
        var parts = [ByteCountFormatter.string(fromByteCount: Int64(fileSize), countStyle: .file)]
        if let ext = fileURL?.pathExtension, !ext.isEmpty { parts.append(ext.uppercased()) }
        parts.append("미리 보기")
        status.set(parts)
    }

    // MARK: TabContent

    func makeState() -> TabState {
        TabState(id: tabID, path: fileURL?.path, untitledName: nil, dirty: false, encoding: String.Encoding.utf8.rawValue,
                 bom: false, lineEnding: LineEnding.lf.rawValue, selection: 0, topLine: 0, large: false)
    }

    func flushBuffer(sync: Bool) {}
    func confirmClose() -> Bool { true }
    func didClosePermanently() { preview?.close() }

    /// 창으로 돌아왔을 때 파일이 바뀌었으면(원래 앱에서 고쳐 저장) 다시 그린다
    func checkExternalChange() {
        guard let url = fileURL else { return }
        let m = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        guard let m, m != modified else { return }
        readAttrs()
        preview?.previewItem = url as NSURL
        preview?.refreshPreviewItem()
        updateStatus()
    }
}
