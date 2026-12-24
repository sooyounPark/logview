using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using LogView.Core;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;

namespace LogView;

/// 워드·엑셀·파워포인트 미리 보기. Office 없이 파일 안의 글·표·그림을 HTML 로 바꿔(OfficeHtml) WebView2 로 보여 준다.
/// 확대·축소(Ctrl+휠·Ctrl±·Ctrl+0), 찾기(입력하는 대로, 노랑·주황 칠하기)는 맥판과 같게 맞췄다.
public sealed class OfficeTab : ITab
{
    public static bool Handles(string path) => OfficeHtml.Handles(path);

    public string TabId { get; }
    public string? FilePath { get; }
    public int CodePage => TextCodec.Utf8;
    public bool IsDirty => false;
    public string DisplayName => Path.GetFileName(FilePath) ?? "?";
    public FrameworkElement View => _root;
    public event Action? TitleChanged { add { } remove { } }

    static readonly double[] Steps = { 0.25, 0.33, 0.5, 0.67, 0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4, 5 };
    const string DifferNote = "미리 보기라 글꼴·쪽 나눔·칸 너비가 원본과 다를 수 있어요";

    readonly Grid _root = new();
    readonly Border _bar = new() { BorderThickness = new Thickness(0, 0, 0, 1), Padding = new Thickness(10, 5, 12, 5) };
    readonly TextBox _search;
    readonly TextBlock _result = new() { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(10, 0, 0, 0), FontSize = 12 };
    readonly TextBlock _note = new() { Text = DifferNote, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(14, 0, 0, 0), FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis };
    readonly Button _zoomLabel = new() { Content = "100%", MinWidth = 52, MinHeight = 28, ToolTip = "원래 크기 (Ctrl+0)", Margin = new Thickness(2, 0, 2, 0) };
    readonly Button _openApp = new() { MinHeight = 28, Padding = new Thickness(10, 0, 10, 0), Margin = new Thickness(10, 0, 0, 0) };
    readonly Grid _content = new();
    readonly TextBlock _message = new() { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(30), FontSize = 14 };
    readonly StatusLine _status = new();
    readonly DispatcherTimer _typeTimer = new() { Interval = TimeSpan.FromMilliseconds(300) };
    WebView2? _web;
    string? _htmlPath;
    /// 상태 줄에 쓸 요약만 들고 있는다(HTML 본문은 파일로 쓰고 바로 놓아 준다)
    string? _summary;
    Task? _webReady;
    volatile int _loadNo;
    long _size;
    DateTime _modified;
    string _lastQuery = "";
    string _findMessage = "";
    volatile bool _closed;
    readonly string? _appExe, _appName;

    OfficeTab(string id, string path)
    {
        TabId = id;
        FilePath = path;
        (_appExe, _appName) = OtherApp(path);

        var (searchHost, search) = Ui.PlaceholderBox("찾기 (Enter 다음, Shift+Enter 이전)", 280);
        _search = search;
        _search.KeyDown += (_, e) =>
        {
            if (e.Key == Key.Enter) { e.Handled = true; _typeTimer.Stop(); _ = Find(Keyboard.Modifiers.HasFlag(ModifierKeys.Shift) ? -1 : 1); }
            else if (e.Key == Key.Escape) { e.Handled = true; _search.Text = ""; FocusContent(); }
        };
        _search.TextChanged += (_, _) => { _typeTimer.Stop(); _typeTimer.Start(); };
        _typeTimer.Tick += (_, _) =>
        {
            _typeTimer.Stop();
            if (_search.Text.Length == 0) _ = ClearFind();
            else if (_search.Text != _lastQuery) _ = Find(1);
        };
        var prev = IconButton("\uE70E", "이전 결과 (Shift+F3)");
        var next = IconButton("\uE70D", "다음 결과 (F3)");
        prev.Click += (_, _) => _ = Find(-1);
        next.Click += (_, _) => _ = Find(1);
        var zoomOut = new Button { Content = "−", Width = 32, MinHeight = 28, ToolTip = "축소 (Ctrl+-, Ctrl+휠)" };
        var zoomIn = new Button { Content = "+", Width = 32, MinHeight = 28, ToolTip = "확대 (Ctrl++, Ctrl+휠)" };
        zoomOut.Click += (_, _) => ZoomOut();
        zoomIn.Click += (_, _) => ZoomIn();
        _zoomLabel.Click += (_, _) => ZoomReset();
        _openApp.Content = _appName != null ? $"{_appName}에서 열기" : "다른 앱으로 열기";
        _openApp.ToolTip = "표·그림·서식까지 정확히 보거나 고칠 때";
        _openApp.Click += (_, _) => OpenInApp();

        var left = new StackPanel { Orientation = Orientation.Horizontal };
        left.Children.Add(searchHost);
        var nav = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(6, 0, 0, 0) };
        nav.Children.Add(prev); nav.Children.Add(next);
        left.Children.Add(nav);
        left.Children.Add(_result);
        left.Children.Add(_note);
        var right = new StackPanel { Orientation = Orientation.Horizontal };
        right.Children.Add(zoomOut); right.Children.Add(_zoomLabel); right.Children.Add(zoomIn);
        right.Children.Add(_openApp);
        var dock = new DockPanel { LastChildFill = true };
        DockPanel.SetDock(right, Dock.Right);
        dock.Children.Add(right);
        dock.Children.Add(left);
        _bar.Child = dock;

