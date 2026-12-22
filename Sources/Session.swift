import AppKit

struct TabState: Codable {
    var id: String
    var path: String?
    var untitledName: String?
    var dirty: Bool
    var encoding: UInt
    var bom: Bool
    var lineEnding: String
    var selection: Int
    var topLine: Int
    var large: Bool
    /// 아직 저장 안 한 새 문서를 저장할 폴더(폴더를 "로그뷰로 열기" 했을 때)
    var saveDir: String? = nil
}

struct SessionState: Codable {
    var tabs: [TabState]
    var active: Int
    var frame: String?
}

/// ~/Library/Application Support/Memopad 에 열린 탭 목록과 저장 안 한 내용을 둔다.
final class SessionStore {
    static let shared = SessionStore()

    let dir: URL
    let buffers: URL
    private let q = DispatchQueue(label: "memopad.buffers", qos: .utility)

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Memopad", isDirectory: true)
        dir = base
        buffers = base.appendingPathComponent("buffers", isDirectory: true)
        try? FileManager.default.createDirectory(at: buffers, withIntermediateDirectories: true)
    }

    private var sessionURL: URL { dir.appendingPathComponent("session.json") }

    func load() -> SessionState? {
        guard let d = try? Data(contentsOf: sessionURL) else { return nil }
        return try? JSONDecoder().decode(SessionState.self, from: d)
    }

    func save(_ s: SessionState) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted]
        guard let d = try? enc.encode(s) else { return }
        q.sync { try? d.write(to: sessionURL, options: .atomic) }
    }

    private func bufferURL(_ id: String) -> URL { buffers.appendingPathComponent(id + ".txt") }

    func writeBuffer(_ id: String, _ text: String, sync: Bool) {
        let url = bufferURL(id)
        let work = { try? Data(text.utf8).write(to: url, options: .atomic) }
        if sync { q.sync { _ = work() } } else { q.async { _ = work() } }
    }

    func readBuffer(_ id: String) -> String? {
        q.sync {}
        guard let d = try? Data(contentsOf: bufferURL(id)) else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    func removeBuffer(_ id: String) {
        let url = bufferURL(id)
        q.async { try? FileManager.default.removeItem(at: url) }
    }

    func prune(keep: Set<String>) {
        let dir = buffers
        q.async {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            for f in files {
                let id = f.hasSuffix(".txt") ? String(f.dropLast(4)) : f.hasSuffix(".docx") ? String(f.dropLast(5)) : nil
                guard let id, !keep.contains(id) else { continue }
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(f))
            }
        }
    }
}

enum Prefs {
    static let changed = Notification.Name("MemopadPrefsChanged")

    static var fontSize: CGFloat {
        get {
            let v = UserDefaults.standard.double(forKey: "fontSize")
            return v > 0 ? CGFloat(v) : 13
        }
        set {
            UserDefaults.standard.set(Double(min(48, max(8, newValue))), forKey: "fontSize")
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    static var wrap: Bool {
        get { UserDefaults.standard.object(forKey: "wrap") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "wrap")
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    /// ERROR·WARN 같은 로그 단계 단어에 글자색(기본 끔)
    static var levelColors: Bool {
        get { UserDefaults.standard.bool(forKey: "levelColors") }
        set {
            UserDefaults.standard.set(newValue, forKey: "levelColors")
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    /// 대용량 보기 찾기에서 대소문자 무시(기본 끔)
    static var ignoreCase: Bool {
        get { UserDefaults.standard.bool(forKey: "ignoreCase") }
        set { UserDefaults.standard.set(newValue, forKey: "ignoreCase") }
    }

    static var font: NSFont { .monospacedSystemFont(ofSize: fontSize, weight: .regular) }
}

func fileMTime(_ url: URL) -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
}

func askLineNumber(maxLine: Int) -> Int? {
    let a = NSAlert()
    a.messageText = "줄로 이동"
    a.informativeText = "1부터 \(max(1, maxLine).formatted())까지"
    let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
    f.placeholderString = "줄 번호"
    a.accessoryView = f
    a.addButton(withTitle: "이동")
    a.addButton(withTitle: "취소")
    a.window.initialFirstResponder = f
    guard a.runModal() == .alertFirstButtonReturn else { return nil }
    let s = f.stringValue.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")
    guard let n = Int(s) else { return nil }
    return min(max(1, n), max(1, maxLine))
}

func showError(_ title: String, _ detail: String) {
    let a = NSAlert()
    a.alertStyle = .warning
    a.messageText = title
    a.informativeText = detail
    a.runModal()
}

/// 메뉴 항목이 보내는 "찾기" 계열 동작. 편집기·대용량 보기가 각자 구현한다.
@objc protocol MemoFindActions {
    func memoFind(_ sender: Any?)
    func memoFindNext(_ sender: Any?)
    func memoFindPrevious(_ sender: Any?)
    func goToLine(_ sender: Any?)
}

protocol TabContent: AnyObject {
    var tabID: String { get }
    var fileURL: URL? { get }
    var displayName: String { get }
    var subtitle: String { get }
    var isDirty: Bool { get }
    var onTitleChange: (() -> Void)? { get set }
    func makeState() -> TabState
    func flushBuffer(sync: Bool)
    func confirmClose() -> Bool
    func didClosePermanently()
    func checkExternalChange()
}
