using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace LogView.Core;

public sealed class TabState
{
    public string Id { get; set; } = Guid.NewGuid().ToString();
    public string? Path { get; set; }
    public string? UntitledName { get; set; }
    public bool Dirty { get; set; }
    public int CodePage { get; set; } = TextCodec.Utf8;
    public bool Bom { get; set; }
    public LineEnding LineEnding { get; set; }
    public int Selection { get; set; }
    public int TopLine { get; set; }
    public bool Large { get; set; }
    /// 아직 저장 안 한 새 문서를 저장할 폴더(폴더를 "로그뷰로 열기" 했을 때)
    public string? SaveDir { get; set; }
}

public sealed class SessionState
{
    public List<TabState> Tabs { get; set; } = new();
    public int Active { get; set; }
    public double[]? Window { get; set; }   // left, top, width, height
    public bool Maximized { get; set; }
}

/// 껐다 켜도 그대로: 열린 탭과 저장 안 한 글을 %LOCALAPPDATA%\LogView 에 보관한다.
public sealed class SessionStore
{
    public static readonly SessionStore Shared = new();
    public readonly string Dir;
    readonly string _buffers;
    readonly SemaphoreSlim _q = new(1, 1);
    static readonly JsonSerializerOptions Json = new() { WriteIndented = true };

    SessionStore()
    {
        Dir = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "LogView");
        _buffers = System.IO.Path.Combine(Dir, "buffers");
        Directory.CreateDirectory(_buffers);
    }

    string SessionPath => System.IO.Path.Combine(Dir, "session.json");
    string BufferPath(string id) => System.IO.Path.Combine(_buffers, id + ".txt");

    public SessionState? Load()
    {
        try { return JsonSerializer.Deserialize<SessionState>(File.ReadAllText(SessionPath)); }
        catch { return null; }
    }

    public void Save(SessionState s) => AtomicWrite(SessionPath, JsonSerializer.SerializeToUtf8Bytes(s, Json));

    public void WriteBuffer(string id, string text, bool sync)
    {
        var bytes = Encoding.UTF8.GetBytes(text);
        if (sync) { _q.Wait(); try { AtomicWrite(BufferPath(id), bytes); } finally { _q.Release(); } }
        else Task.Run(async () => { await _q.WaitAsync(); try { AtomicWrite(BufferPath(id), bytes); } finally { _q.Release(); } });
    }

    public string? ReadBuffer(string id)
    {
        _q.Wait();
        try { return File.Exists(BufferPath(id)) ? File.ReadAllText(BufferPath(id), Encoding.UTF8) : null; }
        catch { return null; }
        finally { _q.Release(); }
    }

    public void RemoveBuffer(string id)
    {
        try { File.Delete(BufferPath(id)); } catch { }
    }

    public void Prune(ISet<string> keep)
    {
        try
        {
            foreach (var f in Directory.GetFiles(_buffers, "*.txt"))
                if (!keep.Contains(System.IO.Path.GetFileNameWithoutExtension(f))) File.Delete(f);
        }
        catch { }
    }

    static void AtomicWrite(string path, byte[] data)
    {
        var tmp = path + ".tmp";
        try
        {
            File.WriteAllBytes(tmp, data);
            File.Move(tmp, path, true);
        }
        catch { try { File.WriteAllBytes(path, data); } catch { } }
    }
}

public sealed class PrefsData
{
    public double FontSize { get; set; } = 13;
    public bool Wrap { get; set; } = true;
    public bool LevelColors { get; set; }
    public bool IgnoreCase { get; set; }
}

/// 설정(글자 크기, 줄 바꿈, 로그 단계 색, 대소문자 무시)
public static class Prefs
{
    static readonly string FilePath = System.IO.Path.Combine(SessionStore.Shared.Dir, "settings.json");
    static PrefsData _d = Load();
    public static event Action? Changed;

    static PrefsData Load()
    {
        try { return JsonSerializer.Deserialize<PrefsData>(File.ReadAllText(FilePath)) ?? new(); }
        catch { return new(); }
    }

    static void Store(bool notify = true)
    {
        try { File.WriteAllText(FilePath, JsonSerializer.Serialize(_d)); } catch { }
        if (notify) Changed?.Invoke();
    }

    public static double FontSize { get => _d.FontSize; set { _d.FontSize = Math.Clamp(value, 8, 48); Store(); } }
    public static bool Wrap { get => _d.Wrap; set { _d.Wrap = value; Store(); } }
    public static bool LevelColors { get => _d.LevelColors; set { _d.LevelColors = value; Store(); } }
    public static bool IgnoreCase { get => _d.IgnoreCase; set { _d.IgnoreCase = value; Store(false); } }
}
