import Foundation
import Darwin

/// 파일을 통째로 메모리에 올리지 않고 pread 로 필요한 부분만 읽는다.
final class FileReader {
    let fd: Int32
    let path: String
    private let sizeLock = NSLock()
    private var _size: Int = 0

    var size: Int {
        sizeLock.lock(); defer { sizeLock.unlock() }
        return _size
    }

    init?(path: String) {
        self.path = path
        fd = open(path, O_RDONLY)
        if fd < 0 { return nil }
        _ = refreshSize()
    }

    deinit { close(fd) }

    @discardableResult
    func refreshSize() -> Int {
        var st = stat()
        let s = fstat(fd, &st) == 0 ? Int(st.st_size) : 0
        sizeLock.lock(); _size = s; sizeLock.unlock()
        return s
    }

    func read(_ offset: Int, _ count: Int) -> Data {
        guard count > 0, offset >= 0 else { return Data() }
        var d = Data(count: count)
        let n = d.withUnsafeMutableBytes { pread(fd, $0.baseAddress, count, off_t(offset)) }
        if n < count { d.count = max(0, n) }
        return d
    }
}

final class ScanJob {
    private let lock = NSLock()
    private var _cancelled = false
    var cancelled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _cancelled }
        set { lock.lock(); _cancelled = newValue; lock.unlock() }
    }
}

/// 줄 위치 색인. 1024줄마다 시작 위치 하나만 기억해서 수천만 줄도 메모리를 거의 안 쓴다.
final class LineIndex {
    static let blockShift = 10
    static let blockSize = 1 << blockShift
    static let chunk = 4 << 20

    let reader: FileReader
    private let lock = NSLock()
    private var checkpoints: [Int] = [0]
    private var newlines = 0
    private var lastLineStart = 0
    private var scanPos = 0
    private var cache: [Int: [Int]] = [:]
    private(set) var done = false

    init(reader: FileReader) { self.reader = reader }

    var lineCount: Int {
        lock.lock(); defer { lock.unlock() }
        return newlines + (lastLineStart < scanPos ? 1 : 0)
    }

    var scannedBytes: Int {
        lock.lock(); defer { lock.unlock() }
        return scanPos
    }

    var isDone: Bool {
        lock.lock(); defer { lock.unlock() }
        return done
    }

    func invalidateCache() {
        lock.lock(); cache.removeAll(); done = false; lock.unlock()
    }

    /// 백그라운드에서 호출. 이어서 색인한다(파일이 커지면 다시 부르면 됨).
    func scan(progress: () -> Void, isCancelled: () -> Bool) {
        lock.lock()
        var pos = scanPos, nl = newlines, ls = lastLineStart
        lock.unlock()
        let size = reader.size
        var pending: [Int] = []
        var buf = [UInt8](repeating: 0, count: LineIndex.chunk)
        while pos < size {
            if isCancelled() { return }
            let want = min(LineIndex.chunk, size - pos)
            let n = buf.withUnsafeMutableBytes { pread(reader.fd, $0.baseAddress, want, off_t(pos)) }
            if n <= 0 { break }
            buf.withUnsafeBytes { raw in
                let base = raw.baseAddress!
                var i = 0
                while i < n, let q = memchr(base + i, 0x0A, n - i) {
                    let idx = base.distance(to: UnsafeRawPointer(q))
                    nl += 1
                    ls = pos + idx + 1
                    if nl & (LineIndex.blockSize - 1) == 0 { pending.append(ls) }
                    i = idx + 1
                }
            }
            pos += n
            lock.lock()
            checkpoints.append(contentsOf: pending)
            newlines = nl; lastLineStart = ls; scanPos = pos
            // 마지막 블록은 커질 수 있으니 캐시에서 뺀다
            cache.removeValue(forKey: checkpoints.count - 1)
            lock.unlock()
            pending.removeAll(keepingCapacity: true)
            progress()
        }
        lock.lock()
        if scanPos >= reader.size { done = true }
        lock.unlock()
    }

    private func blockStarts(_ b: Int) -> [Int]? {
        lock.lock()
        if let c = cache[b] { lock.unlock(); return c }
        guard b < checkpoints.count else { lock.unlock(); return nil }
        let start = checkpoints[b]
        let limit = scanPos
        lock.unlock()

        var starts = [start]
        starts.reserveCapacity(LineIndex.blockSize + 1)
        var pos = start
        let chunk = 256 << 10
        outer: while pos < limit && starts.count <= LineIndex.blockSize {
            let data = reader.read(pos, min(chunk, limit - pos))
            if data.isEmpty { break }
            let found: Bool = data.withUnsafeBytes { raw -> Bool in
                let base = raw.baseAddress!
                var i = 0
                while i < data.count, let q = memchr(base + i, 0x0A, data.count - i) {
                    let idx = base.distance(to: UnsafeRawPointer(q))
                    starts.append(pos + idx + 1)
                    if starts.count > LineIndex.blockSize { return true }
                    i = idx + 1
                }
                return false
            }
            if found { break outer }
            pos += data.count
        }
        lock.lock()
        if cache.count > 48 { cache.removeAll() }
        // 마지막(아직 자라는) 블록은 캐시하지 않는다
        if b < checkpoints.count - 1 { cache[b] = starts }
        lock.unlock()
        return starts
    }

