import AppKit
import UniformTypeIdentifiers

/// 그림 파일(png·jpg·gif 등)은 글자 대신 그림으로 보여 준다.
final class ImageViewController: NSViewController, TabContent {

    /// 그림으로 열 파일인지. svg는 글자로 고칠 일이 많아 편집기로 연다.
    static func handles(_ url: URL) -> Bool {
        guard let t = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return t.conforms(to: .image) && !t.conforms(to: .svg)
    }

    let tabID: String
    let fileURL: URL?
    var onTitleChange: (() -> Void)?
    var isDirty: Bool { false }
    var displayName: String { fileURL?.lastPathComponent ?? "?" }
    var subtitle: String {
        fileURL.map { ($0.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath } ?? ""
    }

    private let scroll = NSScrollView()
    private let imageView = NSImageView()
    private let status = StatusBar(frame: .zero)
    private let empty = NSTextField(labelWithString: "")
    private var pixelSize = NSSize.zero
    private var fileSize = 0
    private var modified: Date?
    /// 창 크기에 맞춰 보는 중인지(직접 확대·축소하면 풀린다)
    private var fitting = true
    private var wheelMonitor: Any?

    init?(url: URL, tabID: String) {
        self.tabID = tabID
        self.fileURL = url
        super.init(nibName: nil, bundle: nil)
        guard load() else { return nil }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        NotificationCenter.default.removeObserver(self)
        if let m = wheelMonitor { NSEvent.removeMonitor(m) }
    }

    @discardableResult
    private func load() -> Bool {
        guard let url = fileURL, let img = NSImage(contentsOf: url), img.isValid else { return false }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        fileSize = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        modified = attrs?[.modificationDate] as? Date
        // 레티나 dpi 정보와 관계없이 실제 픽셀 크기로 보여 준다
        if let rep = img.representations.max(by: { $0.pixelsWide < $1.pixelsWide }), rep.pixelsWide > 0 {
            pixelSize = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
            img.size = pixelSize
        } else {
            pixelSize = img.size
        }
        imageView.image = img
        imageView.frame = NSRect(origin: .zero, size: pixelSize)
        return true
    }

    override func loadView() {
        let root = NSView(frame: NSRect(origin: .zero, size: Style.defaultWindowSize()))

        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.animates = true
        imageView.isEditable = false
        let clip = CenteringClipView()
        scroll.contentView = clip
        scroll.documentView = imageView
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.02
        scroll.maxMagnification = 32
        scroll.drawsBackground = true
        scroll.backgroundColor = .underPageBackgroundColor
        scroll.translatesAutoresizingMaskIntoConstraints = false

        for v in [scroll, status] as [NSView] { root.addSubview(v) }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            status.topAnchor.constraint(equalTo: scroll.bottomAnchor),
            status.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            status.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        // ⌘+휠로 확대·축소(마우스 위치 기준). 마우스 휠은 한 칸에 1.25배, 트랙패드는 부드럽게
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            guard let self, e.modifierFlags.contains(.command), let win = self.view.window, e.window === win,
                  self.scroll.bounds.contains(self.scroll.convert(e.locationInWindow, from: nil)) else { return e }
            var d = e.scrollingDeltaY
            if e.isDirectionInvertedFromDevice { d = -d }
            guard d != 0 else { return nil }
            let f: CGFloat = e.hasPreciseScrollingDeltas ? 1 + max(-0.2, min(0.2, d * 0.005)) : (d > 0 ? 1.25 : 0.8)
            self.setZoom(self.scroll.magnification * f, at: e.locationInWindow)
            return nil
        }
        NotificationCenter.default.addObserver(self, selector: #selector(zoomChanged), name: NSScrollView.didEndLiveMagnifyNotification, object: scroll)
        NotificationCenter.default.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: scroll)
        scroll.postsFrameChangedNotifications = true
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if fitting { fit() }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if fitting { fit() }
        view.window?.makeFirstResponder(scroll)
    }

    /// 창 안에 다 보이게. 작은 그림은 키우지 않는다.
    private func fit() {
        guard pixelSize.width > 0, pixelSize.height > 0 else { return }
        let avail = scroll.contentSize
        guard avail.width > 0, avail.height > 0 else { return }
        let m = min(1, min(avail.width / pixelSize.width, avail.height / pixelSize.height))
        if abs(scroll.magnification - m) > 0.0001 { scroll.magnification = max(scroll.minMagnification, m) }
        updateStatus()
    }

    @objc private func resized() { if fitting { fit() } }
    @objc private func zoomChanged() { fitting = false; updateStatus() }

    /// at: 창 좌표(⌘+휠일 때 마우스 위치). 없으면 가운데 기준
    private func setZoom(_ m: CGFloat, at point: NSPoint? = nil) {
        fitting = false
        let c = point.map { scroll.contentView.convert($0, from: nil) }
            ?? NSPoint(x: scroll.contentView.bounds.midX, y: scroll.contentView.bounds.midY)
        scroll.setMagnification(min(scroll.maxMagnification, max(scroll.minMagnification, m)), centeredAt: c)
        updateStatus()
    }

    // 보기 메뉴의 글자 크게·작게·기본 크기를 그림에서는 확대·축소·실제 크기로 쓴다
    @objc func biggerFont(_ sender: Any?) { setZoom(scroll.magnification * 1.25) }
    @objc func smallerFont(_ sender: Any?) { setZoom(scroll.magnification / 1.25) }
    @objc func resetFont(_ sender: Any?) {
        if fitting || abs(scroll.magnification - 1) > 0.001 { setZoom(1) } else { fitting = true; fit() }
    }

    private func updateStatus() {
        var parts = ["\(Int(pixelSize.width)) × \(Int(pixelSize.height)) 픽셀",
                     "\(Int((scroll.magnification * 100).rounded()))%" + (fitting ? " (창에 맞춤)" : "")]
        parts.append(ByteCountFormatter.string(fromByteCount: Int64(fileSize), countStyle: .file))
        if let ext = fileURL?.pathExtension, !ext.isEmpty { parts.append(ext.uppercased()) }
        parts.append("⌘+ ⌘- 또는 ⌘+휠 확대·축소, ⌘0 실제 크기·창에 맞춤")
        status.set(parts)
    }

    // MARK: TabContent

    func makeState() -> TabState {
        TabState(id: tabID, path: fileURL?.path, untitledName: nil, dirty: false, encoding: String.Encoding.utf8.rawValue,
                 bom: false, lineEnding: LineEnding.lf.rawValue, selection: 0, topLine: 0, large: false)
    }

    func flushBuffer(sync: Bool) {}
    func confirmClose() -> Bool { true }
    func didClosePermanently() {
        if let m = wheelMonitor { NSEvent.removeMonitor(m); wheelMonitor = nil }
    }

    /// 창으로 돌아왔을 때 파일이 바뀌었으면 다시 읽는다
    func checkExternalChange() {
        guard let url = fileURL else { return }
        let m = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        guard let m, m != modified, load() else { return }
        if fitting { fit() } else { updateStatus() }
    }
}

/// 그림이 창보다 작으면 가운데에 둔다
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposed)
        guard let doc = documentView else { return r }
        if r.width > doc.frame.width { r.origin.x = (doc.frame.width - r.width) / 2 }
        if r.height > doc.frame.height { r.origin.y = (doc.frame.height - r.height) / 2 }
        return r
    }
}
