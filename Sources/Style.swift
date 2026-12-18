import AppKit

/// 편집기와 대용량 보기가 같이 쓰는 모양 값. 두 화면이 한 앱처럼 보이게 한 곳에서 정한다.
enum Style {
    /// 줄과 줄 사이 여유(본문 글꼴 높이에 더함)
    static let lineGap: CGFloat = 3
    /// 줄 번호 칸: 최소 자릿수, 번호 오른쪽 여백, 번호 왼쪽 여백
    static let gutterMinDigits = 3
    static let gutterRightPad: CGFloat = 8
    static let gutterLeftPad: CGFloat = 10
    /// 줄 번호 칸 구분선에서 본문 글자까지
    static let textLeftPad: CGFloat = 8
    static let statusHeight: CGFloat = 22

    static var gutterFont: NSFont { .monospacedDigitSystemFont(ofSize: max(9, Prefs.fontSize - 2), weight: .regular) }

    static func gutterWidth(lines: Int) -> CGFloat {
        let digits = max(gutterMinDigits, String(max(1, lines)).count)
        let w = ("8" as NSString).size(withAttributes: [.font: gutterFont]).width
        return ceil(CGFloat(digits) * w + gutterLeftPad + gutterRightPad)
    }

    // 찾기 강조: 지금 결과는 진하게, 나머지는 옅게. 글자색도 같이 정한다.
    static var currentMatch: [NSAttributedString.Key: Any] {
        [.backgroundColor: NSColor.findHighlightColor, .foregroundColor: NSColor.black]
    }
    static var otherMatch: [NSAttributedString.Key: Any] {
        // 로그 단계 색(빨강·주황) 위에 겹쳐도 읽히도록 글자색은 기본색으로 되돌린다
        [.backgroundColor: NSColor.findHighlightColor.withAlphaComponent(0.38), .foregroundColor: NSColor.textColor]
    }

    // 로그 단계 글자색(보기 > 로그 단계 색, 기본 끔)
    private static let levelWords: [(String, NSColor)] = [
        ("FATAL", .systemRed), ("ERROR", .systemRed), ("WARNING", .systemOrange), ("WARN", .systemOrange),
    ]

    /// 줄 앞쪽 200자 안에서 처음 나오는 단계 단어 하나만 찾는다
    static func levelRange(in s: NSString) -> (NSRange, NSColor)? {
        let head = NSRange(location: 0, length: min(s.length, 200))
        var best: (NSRange, NSColor)?
        for (w, c) in levelWords {
            var r = s.range(of: w, options: [], range: head)
            while r.location != NSNotFound {
                if isWordEdge(s, r.location - 1) && isWordEdge(s, NSMaxRange(r)) {
                    if best == nil || r.location < best!.0.location { best = (r, c) }
                    break
                }
                let next = NSMaxRange(r)
                r = s.range(of: w, options: [], range: NSRange(location: next, length: NSMaxRange(head) - next))
            }
        }
        return best
    }

    private static func isWordEdge(_ s: NSString, _ i: Int) -> Bool {
        guard i >= 0, i < s.length else { return true }
        let c = s.character(at: i)
        return !(c >= 65 && c <= 90 || c >= 97 && c <= 122 || c >= 48 && c <= 57 || c == 95)
    }

    /// 새 창 기본 크기: 화면의 넉넉한 부분
    static func defaultWindowSize() -> NSSize {
        let v = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        return NSSize(width: min(1320, max(980, v.width * 0.72)), height: min(960, max(700, v.height * 0.86)))
    }
}

/// 창 아래 한 줄 상태 표시. 두 화면이 같은 모양·순서를 쓴다.
final class StatusBar: NSView {
    let label = NSTextField(labelWithString: "")
    let progress = NSProgressIndicator()

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        progress.style = .bar
        progress.controlSize = .small
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.isHidden = true
        progress.translatesAutoresizingMaskIntoConstraints = false
        for v in [line, progress, label] as [NSView] { addSubview(v) }
        let labelLead = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10)
        labelLead.priority = .defaultHigh
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Style.statusHeight),
            line.topAnchor.constraint(equalTo: topAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            progress.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            progress.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 1),
            progress.widthAnchor.constraint(equalToConstant: 80),
            labelLead,
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 1),
        ])
        progressLead = label.leadingAnchor.constraint(equalTo: progress.trailingAnchor, constant: 8)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var progressLead: NSLayoutConstraint!

    /// nil 이면 진행 막대를 숨긴다
    func setProgress(_ v: Double?) {
        if let v {
            progress.doubleValue = v
            if progress.isHidden { progress.isHidden = false; progressLead.isActive = true }
        } else if !progress.isHidden {
            progress.isHidden = true
            progressLead.isActive = false
        }
    }

    func set(_ parts: [String]) { label.stringValue = parts.joined(separator: "  ·  ") }
}

/// 본문 위에 뜨는 한 줄 안내(파일이 없어짐, 다시 읽음, 바이너리 등). 색 띠 없이 글자만.
final class NoticeBar: NSView {
    private let label = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?
    private var height: NSLayoutConstraint!

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        label.font = .systemFont(ofSize: 12)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        addSubview(line)
        height = heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            height,
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        dirtyRect.fill()
    }

    /// autoHide 초 뒤에 저절로 사라진다(nil 이면 계속 보임)
    func show(_ text: String, autoHide: TimeInterval? = nil) {
        hideWork?.cancel()
        label.stringValue = text
        isHidden = false
        height.constant = 28
        if let t = autoHide {
            let w = DispatchWorkItem { [weak self] in self?.hide() }
            hideWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: w)
        }
    }

    func hide() {
        hideWork?.cancel()
        isHidden = true
        height.constant = 0
    }
}