    /// n번째 줄(0부터)의 바이트 범위, 줄바꿈 문자 제외
    func lineRange(_ n: Int) -> Range<Int>? {
        guard n >= 0, let starts = blockStarts(n >> LineIndex.blockShift) else { return nil }
        let i = n & (LineIndex.blockSize - 1)
        guard i < starts.count else { return nil }
        let start = starts[i]
        let end: Int
        if i + 1 < starts.count { end = starts[i + 1] - 1 } else {
            lock.lock(); end = scanPos; lock.unlock()
        }
        return start..<max(start, end)
    }

    func lineText(_ n: Int, encoding: String.Encoding, maxBytes: Int = 10_000) -> String {
        guard let r = lineRange(n) else { return "" }
        var data = reader.read(r.lowerBound, min(r.count, maxBytes))
        if data.last == 0x0D { data.removeLast() }
        var s = TextCodec.decodeLossy(data, encoding)
        if r.count > maxBytes { s += " …(\(r.count.formatted())바이트 중 일부)" }
        return s
    }

    /// 바이트 위치가 몇 번째 줄(0부터)인지
    func line(forOffset off: Int) -> Int {
        lock.lock()
        var lo = 0, hi = checkpoints.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if checkpoints[mid] <= off { lo = mid } else { hi = mid - 1 }
        }
        let cp = checkpoints[lo]
        lock.unlock()
        var count = 0
        var pos = cp
        while pos < off {
            let data = reader.read(pos, min(LineIndex.chunk, off - pos))
            if data.isEmpty { break }
            data.withUnsafeBytes { raw in
                let base = raw.baseAddress!
                var i = 0
                while i < data.count, let q = memchr(base + i, 0x0A, data.count - i) {
                    count += 1
                    i = base.distance(to: UnsafeRawPointer(q)) + 1
                }
            }
            pos += data.count
        }
        return (lo << LineIndex.blockShift) + count
    }

    // MARK: 검색

    /// 대소문자 무시: 영문 대문자만 소문자로 바꾼다(한글 등은 그대로라 바이트 위치가 안 바뀜)
    static func foldASCII(_ d: Data) -> Data {
        var out = d
        out.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for i in 0..<p.count where p[i] >= 65 && p[i] <= 90 { p[i] += 32 }
        }
        return out
    }

    private func findFirst(_ needle: Data, from: Int, to: Int, fold: Bool, cancel: () -> Bool) -> Int? {
        let nlen = needle.count
        guard nlen > 0 else { return nil }
        var pos = from
        while pos + nlen <= to {
            if cancel() { return nil }
            let want = min(LineIndex.chunk, to - pos)
            let raw0 = reader.read(pos, want)
            let data = fold ? LineIndex.foldASCII(raw0) : raw0
            if data.count < nlen { return nil }
            let hit: Int? = data.withUnsafeBytes { raw in
                needle.withUnsafeBytes { nd in
                    guard let q = memmem(raw.baseAddress, data.count, nd.baseAddress, nlen) else { return nil }
                    return raw.baseAddress!.distance(to: UnsafeRawPointer(q))
                }
            }
            if let h = hit { return pos + h }
            if pos + data.count >= to { return nil }
            pos += data.count - (nlen - 1)
        }
        return nil
    }

    private func findLast(_ needle: Data, from: Int, to: Int, fold: Bool, cancel: () -> Bool) -> Int? {
        // 끝에서부터 덩어리 단위로 거꾸로 훑는다
        let nlen = needle.count
        guard nlen > 0 else { return nil }
        var end = to
        while end - from >= nlen {
            if cancel() { return nil }
            let start = max(from, end - LineIndex.chunk)
            let raw0 = reader.read(start, end - start)
            let data = fold ? LineIndex.foldASCII(raw0) : raw0
            if data.count < nlen { return nil }
            let hit: Int? = data.withUnsafeBytes { raw in
                needle.withUnsafeBytes { nd in
                    let base = raw.baseAddress!
                    var last: Int?
                    var i = 0
                    while i + nlen <= data.count, let q = memmem(base + i, data.count - i, nd.baseAddress, nlen) {
                        let idx = base.distance(to: UnsafeRawPointer(q))
                        last = idx
                        i = idx + 1
                    }
                    return last
                }
            }
            if let h = hit { return start + h }
            if start == from { return nil }
            end = start + nlen - 1
        }
        return nil
    }

    /// (바이트 위치, 처음/끝으로 돌아가서 찾았는지)
    func search(_ needle0: Data, forwardFrom: Int?, backwardFrom: Int?, ignoreCase: Bool = false, cancel: () -> Bool) -> (Int, Bool)? {
        let size = reader.size
        let fold = ignoreCase && needle0.contains(where: { $0 >= 65 && $0 <= 90 || $0 >= 97 && $0 <= 122 })
        let needle = fold ? LineIndex.foldASCII(needle0) : needle0
        if let f = forwardFrom {
            if let h = findFirst(needle, from: f, to: size, fold: fold, cancel: cancel) { return (h, false) }
            if let h = findFirst(needle, from: 0, to: min(size, f + needle.count - 1), fold: fold, cancel: cancel) { return (h, true) }
            return nil
        }
        let b = backwardFrom ?? size
        if let h = findLast(needle, from: 0, to: b, fold: fold, cancel: cancel) { return (h, false) }
        if let h = findLast(needle, from: max(0, b - needle.count + 1), to: size, fold: fold, cancel: cancel) { return (h, true) }
        return nil
    }
}
