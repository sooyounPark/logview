using System;
using System.Collections.Generic;
using System.IO;
using Microsoft.Win32.SafeHandles;

namespace LogView.Core;

/// 파일을 통째로 메모리에 올리지 않고 필요한 부분만 위치 지정 읽기로 읽는다.
/// 로그를 쓰는 프로그램이 계속 쓰거나 지우고 새로 만들 수 있게 모두 공유해서 연다.
public sealed class FileReader : IDisposable
{
    public readonly SafeFileHandle Handle;
    public readonly string Path;
    long _size;

    FileReader(string path, SafeFileHandle h) { Path = path; Handle = h; RefreshSize(); }

    public static FileReader? Open(string path)
    {
        try
        {
            var h = File.OpenHandle(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            return new FileReader(path, h);
        }
        catch { return null; }
    }

    public long Size => System.Threading.Interlocked.Read(ref _size);

    public long RefreshSize()
    {
        long s;
        try { s = RandomAccess.GetLength(Handle); } catch { s = 0; }
        System.Threading.Interlocked.Exchange(ref _size, s);
        return s;
    }

    public byte[] Read(long offset, int count)
    {
        if (count <= 0 || offset < 0) return Array.Empty<byte>();
        var buf = new byte[count];
        int n = ReadInto(offset, buf);
        if (n < count) Array.Resize(ref buf, Math.Max(0, n));
        return buf;
    }

    public int ReadInto(long offset, Span<byte> buf)
    {
        int total = 0;
        try
        {
            while (total < buf.Length)
            {
                int n = RandomAccess.Read(Handle, buf[total..], offset + total);
                if (n <= 0) break;
                total += n;
            }
        }
        catch { }
        return total;
    }

    public void Dispose() => Handle.Dispose();
}

public sealed class ScanJob
{
    volatile bool _cancelled;
    public bool Cancelled { get => _cancelled; set => _cancelled = value; }
}

/// 줄 위치 색인. 1024줄마다 시작 위치 하나만 기억해서 수천만 줄도 메모리를 거의 안 쓴다.
public sealed class LineIndex
{
    public const int BlockShift = 10;
    public const int BlockSize = 1 << BlockShift;
    public const int Chunk = 4 << 20;

    public readonly FileReader Reader;
    readonly object _lock = new();
    readonly List<long> _checkpoints = new() { 0 };
    long _newlines, _lastLineStart, _scanPos;
    readonly Dictionary<int, long[]> _cache = new();
    bool _done;

    public LineIndex(FileReader reader) => Reader = reader;

    public int LineCount { get { lock (_lock) return (int)Math.Min(int.MaxValue, _newlines + (_lastLineStart < _scanPos ? 1 : 0)); } }
    public long ScannedBytes { get { lock (_lock) return _scanPos; } }
    public bool IsDone { get { lock (_lock) return _done; } }

    public void InvalidateCache() { lock (_lock) { _cache.Clear(); _done = false; } }

    /// 백그라운드에서 호출. 이어서 색인한다(파일이 커지면 다시 부르면 됨).
    public void Scan(Action progress, Func<bool> isCancelled)
    {
        long pos, nl, ls;
        lock (_lock) { pos = _scanPos; nl = _newlines; ls = _lastLineStart; }
        long size = Reader.Size;
        var pending = new List<long>();
        var buf = new byte[Chunk];
        while (pos < size)
        {
            if (isCancelled()) return;
            int want = (int)Math.Min(Chunk, size - pos);
            int n = Reader.ReadInto(pos, buf.AsSpan(0, want));
            if (n <= 0) break;
            var span = buf.AsSpan(0, n);
            int i = 0;
            while (i < n)
            {
                int q = span[i..].IndexOf((byte)0x0A);
                if (q < 0) break;
                int idx = i + q;
                nl++;
                ls = pos + idx + 1;
                if ((nl & (BlockSize - 1)) == 0) pending.Add(ls);
                i = idx + 1;
            }
            pos += n;
            lock (_lock)
            {
                _checkpoints.AddRange(pending);
                _newlines = nl; _lastLineStart = ls; _scanPos = pos;
                // 마지막 블록은 커질 수 있으니 캐시에서 뺀다
                _cache.Remove(_checkpoints.Count - 1);
            }
            pending.Clear();
            progress();
        }
        lock (_lock) { if (_scanPos >= Reader.Size) _done = true; }
    }

    long[]? BlockStarts(int b)
    {
        long start, limit;
        lock (_lock)
        {
            if (_cache.TryGetValue(b, out var c)) return c;
            if (b >= _checkpoints.Count) return null;
            start = _checkpoints[b];
            limit = _scanPos;
        }
        var starts = new List<long>(BlockSize + 1) { start };
        long pos = start;
        const int chunk = 256 << 10;
        bool full = false;
        while (!full && pos < limit && starts.Count <= BlockSize)
        {
            var data = Reader.Read(pos, (int)Math.Min(chunk, limit - pos));
            if (data.Length == 0) break;
            var span = data.AsSpan();
            int i = 0;
            while (i < data.Length)
            {
                int q = span[i..].IndexOf((byte)0x0A);
                if (q < 0) break;
                int idx = i + q;
                starts.Add(pos + idx + 1);
                if (starts.Count > BlockSize) { full = true; break; }
                i = idx + 1;
            }
            pos += data.Length;
        }
        var arr = starts.ToArray();
        lock (_lock)
        {
            if (_cache.Count > 48) _cache.Clear();
            // 마지막(아직 자라는) 블록은 캐시하지 않는다
            if (b < _checkpoints.Count - 1) _cache[b] = arr;
        }
        return arr;
    }

