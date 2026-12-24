import AppKit

final class TabWindowController: NSWindowController, NSWindowDelegate {
    let content: TabContent & NSViewController

    init(content: TabContent & NSViewController) {
        self.content = content
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: Style.defaultWindowSize()),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.contentViewController = content
        w.tabbingMode = .preferred
        w.tabbingIdentifier = "memopad"
        w.isRestorable = false
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 420, height: 260)
        super.init(window: w)
        w.delegate = self
        content.onTitleChange = { [weak self] in self?.refreshTitle() }
        refreshTitle()
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshTitle() {
        guard let w = window else { return }
        w.title = content.displayName
        w.subtitle = content.subtitle
        w.representedURL = content.fileURL
        w.isDocumentEdited = content.isDirty
        AppDelegate.shared?.scheduleSessionSave()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if AppDelegate.shared.terminating { return true }
        return content.confirmClose()
    }

    func windowWillClose(_ notification: Notification) {
        if AppDelegate.shared.terminating { return }
        AppDelegate.shared.tabClosed(self)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        AppDelegate.shared.lastActive = self
        content.checkExternalChange()
    }

    func windowDidMove(_ notification: Notification) { AppDelegate.shared.scheduleSessionSave() }
    func windowDidResize(_ notification: Notification) { AppDelegate.shared.scheduleSessionSave() }

    override func newWindowForTab(_ sender: Any?) {
        AppDelegate.shared.newUntitled(nil)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    static var shared: AppDelegate!
    static let largeThreshold = 32 << 20

    var controllers: [TabWindowController] = []
    weak var lastActive: TabWindowController?
    private(set) var terminating = false
    private var launched = false
    private var pendingURLs: [URL] = []
    private var sessionTimer: Timer?

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = true
        NSApp.mainMenu = MainMenu.build()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 윈도우 습관대로 Ctrl+F 도 찾기(⌘F 와 같음). 찾기가 없는 탭에서는 그냥 지나간다
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            guard e.modifierFlags.intersection([.command, .control, .option]) == .control,
                  e.charactersIgnoringModifiers?.lowercased() == "f",
                  NSApp.sendAction(#selector(EditorViewController.memoFind(_:)), to: nil, from: nil) else { return e }
            return nil
        }
        restoreSession()
        // 복원을 다 마친 뒤에 표시해야 960 폭 창이 여럿이어도 모두 넓어진다
        UserDefaults.standard.set(true, forKey: "frameMigrated2")
        launched = true
        let urls = pendingURLs
        pendingURLs = []
        for u in urls { openFile(u) }
        if controllers.isEmpty { newUntitled(nil) }
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if launched { for u in urls { openFile(u) } } else { pendingURLs += urls }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for c in controllers { c.content.flushBuffer(sync: true) }
        saveSessionNow()
        terminating = true
        return .terminateNow
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        (NSApp.keyWindow?.windowController as? TabWindowController)?.content.checkExternalChange()
    }

    func applicationDidResignActive(_ notification: Notification) {
        for c in controllers { c.content.flushBuffer(sync: false) }
        saveSessionNow()
    }

    // MARK: 탭 만들기

    @discardableResult
    func add(_ content: TabContent & NSViewController, after host: NSWindow?, frame: String? = nil, show: Bool = true) -> TabWindowController {
        let c = TabWindowController(content: content)
        let host = host ?? tabHost()
        controllers.append(c)
        guard let w = c.window else { return c }
        if let host, host !== w {
            // 최소화돼 있거나 다른 데스크톱(Space)에 있어도 그 창의 탭으로 붙인다(새 창으로 따로 뜨지 않게)
            if host.isMiniaturized { host.deminiaturize(nil) }
            w.setFrame(host.frame, display: false)
            host.addTabbedWindow(w, ordered: .above)
        } else if let frame {
            w.setFrame(from: frame)
            // 예전 기본 크기(960×680)로 저장돼 있으면 한 번만 새 기본 크기로 넓혀 준다
            let migrated = UserDefaults.standard.bool(forKey: "frameMigrated2")
            if !migrated && abs(w.frame.width - 960) < 1 {
                w.setContentSize(Style.defaultWindowSize())
                w.center()
            }
        } else {
            w.center()
        }
        if show { w.makeKeyAndOrderFront(nil) } else { w.orderFront(nil) }
        DispatchQueue.main.async { self.tidyTabBars() }
        scheduleSessionSave()
        return c
    }

    /// 새 탭을 붙일 창: 지금 쓰는 창 > 마지막에 쓴 창 > 아무 로그뷰 창(최소화된 것 포함)
    private func tabHost() -> NSWindow? {
        let candidates: [NSWindow?] = [NSApp.keyWindow, NSApp.mainWindow, lastActive?.window] + controllers.reversed().map { $0.window }
        for case let win? in candidates where win.windowController is TabWindowController && (win.isVisible || win.isMiniaturized) {
            // 같은 탭 묶음에서 지금 앞에 보이는 탭 창
            return win.tabGroup?.selectedWindow ?? win
        }
        return nil
    }

    private func nextUntitledName() -> String {
        let used = Set(controllers.compactMap { ($0.content as? EditorViewController).flatMap { $0.fileURL == nil ? $0.untitledName : nil } })
        if !used.contains("새 문서") { return "새 문서" }
        var n = 2
        while used.contains("새 문서 \(n)") { n += 1 }
        return "새 문서 \(n)"
    }

    @objc func newUntitled(_ sender: Any?) { newUntitled(in: nil) }

    /// 새 문서. 폴더를 주면 저장할 때 그 폴더를 먼저 보여 준다.
    func newUntitled(in dir: URL?) {
        // 빈 새 문서 하나만 있으면 새로 만들지 않고 그걸 쓴다
        if dir != nil, controllers.count == 1, let c = controllers.first,
           let e = c.content as? EditorViewController, e.fileURL == nil, !e.isDirty {
            e.saveDirectory = dir
            c.window?.makeKeyAndOrderFront(nil)
            return
        }
        let e = EditorViewController(tabID: UUID().uuidString, fileURL: nil, untitledName: nextUntitledName(), text: "",
                                     encoding: .utf8, bom: false, lineEnding: .lf, dirty: false, selection: 0)
        e.saveDirectory = dir
        add(e, after: nil)
    }

    @objc func newDocument(_ sender: Any?) { newUntitled(sender) }

    @objc func openDocument(_ sender: Any?) {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = false
        if let dir = lastActive?.content.fileURL?.deletingLastPathComponent() { p.directoryURL = dir }
        guard p.runModal() == .OK else { return }
        for u in p.urls { openFile(u) }
    }

    func openFile(_ url: URL) {
        let path = url.standardizedFileURL.path
        // 폴더를 받으면(Orca 등의 "Open in") 그 폴더에 저장할 새 문서를 연다
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
            newUntitled(in: url.standardizedFileURL)
            return
        }
        if let existing = controllers.first(where: { $0.content.fileURL?.standardizedFileURL.path == path }) {
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        guard let content = loadContent(url: url, tabID: UUID().uuidString, selection: 0, topLine: 0, encoding: nil) else {
            showError("파일을 열 수 없습니다", path)
            return
        }
        // 빈 새 문서 하나만 있으면 그 자리를 대신한다
        let blank = controllers.count == 1 ? controllers.first.flatMap { c -> TabWindowController? in
            guard let e = c.content as? EditorViewController, e.fileURL == nil, !e.isDirty else { return nil }
            return c
        } : nil
        let c = add(content, after: nil)
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        if let blank, blank !== c { blank.window?.close() }
    }

    func loadContent(url: URL, tabID: String, selection: Int, topLine: Int, encoding: String.Encoding?) -> (TabContent & NSViewController)? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        // 오피스 문서는 크기와 관계없이 macOS 미리 보기로 (Quick Look 이 알아서 나눠 읽음)
        if OfficeViewController.handles(url), let doc = OfficeViewController(url: url, tabID: tabID) { return doc }
        // 아주 큰 그림은 통째로 풀면 창이 멈추므로 예전처럼 대용량 보기로 보낸다
        if size <= AppDelegate.largeThreshold, ImageViewController.handles(url), let img = ImageViewController(url: url, tabID: tabID) { return img }
        var binary = false
        if size <= AppDelegate.largeThreshold, let h = FileHandle(forReadingAtPath: url.path) {
            binary = TextCodec.looksBinary(h.readData(ofLength: 8192))
            try? h.close()
        }
        if size > AppDelegate.largeThreshold || binary {
            return LargeFileViewController(url: url, tabID: tabID, topLine: topLine, encoding: encoding)
        }
        guard let data = try? Data(contentsOf: url) else { return nil }
        let dec = TextCodec.decode(data, override: encoding)
        return EditorViewController(tabID: tabID, fileURL: url, untitledName: "", text: dec.text, encoding: dec.encoding,
                                    bom: dec.bom, lineEnding: dec.lineEnding, dirty: false, selection: selection)
    }

    func tabClosed(_ c: TabWindowController) {
        c.content.didClosePermanently()
        controllers.removeAll { $0 === c }
        scheduleSessionSave()
        DispatchQueue.main.async { self.tidyTabBars() }
    }

    /// 탭이 하나뿐인 창은 탭 막대를 숨기고(세로 공간 절약), 둘 이상이면 보인다
    func tidyTabBars() {
        for c in controllers {
            guard let w = c.window, w.isVisible, let g = w.tabGroup else { continue }
            let want = g.windows.count > 1
            if g.isTabBarVisible != want { w.toggleTabBar(nil) }
        }
    }

    // MARK: 세션(껐다 켜도 그대로)

    private func restoreSession() {
        guard let s = SessionStore.shared.load(), !s.tabs.isEmpty else { return }
        var prev: NSWindow?
        var made: [TabWindowController?] = []
        for t in s.tabs {
            guard let content = makeContent(t) else { made.append(nil); continue }
            let c = add(content, after: prev, frame: prev == nil ? s.frame : nil, show: false)
            prev = c.window
            made.append(c)
        }
        let active = (s.active < made.count ? made[s.active] : nil) ?? made.compactMap { $0 }.last
        active?.window?.makeKeyAndOrderFront(nil)
    }

    private func makeContent(_ t: TabState) -> (TabContent & NSViewController)? {
        let enc = String.Encoding(rawValue: t.encoding)
        let url = t.path.map { URL(fileURLWithPath: $0) }
        if t.large {
            guard let url else { return nil }
            return LargeFileViewController(url: url, tabID: t.id, topLine: t.topLine, encoding: enc)
        }
        if t.dirty, let text = SessionStore.shared.readBuffer(t.id) {
            let e = EditorViewController(tabID: t.id, fileURL: url, untitledName: t.untitledName ?? "새 문서", text: text,
                                        encoding: enc, bom: t.bom, lineEnding: LineEnding(rawValue: t.lineEnding) ?? .lf,
                                        dirty: true, selection: t.selection)
            e.saveDirectory = t.saveDir.map { URL(fileURLWithPath: $0) }
            return e
        }
        guard let url else { return nil }
        return loadContent(url: url, tabID: t.id, selection: t.selection, topLine: t.topLine, encoding: enc)
    }

    func scheduleSessionSave() {
        guard launched, !terminating else { return }
        sessionTimer?.invalidate()
        sessionTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in self?.saveSessionNow() }
    }

    func saveSessionNow() {
        sessionTimer?.invalidate()
        sessionTimer = nil
        guard launched, !terminating else { return }
        var ordered: [TabWindowController] = []
        var seen = Set<ObjectIdentifier>()
        for c in controllers {
            guard let w = c.window else { continue }
            for gw in w.tabbedWindows ?? [w] {
                if let gc = controllers.first(where: { $0.window === gw }), seen.insert(ObjectIdentifier(gc)).inserted {
                    ordered.append(gc)
                }
            }
        }
        for c in controllers where seen.insert(ObjectIdentifier(c)).inserted { ordered.append(c) }
        let tabs = ordered.map { $0.content.makeState() }
        let key = (NSApp.keyWindow?.windowController as? TabWindowController) ?? lastActive
        let active = ordered.firstIndex { $0 === key } ?? 0
        let frame = ordered.first?.window?.frameDescriptor
        SessionStore.shared.save(SessionState(tabs: tabs, active: active, frame: frame))
        SessionStore.shared.prune(keep: Set(tabs.filter { $0.dirty }.map { $0.id }))
    }

    // MARK: 보기 설정

    @objc func toggleWrap(_ sender: Any?) { Prefs.wrap.toggle() }
    @objc func biggerFont(_ sender: Any?) { Prefs.fontSize += 1 }
    @objc func smallerFont(_ sender: Any?) { Prefs.fontSize -= 1 }
    @objc func resetFont(_ sender: Any?) { Prefs.fontSize = 13 }
    @objc func toggleLevelColors(_ sender: Any?) { Prefs.levelColors.toggle() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleWrap(_:)) { item.state = Prefs.wrap ? .on : .off }
        if item.action == #selector(toggleLevelColors(_:)) { item.state = Prefs.levelColors ? .on : .off }
        return true
    }
}
