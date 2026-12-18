import AppKit

enum MainMenu {
    private static func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        i.tag = tag
        return i
    }

    private static func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let m = NSMenu(title: title)
        for i in items { m.addItem(i) }
        let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        top.submenu = m
        return top
    }

    static func build() -> NSMenu {
        let main = NSMenu()
        let appName = "로그뷰"

        main.addItem(menu(appName, [
            item("\(appName) 정보", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("\(appName) 가리기", #selector(NSApplication.hide(_:)), "h"),
            item("기타 가리기", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("모두 보기", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("\(appName) 종료", #selector(NSApplication.terminate(_:)), "q"),
        ]))

        main.addItem(menu("파일", [
            item("새 문서", #selector(AppDelegate.newDocument(_:)), "n"),
            item("새 탭", #selector(AppDelegate.newUntitled(_:)), "t"),
            item("열기…", #selector(AppDelegate.openDocument(_:)), "o"),
            .separator(),
            item("닫기", #selector(NSWindow.performClose(_:)), "w"),
            item("저장", #selector(EditorViewController.saveDocument(_:)), "s"),
            item("다른 이름으로 저장…", #selector(EditorViewController.saveDocumentAs(_:)), "s", [.command, .shift]),
            item("저장한 내용으로 되돌리기", #selector(EditorViewController.revertDocumentToSaved(_:))),
        ]))

        let readEnc = NSMenu(title: "이 인코딩으로 다시 읽기")
        let saveEnc = NSMenu(title: "저장할 인코딩")
        for (i, c) in TextCodec.choices.enumerated() {
            readEnc.addItem(item(c.name, #selector(EditorViewController.reopenWithEncoding(_:)), "", [], tag: i))
            saveEnc.addItem(item(c.name, #selector(EditorViewController.setSaveEncoding(_:)), "", [], tag: i))
        }
        let readEncItem = NSMenuItem(title: "이 인코딩으로 다시 읽기", action: nil, keyEquivalent: "")
        readEncItem.submenu = readEnc
        let saveEncItem = NSMenuItem(title: "저장할 인코딩", action: nil, keyEquivalent: "")
        saveEncItem.submenu = saveEnc

        main.addItem(menu("편집", [
            item("실행 취소", Selector(("undo:")), "z"),
            item("실행 복귀", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("오려두기", #selector(NSText.cut(_:)), "x"),
            item("복사하기", #selector(NSText.copy(_:)), "c"),
            item("붙여넣기", #selector(NSText.paste(_:)), "v"),
            item("전체 선택", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("찾기…", #selector(EditorViewController.memoFind(_:)), "f"),
            item("찾아 바꾸기…", #selector(EditorViewController.memoReplace(_:)), "f", [.command, .option]),
            item("다음 찾기", #selector(EditorViewController.memoFindNext(_:)), "g"),
            item("이전 찾기", #selector(EditorViewController.memoFindPrevious(_:)), "g", [.command, .shift]),
            item("선택한 글자로 찾기", #selector(EditorViewController.memoUseSelection(_:)), "e"),
            .separator(),
            item("줄로 이동…", #selector(EditorViewController.goToLine(_:)), "l"),
        ]))

        main.addItem(menu("보기", [
            item("자동 줄 바꿈", #selector(AppDelegate.toggleWrap(_:)), "w", [.command, .option]),
            item("로그 단계 색 (ERROR·WARN)", #selector(AppDelegate.toggleLevelColors(_:))),
            .separator(),
            item("글자 크게", #selector(AppDelegate.biggerFont(_:)), "+"),
            item("글자 작게", #selector(AppDelegate.smallerFont(_:)), "-"),
            item("기본 크기", #selector(AppDelegate.resetFont(_:)), "0"),
        ]))

        main.addItem(menu("인코딩", [
            readEncItem,
            saveEncItem,
            .separator(),
            item("줄 끝: LF (맥·리눅스)", #selector(EditorViewController.setLineEnding(_:)), "", [], tag: 0),
            item("줄 끝: CRLF (윈도우)", #selector(EditorViewController.setLineEnding(_:)), "", [], tag: 1),
        ]))

        let win = menu("윈도우", [
            item("최소화", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("확대/축소", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("다음 탭", #selector(NSWindow.selectNextTab(_:)), "}", [.command, .shift]),
            item("이전 탭", #selector(NSWindow.selectPreviousTab(_:)), "{", [.command, .shift]),
            item("모든 탭 보기", #selector(NSWindow.toggleTabOverview(_:)), "\\", [.command, .shift]),
        ])
        main.addItem(win)
        NSApp.windowsMenu = win.submenu
        return main
    }
}

// 화면 없이 대용량 색인을 시험: Memopad --selftest <파일> [찾을 말]
if CommandLine.arguments.count >= 3 && CommandLine.arguments[1] == "--selftest" {
    let path = CommandLine.arguments[2]
    guard let r = FileReader(path: path) else { print("open fail"); exit(1) }
    let idx = LineIndex(reader: r)
    let t0 = Date()
    idx.scan(progress: {}, isCancelled: { false })
    let enc = TextCodec.detect(r.read(0, 4 << 20), truncated: r.size > (4 << 20)).0
    print("size=\(r.size) lines=\(idx.lineCount) enc=\(TextCodec.name(enc)) scan=\(String(format: "%.2f", Date().timeIntervalSince(t0)))s")
    for n in [0, 1, 1023, 1024, 1025, idx.lineCount / 2, idx.lineCount - 1] where n >= 0 && n < idx.lineCount {
        print("[\(n + 1)] \(idx.lineText(n, encoding: enc).prefix(80))")
    }
    if CommandLine.arguments.count >= 4, let needle = CommandLine.arguments[3].data(using: enc) {
        let t1 = Date()
        if let (off, wrapped) = idx.search(needle, forwardFrom: 0, backwardFrom: nil, cancel: { false }) {
            print("first hit line=\(idx.line(forOffset: off) + 1) wrapped=\(wrapped)")
        } else { print("no hit") }
        if let (off, _) = idx.search(needle, forwardFrom: nil, backwardFrom: nil, cancel: { false }) {
            print("last hit line=\(idx.line(forOffset: off) + 1) \(String(format: "%.2f", Date().timeIntervalSince(t1)))s")
        }
    }
    var ru = rusage(); getrusage(RUSAGE_SELF, &ru)
    print("maxrss=\(ru.ru_maxrss / 1024 / 1024)MB")
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