    /// n번째 줄(0부터)의 바이트 범위 [start, end), 줄바꿈 문자 제외
    public (long Start, long End)? LineRange(int n)
    {
        if (n < 0) return null;
        var starts = BlockStarts(n >> BlockShift);
        if (starts == null) return null;
        int i = n & (BlockSize - 1);
        if (i >= starts.Length) return null;
        long s = starts[i];
        long e;
        if (i + 1 < starts.Length) e = starts[i + 1] - 1;
        else lock (_lock) e = _scanPos;
        return (s, Math.Max(s, e));
    }

    public string LineText(int n, int codePage, int maxBytes = 10_000)
    {
        if (LineRange(n) is not (long s, long e)) return "";
        long len = e - s;
        var data = Reader.Read(s, (int)Math.Min(len, maxBytes));
        int count = data.Length;
        if (count > 0 && data[count - 1] == 0x0D) count--;
        var text = TextCodec.DecodeLossy(data.AsSpan(0, count), codePage);
        if (len > maxBytes) text += $" …({len:N0}바이트 중 일부)";
        return text;
    }

    /// 바이트 위치가 몇 번째 줄(0부터)인지
    public int LineForOffset(long off)
    {
        int lo, hi;
        long cp;
        lock (_lock)
        {
            lo = 0; hi = _checkpoints.Count - 1;
            while (lo < hi)
            {
                int mid = (lo + hi + 1) / 2;
                if (_checkpoints[mid] <= off) lo = mid; else hi = mid - 1;
            }
            cp = _checkpoints[lo];
        }
        int count = 0;
        long pos = cp;
        while (pos < off)
        {
            var data = Reader.Read(pos, (int)Math.Min(Chunk, off - pos));
            if (data.Length == 0) break;
            count += data.AsSpan().Count((byte)0x0A);
            pos += data.Length;
        }
        return (lo << BlockShift) + count;
    }

    /// 대소문자 무시: 영문 대문자만 소문자로(한글 등은 그대로라 바이트 위치가 안 바뀜)
    public static void FoldAscii(Span<byte> d)
    {
        for (int i = 0; i < d.Length; i++) if (d[i] >= 65 && d[i] <= 90) d[i] += 32;
    }

    long? FindFirst(byte[] needle, long from, long to, bool fold, Func<bool> cancel)
    {
        int nlen = needle.Length;
        if (nlen == 0) return null;
        long pos = from;
        while (pos + nlen <= to)
        {
            if (cancel()) return null;
            var data = Reader.Read(pos, (int)Math.Min(Chunk, to - pos));
            if (data.Length < nlen) return null;
            if (fold) FoldAscii(data);
            int h = data.AsSpan().IndexOf(needle);
            if (h >= 0) return pos + h;
            if (pos + data.Length >= to) return null;
            pos += data.Length - (nlen - 1);
        }
        return null;
    }

    long? FindLast(byte[] needle, long from, long to, bool fold, Func<bool> cancel)
    {
        // 끝에서부터 덩어리 단위로 거꾸로 훑는다
        int nlen = needle.Length;
        if (nlen == 0) return null;
        long end = to;
        while (end - from >= nlen)
        {
            if (cancel()) return null;
            long start = Math.Max(from, end - Chunk);
            var data = Reader.Read(start, (int)(end - start));
            if (data.Length < nlen) return null;
            if (fold) FoldAscii(data);
            int h = data.AsSpan().LastIndexOf(needle);
            if (h >= 0) return start + h;
            if (start == from) return null;
            end = start + nlen - 1;
        }
        return null;
    }

    /// (바이트 위치, 처음/끝으로 돌아가서 찾았는지)
    public (long Offset, bool Wrapped)? Search(byte[] needle0, long? forwardFrom, long? backwardFrom, bool ignoreCase, Func<bool> cancel)
    {
        long size = Reader.Size;
        bool fold = ignoreCase && Array.Exists(needle0, b => b is >= 65 and <= 90 or >= 97 and <= 122);
        var needle = (byte[])needle0.Clone();
        if (fold) FoldAscii(needle);
        if (forwardFrom is long f)
        {
            if (FindFirst(needle, f, size, fold, cancel) is long h1) return (h1, false);
            if (FindFirst(needle, 0, Math.Min(size, f + needle.Length - 1), fold, cancel) is long h2) return (h2, true);
            return null;
        }
        long b = backwardFrom ?? size;
        if (FindLast(needle, 0, b, fold, cancel) is long h3) return (h3, false);
        if (FindLast(needle, Math.Max(0, b - needle.Length + 1), size, fold, cancel) is long h4) return (h4, true);
        return null;
    }
}