        _content.Children.Add(_message);
        for (int i = 0; i < 3; i++) _root.RowDefinitions.Add(new RowDefinition { Height = i == 1 ? new GridLength(1, GridUnitType.Star) : GridLength.Auto });
        Grid.SetRow(_bar, 0); Grid.SetRow(_content, 1); Grid.SetRow(_status, 2);
        _root.Children.Add(_bar); _root.Children.Add(_content); _root.Children.Add(_status);
        ApplyTheme();
        Theme.Changed += ApplyTheme;
    }

    public static OfficeTab? Open(string id, string path)
    {
        if (!File.Exists(path)) return null;
        var t = new OfficeTab(id, path);
        _ = t.Load();
        return t;
    }

    static Button IconButton(string glyph, string tip) => new()
    {
        Content = new TextBlock { Text = glyph, FontFamily = new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"), FontSize = 12 },
        Width = 32, MinHeight = 28, ToolTip = tip, Margin = new Thickness(0, 0, 2, 0),
    };

    void ApplyTheme()
    {
        _bar.Background = Theme.Bar; _bar.BorderBrush = Theme.Separator;
        _result.Foreground = Theme.Secondary;
        _message.Foreground = Theme.Secondary;
        _note.Foreground = new SolidColorBrush(Theme.Dark ? Color.FromRgb(0xFF, 0xB3, 0x47) : Color.FromRgb(0xC2, 0x5E, 0x00));
        _content.Background = Theme.Bar;
    }

    // ───── 읽기 ─────

    static Task<CoreWebView2Environment>? _env;

    /// 모든 탭이 같이 쓰는 WebView2 환경(데이터는 %LOCALAPPDATA%\LogView\WebView2)
    static Task<CoreWebView2Environment> Env() => _env ??= CoreWebView2Environment.CreateAsync(null,
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "LogView", "WebView2"));

    static string PreviewDir => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "LogView", "preview");

    static bool _cleaned;

    /// 지난번에 비정상 종료로 남은 미리 보기 파일(하루 지난 것) 정리
    static void CleanOld()
    {
        if (_cleaned) return;
        _cleaned = true;
        try
        {
            if (!Directory.Exists(PreviewDir)) return;
            foreach (var f in Directory.EnumerateFiles(PreviewDir, "*.html"))
                if (File.GetLastWriteTimeUtc(f) < DateTime.UtcNow.AddDays(-1)) File.Delete(f);
        }
        catch { }
    }

    async Task Load()
    {
        CleanOld();
        _message.Text = "읽는 중…";
        _message.Visibility = Visibility.Visible;
        UpdateStatus();
        var path = FilePath!;
        int myLoad = ++_loadNo;
        // 읽기마다 다른 파일. 늦게 끝난 옛 읽기가 새 화면을 덮어쓰지 않게
        var htmlPath = Path.Combine(PreviewDir, TabId + "-" + myLoad + ".html");
        string? summary = null;
        try
        {
            var fi = new FileInfo(path);
            _size = fi.Length;
            _modified = fi.LastWriteTimeUtc;
            // 변환·파일 쓰기는 뒤에서. 큰 HTML 문자열을 탭이 계속 들고 있지 않게 요약만 돌려받는다
            summary = await Task.Run<string?>(() =>
            {
                var r = OfficeHtml.Convert(path);
                if (_closed || myLoad != _loadNo) return null;   // 닫혔거나 밀려났으면 디스크에 남기지 않는다
                Directory.CreateDirectory(PreviewDir);
                File.WriteAllText(htmlPath, r.Html, new UTF8Encoding(false));
                return r.Summary;
            });
        }
        catch (Exception ex)
        {
            if (myLoad != _loadNo || _closed) { TryDelete(htmlPath); return; }
            _summary = null;
            _message.Text = "이 문서는 미리 보기로 그릴 수 없어요.\n" + ex.Message + "\n\n위쪽 버튼으로 다른 앱에서 열어 보세요.";
            UpdateStatus();
            return;
        }
        // 그사이 탭이 닫혔거나 더 새로 읽기가 시작됐으면 이건 버린다
        if (_closed || myLoad != _loadNo) { TryDelete(htmlPath); return; }
        try
        {
            _summary = summary;
            var old = _htmlPath;
            _htmlPath = htmlPath;
            if (old != null && old != htmlPath) TryDelete(old);
            await (_webReady ??= CreateWeb());   // 다시 읽기가 겹쳐도 WebView2 는 하나만
            if (_closed || myLoad != _loadNo || _web?.CoreWebView2 == null) return;
            _lastQuery = "";
            _web.CoreWebView2.Navigate(new Uri(_htmlPath).AbsoluteUri);
        }
        catch (Exception ex)
        {
            if (_webReady is { IsFaulted: true } or { IsCanceled: true }) _webReady = null;   // 다시 읽기 때 새로 시도
            if (_closed || myLoad != _loadNo) return;
            _message.Text = "미리 보기 화면(WebView2)을 띄우지 못했어요.\n" + ex.Message +
                            "\n\nMicrosoft Edge WebView2 런타임이 필요해요(윈도우 10·11에는 보통 들어 있어요).";
            UpdateStatus();
        }
    }

    async Task CreateWeb()
    {
        var web = new WebView2 { DefaultBackgroundColor = System.Drawing.Color.FromArgb(0xE8, 0xE8, 0xE8) };
        _content.Children.Add(web);
        try { await web.EnsureCoreWebView2Async(await Env()); }
        catch
        {
            // 런타임 설치 중·프로필 폴더 잠김 등으로 실패하면 반쯤 만든 것은 치우고, 다음에 다시 시도할 수 있게 비운다
            _content.Children.Remove(web); web.Dispose();
            if (_env is { IsFaulted: true } or { IsCanceled: true }) _env = null;
            throw;
        }
        // 만드는 사이 탭이 닫혔으면 브라우저 프로세스가 남지 않게 바로 정리
        if (_closed) { _content.Children.Remove(web); web.Dispose(); return; }
        var core = web.CoreWebView2;
        var s = core.Settings;
        // 문서 안 스크립트는 돌리지 않는다(찾기 스크립트는 ExecuteScriptAsync 로 따로 넣음)
        s.IsScriptEnabled = false;
        s.AreDevToolsEnabled = false;
        s.IsStatusBarEnabled = false;
        s.IsWebMessageEnabled = false;
        s.AreHostObjectsAllowed = false;
        s.IsGeneralAutofillEnabled = false;
        s.IsPasswordAutosaveEnabled = false;
        // Ctrl+F·Ctrl± 같은 브라우저 단축키는 로그뷰 것을 쓴다(Ctrl+휠 확대는 그대로)
        s.AreBrowserAcceleratorKeysEnabled = false;
        s.IsZoomControlEnabled = true;
        core.NavigationStarting += (_, e) =>
        {
            // 만든 미리 보기 파일(시트 바로가기 #sheetN 포함) 말고는 열지 않는다
            if (_htmlPath == null || !Uri.TryCreate(e.Uri, UriKind.Absolute, out var u) ||
                !string.Equals(u.GetLeftPart(UriPartial.Path), new Uri(_htmlPath).GetLeftPart(UriPartial.Path), StringComparison.OrdinalIgnoreCase))
                e.Cancel = true;
        };
        core.NewWindowRequested += (_, e) => e.Handled = true;
        core.DownloadStarting += (_, e) => e.Cancel = true;
        core.NavigationCompleted += (_, _) =>
        {
            _message.Visibility = Visibility.Collapsed;
            UpdateStatus();
            if (_search.Text.Length > 0) _ = Find(1);
        };
        web.ZoomFactorChanged += (_, _) => UpdateStatus();
        _web = web;
    }

    // ───── 확대·축소 ─────

    void SetZoom(double z)
    {
        if (_web == null) return;
        _web.ZoomFactor = Math.Clamp(z, Steps[0], Steps[^1]);
        UpdateStatus();
    }

    public void ZoomIn() { if (_web != null) SetZoom(Steps.FirstOrDefault(s => s > _web.ZoomFactor + 0.01, _web.ZoomFactor)); }
    public void ZoomOut() { if (_web != null) SetZoom(Steps.LastOrDefault(s => s < _web.ZoomFactor - 0.01, _web.ZoomFactor)); }
    public void ZoomReset() => SetZoom(1);

    // ───── 찾기 ─────

    async Task Find(int dir)
    {
        var q = _search.Text;
        if (q.Length == 0) { _search.Focus(); return; }
        if (_web?.CoreWebView2 == null) return;
        _lastQuery = q;
        try
        {
            var json = await _web.CoreWebView2.ExecuteScriptAsync(FindJs + $"\nJSON.stringify(lvFindCore({JsonSerializer.Serialize(q)}, {dir}))");
            var inner = JsonSerializer.Deserialize<string>(json);
            using var d = JsonDocument.Parse(inner ?? "{}");
            int count = d.RootElement.GetProperty("count").GetInt32(), idx = d.RootElement.GetProperty("index").GetInt32();
            if (q != _search.Text) return;
            if (count == 0) { _findMessage = $"‘{q}’ 없음"; SystemSounds(); }
            else _findMessage = $"‘{q}’ {idx + 1}/{count}";
        }
        catch { _findMessage = "찾기를 쓸 수 없어요"; }
        _result.Text = _findMessage;
        UpdateStatus();
    }

    static void SystemSounds() => System.Media.SystemSounds.Beep.Play();

    async Task ClearFind()
    {
        _lastQuery = "";
        _findMessage = "";
        _result.Text = "";
        if (_web?.CoreWebView2 != null)
            try { await _web.CoreWebView2.ExecuteScriptAsync(FindJs + "\nlvFindCore('', 1)"); } catch { }
        UpdateStatus();
    }

    /// 맥판과 같은 찾기 스크립트: 찾은 곳은 노랑, 지금 위치는 주황 <mark>. {count, index} 를 돌려준다
    const string FindJs = """
function lvFindCore(q, dir) {
  const d = document;
  const st = window.__lvFind || (window.__lvFind = { q: null, marks: [], i: -1 });
  const ALL = '#ffe14d', CUR = '#ff9632';
  function clear() {
    const parents = new Set();
    for (const m of d.querySelectorAll('mark[data-lvf]')) {
      const p = m.parentNode;
      while (m.firstChild) p.insertBefore(m.firstChild, m);
      p.removeChild(m);
      parents.add(p);
    }
    for (const p of parents) p.normalize();
    st.marks = []; st.i = -1;
  }
  function wrap(needle) {
    const nodes = [], starts = [];
    let text = '';
    const w = d.createTreeWalker(d.body || d.documentElement, NodeFilter.SHOW_TEXT, {
      acceptNode: n => /^(SCRIPT|STYLE|NOSCRIPT|TEXTAREA)$/.test(n.parentNode.nodeName) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT
    });
    for (let n; (n = w.nextNode());) { nodes.push(n); starts.push(text.length); text += n.data; }
    const low = text.toLowerCase(), hits = [];
    for (let p = low.indexOf(needle); p >= 0 && hits.length < 3000; p = low.indexOf(needle, p + needle.length)) hits.push(p);
    const at = pos => { let lo = 0, hi = nodes.length - 1; while (lo < hi) { const m = (lo + hi + 1) >> 1; if (starts[m] <= pos) lo = m; else hi = m - 1; } return lo; };
    const marks = hits.map(() => []);
    for (let h = hits.length - 1; h >= 0; h--) {
      const s = hits[h], e = s + needle.length;
      for (let k = at(e - 1); k >= at(s); k--) {
        const node = nodes[k], a = Math.max(s, starts[k]) - starts[k], b = Math.min(e, starts[k] + node.data.length) - starts[k];
        if (b <= a) continue;
        const r = d.createRange();
        r.setStart(node, a); r.setEnd(node, b);
        const m = d.createElement('mark');
        m.setAttribute('data-lvf', '');
        m.style.background = ALL; m.style.color = '#000'; m.style.padding = '0'; m.style.borderRadius = '2px';
        r.surroundContents(m);
        marks[h].unshift(m);
      }
    }
    return marks.filter(x => x.length);
  }
  const needle = String(q || '').toLowerCase();
  if (!needle) { clear(); st.q = null; return { count: 0, index: -1 }; }
  const fresh = st.q !== needle || !st.marks.length || !st.marks[0][0].isConnected;
  if (fresh) {
    clear();
    st.q = needle;
    st.marks = wrap(needle);
    st.i = dir < 0 ? st.marks.length - 1 : 0;
  } else {
    for (const m of st.marks[st.i] || []) m.style.background = ALL;
    st.i = (st.i + dir + st.marks.length) % st.marks.length;
  }
  const cur = st.marks[st.i];
  if (cur) {
    for (const m of cur) m.style.background = CUR;
    cur[0].scrollIntoView({ block: 'center', inline: 'center' });
  }
  return { count: st.marks.length, index: st.i };
}
""";

    // ───── 다른 앱에서 열기 ─────

    [DllImport("shlwapi.dll", CharSet = CharSet.Unicode)]
    static extern int AssocQueryString(int flags, int str, string assoc, string? extra, StringBuilder? outBuf, ref uint outLen);

    /// 이 확장자를 여는 앱(로그뷰 자신이면 없음으로)
    static (string? Exe, string? Name) OtherApp(string path)
    {
        try
        {
            var ext = Path.GetExtension(path);
            string? Q(int what)
            {
                uint len = 1024;
                var sb = new StringBuilder((int)len);
                return AssocQueryString(0, what, ext, null, sb, ref len) == 0 ? sb.ToString() : null;
            }
            var exe = Q(2);   // ASSOCSTR_EXECUTABLE
            if (exe == null || !File.Exists(exe)) return (null, null);
            var me = Environment.ProcessPath;
            if (me != null && string.Equals(Path.GetFullPath(exe), Path.GetFullPath(me), StringComparison.OrdinalIgnoreCase)) return (null, null);
            var name = Q(4) ?? Path.GetFileNameWithoutExtension(exe);   // ASSOCSTR_FRIENDLYAPPNAME
            return (exe, name);
        }
        catch { return (null, null); }
    }

    void OpenInApp()
    {
        if (FilePath == null) return;
        try
        {
            if (_appExe != null) Process.Start(new ProcessStartInfo(_appExe) { ArgumentList = { FilePath }, UseShellExecute = false, WorkingDirectory = Path.GetDirectoryName(_appExe) ?? "" });
            else
            {
                // 현재 폴더의 가짜 rundll32 를 집지 않게 시스템 폴더의 것을 절대 경로로
                var sys = Environment.SystemDirectory;
                Process.Start(new ProcessStartInfo(Path.Combine(sys, "rundll32.exe")) { ArgumentList = { "shell32.dll,OpenAs_RunDLL", FilePath }, UseShellExecute = false, WorkingDirectory = sys });
            }
        }
        catch (Exception ex) { Ui.Error("앱을 열 수 없습니다", ex.Message); }
    }

    // ───── 상태 ─────

    void UpdateStatus()
    {
        var ext = Path.GetExtension(FilePath ?? "").TrimStart('.').ToUpperInvariant();
        var zoom = _web != null ? Math.Round(_web.ZoomFactor * 100) : 100;
        _zoomLabel.Content = $"{zoom}%";
        _status.Set(LargeTab.FormatSize(_size), ext, "미리 보기", _summary ?? "",
            $"{zoom}%", "Ctrl+휠·Ctrl± 확대·축소, Ctrl+0 원래 크기", _findMessage);
    }

    public TabState MakeState() => new() { Id = TabId, Path = FilePath };
    public void FlushBuffer(bool sync) { }
    public bool ConfirmClose() => true;

    public void ClosedPermanently()
    {
        _closed = true;
        _typeTimer.Stop();
        Theme.Changed -= ApplyTheme;
        try { if (_web != null) { _content.Children.Remove(_web); _web.Dispose(); _web = null; } } catch { }
        if (_htmlPath != null) TryDelete(_htmlPath);
    }

    static void TryDelete(string p) { try { File.Delete(p); } catch { } }

    /// 창으로 돌아왔을 때 파일이 바뀌었으면(Word 에서 고쳐 저장) 다시 그린다
    public void CheckExternalChange()
    {
        try { if (FilePath != null && new FileInfo(FilePath).LastWriteTimeUtc != _modified) _ = Load(); }
        catch { }
    }

    public void FocusContent() { if (_web != null) _web.Focus(); else _search.Focus(); }
    public void Find() { _search.Focus(); _search.SelectAll(); }
    public void FindNext() => _ = Find(1);
    public void FindPrevious() => _ = Find(-1);
    public void Replace() { }
    public void GoToLine() { }
    public void ReopenWithEncoding(int codePage) { }
}
