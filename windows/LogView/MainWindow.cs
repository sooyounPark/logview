using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using LogView.Core;

namespace LogView;

public sealed class MainWindow : Window
{
    public static MainWindow? Instance { get; private set; }
    const long LargeThreshold = 32L << 20;

    readonly TabControl _tabs = new() { Padding = new Thickness(0), BorderThickness = new Thickness(0) };
    readonly List<(ITab Tab, TabItem Item)> _open = new();
    readonly DispatcherTimer _sessionTimer = new() { Interval = TimeSpan.FromMilliseconds(500) };
    bool _launched, _terminating;
    MenuItem _wrapItem = null!, _levelItem = null!, _readEnc = null!, _saveEnc = null!, _lf = null!, _crlf = null!,
        _save = null!, _saveAs = null!, _revert = null!, _replace = null!;

    public MainWindow(string[] files)
    {
        Instance = this;
        Title = "로그뷰";
        try { Icon = System.Windows.Media.Imaging.BitmapFrame.Create(new Uri("pack://application:,,,/app.ico")); } catch { }
        var work = SystemParameters.WorkArea;
        Width = Math.Min(1320, Math.Max(980, work.Width * 0.72));
        Height = Math.Min(960, Math.Max(700, work.Height * 0.86));
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        AllowDrop = true;
        DragOver += FileDragOver;
        DragEnter += FileDragOver;
        Drop += FileDrop;

        var dock = new DockPanel();
        var menu = BuildMenu();
        DockPanel.SetDock(menu, Dock.Top);
        dock.Children.Add(menu);
        dock.Children.Add(_tabs);
        Content = dock;

        _tabs.SelectionChanged += (_, e) =>
        {
            if (e.Source != _tabs) return;
            RefreshTitle();
            Current?.FocusContent();
            ScheduleSessionSave();
        };
        _sessionTimer.Tick += (_, _) => SaveSessionNow();
        PreviewKeyDown += OnShortcut;
        Activated += (_, _) => Current?.CheckExternalChange();
        Deactivated += (_, _) => { foreach (var (t, _) in _open) t.FlushBuffer(false); SaveSessionNow(); };
        LocationChanged += (_, _) => ScheduleSessionSave();
        SizeChanged += (_, _) => ScheduleSessionSave();

        RestoreSession();
        _launched = true;
        foreach (var f in files) OpenFile(f);
        if (_open.Count == 0) NewTab();
    }

    ITab? Current => (_tabs.SelectedItem as TabItem)?.Tag as ITab;

    // 메뉴

    static MenuItem Item(string header, Action act, string gesture = "")
    {
        var m = new MenuItem { Header = header, InputGestureText = gesture };
        m.Click += (_, _) => act();
        return m;
    }

    static MenuItem Cmd(string header, ICommand cmd, string gesture) => new() { Header = header, Command = cmd, InputGestureText = gesture };

    Menu BuildMenu()
    {
        var file = new MenuItem { Header = "파일(_F)" };
        file.Items.Add(Item("새 탭", NewTab, "Ctrl+N"));
        file.Items.Add(Item("열기…", OpenDialog, "Ctrl+O"));
        file.Items.Add(new Separator());
        file.Items.Add(_save = Item("저장", () => (Current as EditorTab)?.Save(), "Ctrl+S"));
        file.Items.Add(_saveAs = Item("다른 이름으로 저장…", () => (Current as EditorTab)?.SaveAs(), "Ctrl+Shift+S"));
        file.Items.Add(_revert = Item("저장한 내용으로 되돌리기", () => (Current as EditorTab)?.Revert()));
        file.Items.Add(new Separator());
        file.Items.Add(Item("탭 닫기", () => { if (Current != null) CloseTab(Current); }, "Ctrl+W"));
        file.Items.Add(Item("끝내기", Close, "Alt+F4"));
        file.SubmenuOpened += (_, _) =>
        {
            bool ed = Current is EditorTab;
            _save.IsEnabled = ed; _saveAs.IsEnabled = ed; _revert.IsEnabled = ed && Current?.FilePath != null;
        };

        var edit = new MenuItem { Header = "편집(_E)" };
        edit.Items.Add(Cmd("실행 취소", ApplicationCommands.Undo, "Ctrl+Z"));
        edit.Items.Add(Cmd("다시 실행", ApplicationCommands.Redo, "Ctrl+Y"));
        edit.Items.Add(new Separator());
        edit.Items.Add(Cmd("잘라내기", ApplicationCommands.Cut, "Ctrl+X"));
        edit.Items.Add(Cmd("복사", ApplicationCommands.Copy, "Ctrl+C"));
        edit.Items.Add(Cmd("붙여넣기", ApplicationCommands.Paste, "Ctrl+V"));
        edit.Items.Add(Cmd("모두 선택", ApplicationCommands.SelectAll, "Ctrl+A"));
        edit.Items.Add(new Separator());
        edit.Items.Add(Item("찾기…", () => Current?.Find(), "Ctrl+F"));
        edit.Items.Add(_replace = Item("찾아 바꾸기…", () => Current?.Replace(), "Ctrl+H"));
        edit.Items.Add(Item("다음 찾기", () => Current?.FindNext(), "F3"));
        edit.Items.Add(Item("이전 찾기", () => Current?.FindPrevious(), "Shift+F3"));
        edit.Items.Add(new Separator());
        edit.Items.Add(Item("줄로 이동…", () => Current?.GoToLine(), "Ctrl+G"));
        edit.SubmenuOpened += (_, _) => _replace.IsEnabled = Current is EditorTab;

        var view = new MenuItem { Header = "보기(_V)" };
        view.Items.Add(_wrapItem = Item("자동 줄 바꿈", () => Prefs.Wrap = !Prefs.Wrap, "Alt+Z"));
        view.Items.Add(_levelItem = Item("로그 단계 색 (ERROR·WARN)", () => { Prefs.LevelColors = !Prefs.LevelColors; }));
        view.Items.Add(new Separator());
        view.Items.Add(Item("글자 크게", ZoomIn, "Ctrl++"));
        view.Items.Add(Item("글자 작게", ZoomOut, "Ctrl+-"));
        view.Items.Add(Item("기본 크기", ZoomReset, "Ctrl+0"));
        view.SubmenuOpened += (_, _) => { _wrapItem.IsChecked = Prefs.Wrap; _levelItem.IsChecked = Prefs.LevelColors; };

        var enc = new MenuItem { Header = "인코딩(_N)" };
        enc.Items.Add(_readEnc = new MenuItem { Header = "이 인코딩으로 다시 읽기" });
        enc.Items.Add(_saveEnc = new MenuItem { Header = "저장할 인코딩" });
        foreach (var (name, cp) in TextCodec.Choices)
        {
            _readEnc.Items.Add(Item(name, () => Current?.ReopenWithEncoding(cp)));
            _saveEnc.Items.Add(Item(name, () => (Current as EditorTab)?.SetSaveEncoding(cp)));
        }
        enc.Items.Add(new Separator());
        enc.Items.Add(_lf = Item("줄 끝: LF (맥·리눅스)", () => (Current as EditorTab)?.SetLineEnding(LineEnding.LF)));
        enc.Items.Add(_crlf = Item("줄 끝: CRLF (윈도우)", () => (Current as EditorTab)?.SetLineEnding(LineEnding.CRLF)));
        enc.SubmenuOpened += (_, _) =>
        {
            var cur = Current;
            var ed = cur as EditorTab;
            _readEnc.IsEnabled = cur?.FilePath != null;
            _saveEnc.IsEnabled = ed != null;
            _lf.IsEnabled = _crlf.IsEnabled = ed != null;
            for (int i = 0; i < TextCodec.Choices.Length; i++)
            {
                ((MenuItem)_readEnc.Items[i]).IsChecked = cur?.CodePage == TextCodec.Choices[i].CodePage;
                ((MenuItem)_saveEnc.Items[i]).IsChecked = ed?.CodePage == TextCodec.Choices[i].CodePage;
            }
            _lf.IsChecked = ed?.LineEnding == LineEnding.LF;
            _crlf.IsChecked = ed?.LineEnding == LineEnding.CRLF;
        };

        var m = new Menu();
        m.Items.Add(file); m.Items.Add(edit); m.Items.Add(view); m.Items.Add(enc);
        return m;
    }

    void OnShortcut(object sender, KeyEventArgs e)
    {
        var mods = Keyboard.Modifiers;
        bool ctrl = mods.HasFlag(ModifierKeys.Control), shift = mods.HasFlag(ModifierKeys.Shift);
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        Action? act = (key, ctrl, shift, mods.HasFlag(ModifierKeys.Alt)) switch
        {
            (Key.N or Key.T, true, false, false) => NewTab,
            (Key.O, true, false, false) => OpenDialog,
            (Key.S, true, false, false) => () => (Current as EditorTab)?.Save(),
            (Key.S, true, true, false) => () => (Current as EditorTab)?.SaveAs(),
            (Key.W or Key.F4, true, false, false) => () => { if (Current != null) CloseTab(Current); },
            (Key.F, true, false, false) => () => Current?.Find(),
            (Key.H, true, false, false) => () => Current?.Replace(),
            (Key.F3, false, false, false) => () => Current?.FindNext(),
            (Key.F3, false, true, false) => () => Current?.FindPrevious(),
            (Key.G, true, false, false) => () => Current?.GoToLine(),
            (Key.Z, false, false, true) => () => Prefs.Wrap = !Prefs.Wrap,
            (Key.OemPlus or Key.Add, true, _, false) => ZoomIn,
            (Key.OemMinus or Key.Subtract, true, false, false) => ZoomOut,
            (Key.D0 or Key.NumPad0, true, false, false) => ZoomReset,
            _ => null,
        };
        if (act == null) return;
        e.Handled = true;
        act();
    }

    // 그림·오피스 미리 보기 탭에서는 글자 크기 대신 화면 배율을 바꾼다
    void ZoomIn() { if (Current is ImageTab i) i.ZoomIn(); else if (Current is OfficeTab o) o.ZoomIn(); else Prefs.FontSize += 1; }
    void ZoomOut() { if (Current is ImageTab i) i.ZoomOut(); else if (Current is OfficeTab o) o.ZoomOut(); else Prefs.FontSize -= 1; }
    void ZoomReset() { if (Current is ImageTab i) i.ZoomReset(); else if (Current is OfficeTab o) o.ZoomReset(); else Prefs.FontSize = 13; }

    // 탭

    TabItem MakeItem(ITab tab)
    {
        var title = new TextBlock { VerticalAlignment = VerticalAlignment.Center, MaxWidth = 220, TextTrimming = TextTrimming.CharacterEllipsis };
        var close = new Button
        {
            Content = new TextBlock { Text = "", FontFamily = new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"), FontSize = 9 },
            Padding = new Thickness(4), Margin = new Thickness(8, 0, 0, 0), Background = Brushes.Transparent, BorderThickness = new Thickness(0),
            ToolTip = "탭 닫기 (Ctrl+W)", Focusable = false, VerticalAlignment = VerticalAlignment.Center,
        };
        close.Click += (_, _) => CloseTab(tab);
        var head = new StackPanel { Orientation = Orientation.Horizontal };
        head.Children.Add(title);
        head.Children.Add(close);
        var item = new TabItem { Header = head, Content = tab.View, Tag = tab };
        item.MouseDown += (_, e) => { if (e.ChangedButton == MouseButton.Middle) { e.Handled = true; CloseTab(tab); } };
        void Update()
        {
            title.Text = tab.DisplayName + (tab.IsDirty ? " *" : "");
            item.ToolTip = tab.FilePath ?? (tab is EditorTab { SaveDir: string d } ? "저장 안 한 새 문서, 저장할 곳 " + d : "저장 안 한 새 문서");
            RefreshTitle();
            ScheduleSessionSave();
        }
        tab.TitleChanged += Update;
        Update();
        return item;
    }

    void Add(ITab tab, bool select = true)
    {
        var item = MakeItem(tab);
        int at = _tabs.SelectedIndex >= 0 ? _tabs.SelectedIndex + 1 : _tabs.Items.Count;
        _tabs.Items.Insert(Math.Min(at, _tabs.Items.Count), item);
        _open.Add((tab, item));
        if (select) _tabs.SelectedItem = item;
        ScheduleSessionSave();
    }

    void RefreshTitle()
    {
        var t = Current;
        var sub = t is EditorTab e ? e.Subtitle : t?.FilePath != null ? Path.GetDirectoryName(t.FilePath) : null;
        Title = t == null ? "로그뷰" : $"{t.DisplayName}{(t.IsDirty ? " *" : "")} - {(sub != null ? sub + " - " : "")}로그뷰";
    }

    string NextUntitled()
    {
        var used = _open.Select(o => o.Tab).OfType<EditorTab>().Where(e => e.FilePath == null).Select(e => e.UntitledName).ToHashSet();
        if (!used.Contains("새 문서")) return "새 문서";
        int n = 2;
        while (used.Contains($"새 문서 {n}")) n++;
        return $"새 문서 {n}";
    }

    public void NewTab() => NewTab(null);

    /// 새 문서. 폴더를 주면 저장할 때 그 폴더를 먼저 보여 준다.
    public void NewTab(string? dir)
    {
        // 빈 새 문서 하나만 있으면 새로 만들지 않고 그걸 쓴다
        if (dir != null && _open.Count == 1 && _open[0].Tab is EditorTab { FilePath: null, IsDirty: false } blank)
        {
            blank.SaveDir = dir;
            _tabs.SelectedItem = _open[0].Item;
            return;
        }
        Add(new EditorTab(Guid.NewGuid().ToString(), null, NextUntitled(), "", TextCodec.Utf8, false, LineEnding.CRLF, false, 0) { SaveDir = dir });
    }

    void OpenDialog()
    {
        var d = new Microsoft.Win32.OpenFileDialog { Multiselect = true, Filter = "모든 파일 (*.*)|*.*" };
        if (Current?.FilePath is string p) d.InitialDirectory = Path.GetDirectoryName(p);
        if (d.ShowDialog(this) != true) return;
        foreach (var f in d.FileNames) OpenFile(f);
    }

    public void OpenFromOutside(string[] paths)
    {
        foreach (var p in paths) OpenFile(p);
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Activate();
        Topmost = true; Topmost = false;   // 다른 창 뒤에 있으면 앞으로
    }

    public void OpenFile(string path)
    {
        string full;
        try { full = Path.GetFullPath(path); } catch { return; }
        var existing = _open.FirstOrDefault(o => o.Tab.FilePath != null && string.Equals(o.Tab.FilePath, full, StringComparison.OrdinalIgnoreCase));
        if (existing.Tab != null) { _tabs.SelectedItem = existing.Item; return; }
        // 폴더를 받으면(Orca 등의 "Open in") 그 폴더에 저장할 새 문서를 연다
        if (Directory.Exists(full)) { NewTab(full); return; }
        var tab = LoadContent(full, Guid.NewGuid().ToString(), 0, 0, null);
        if (tab == null) { Ui.Error("파일을 열 수 없습니다", full); return; }
        // 빈 새 문서 하나만 있으면 그 자리를 대신한다
        var blank = _open.Count == 1 && _open[0].Tab is EditorTab e && e.FilePath == null && !e.IsDirty ? _open[0].Tab : null;
        Add(tab);
        if (blank != null) RemoveTab(blank);
    }

    static ITab? LoadContent(string path, string tabId, int selection, int topLine, int? codePage)
    {
        if (!File.Exists(path)) return null;
        // 아주 큰 그림은 통째로 풀면 창이 멈추므로 예전처럼 대용량 보기로 보낸다
        // 워드·엑셀·파워포인트는 미리 보기(글·표·그림)
        try { if (OfficeTab.Handles(path) && OfficeTab.Open(tabId, path) is OfficeTab office) return office; }
        catch { }
        try { if (ImageTab.Handles(path) && new FileInfo(path).Length <= LargeThreshold && ImageTab.Open(tabId, path) is ImageTab img) return img; }
        catch { }
        long size;
        bool binary = false;
        try
        {
            size = new FileInfo(path).Length;
            if (size <= LargeThreshold)
            {
                using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                var head = new byte[Math.Min(8192, size)];
                int n = fs.Read(head, 0, head.Length);
                binary = TextCodec.LooksBinary(head.AsSpan(0, n));
            }
        }
        catch { return null; }
        if (size > LargeThreshold || binary) return LargeTab.Open(tabId, path, topLine, codePage);
        byte[] data;
        try
        {
            using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            data = new byte[fs.Length];
            fs.ReadExactly(data);
        }
        catch { return null; }
        // 한 줄이 아주 긴 파일(한 줄짜리 JSON 등)은 편집기가 멈출 수 있어 대용량 보기로 연다
        if (LongestLine(data) > 100_000) return LargeTab.Open(tabId, path, topLine, codePage);
        var dec = TextCodec.Decode(data, codePage);
        return new EditorTab(tabId, path, "", dec.Text, dec.CodePage, dec.Bom, dec.LineEnding, false, selection);
    }

    static int LongestLine(byte[] data)
    {
        int longest = 0, pos = 0;
        var span = data.AsSpan();
        while (pos < data.Length)
        {
            int i = span[pos..].IndexOf((byte)'\n');
            int len = i < 0 ? data.Length - pos : i;
            if (len > longest) longest = len;
            if (i < 0) break;
            pos += i + 1;
        }
        return longest;
    }

    void CloseTab(ITab tab)
    {
        if (!tab.ConfirmClose()) return;
        RemoveTab(tab);
        if (_open.Count == 0) NewTab();
    }

    void RemoveTab(ITab tab)
    {
        var o = _open.FirstOrDefault(x => x.Tab == tab);
        if (o.Tab == null) return;
        tab.ClosedPermanently();
        _open.Remove(o);
        _tabs.Items.Remove(o.Item);
        ScheduleSessionSave();
    }

    // 파일 끌어다 놓기: 폴더는 빼고 새 탭으로 연다

    static string[] DroppedFiles(DragEventArgs e) =>
        e.Data.GetDataPresent(DataFormats.FileDrop) && e.Data.GetData(DataFormats.FileDrop) is string[] f ? f.Where(File.Exists).ToArray() : Array.Empty<string>();

    public static void FileDragOver(object sender, DragEventArgs e)
    {
        if (!e.Data.GetDataPresent(DataFormats.FileDrop)) return;
        e.Effects = DroppedFiles(e).Length > 0 ? DragDropEffects.Copy : DragDropEffects.None;
        e.Handled = true;
    }

    public static void FileDrop(object sender, DragEventArgs e)
    {
        if (!e.Data.GetDataPresent(DataFormats.FileDrop)) return;
        e.Handled = true;
        var files = DroppedFiles(e);
        Instance?.Dispatcher.BeginInvoke(() => { foreach (var f in files) Instance.OpenFile(f); });
    }

    // 세션(껐다 켜도 그대로)

    void RestoreSession()
    {
        var s = SessionStore.Shared.Load();
        if (s == null) return;
        if (s.Window is { Length: 4 } w)
        {
            var r = new Rect(w[0], w[1], w[2], w[3]);
            var screen = new Rect(SystemParameters.VirtualScreenLeft, SystemParameters.VirtualScreenTop, SystemParameters.VirtualScreenWidth, SystemParameters.VirtualScreenHeight);
            if (r.Width >= 400 && r.Height >= 260 && screen.IntersectsWith(r))
            {
                WindowStartupLocation = WindowStartupLocation.Manual;
                Left = r.Left; Top = r.Top; Width = r.Width; Height = r.Height;
            }
        }
        if (s.Maximized) WindowState = WindowState.Maximized;
        var made = new List<TabItem?>();
        foreach (var t in s.Tabs)
        {
            var tab = MakeContent(t);
            if (tab == null) { made.Add(null); continue; }
            var item = MakeItem(tab);
            _tabs.Items.Add(item);
            _open.Add((tab, item));
            made.Add(item);
        }
        var active = (s.Active >= 0 && s.Active < made.Count ? made[s.Active] : null) ?? made.LastOrDefault(m => m != null);
        if (active != null) _tabs.SelectedItem = active;
    }

    static ITab? MakeContent(TabState t)
    {
        if (t.Large) return t.Path == null ? null : LargeTab.Open(t.Id, t.Path, t.TopLine, t.CodePage);
        if (t.Dirty && SessionStore.Shared.ReadBuffer(t.Id) is string text)
            return new EditorTab(t.Id, t.Path, t.UntitledName ?? "새 문서", text, t.CodePage, t.Bom, t.LineEnding, true, t.Selection) { SaveDir = t.SaveDir };
        return t.Path == null ? null : LoadContent(t.Path, t.Id, t.Selection, t.TopLine, t.CodePage);
    }

    public void ScheduleSessionSave()
    {
        if (!_launched || _terminating) return;
        _sessionTimer.Stop();
        _sessionTimer.Start();
    }

    void SaveSessionNow()
    {
        _sessionTimer.Stop();
        if (!_launched) return;
        var ordered = _tabs.Items.OfType<TabItem>().Select(i => i.Tag).OfType<ITab>().ToList();
        var tabs = ordered.Select(t => t.MakeState()).ToList();
        var r = WindowState == WindowState.Normal ? new Rect(Left, Top, Width, Height) : RestoreBounds;
        SessionStore.Shared.Save(new SessionState
        {
            Tabs = tabs,
            Active = Math.Max(0, _tabs.SelectedIndex),
            Window = r.IsEmpty ? null : new[] { r.Left, r.Top, r.Width, r.Height },
            Maximized = WindowState == WindowState.Maximized,
        });
        SessionStore.Shared.Prune(tabs.Where(t => t.Dirty).Select(t => t.Id).ToHashSet());
    }

    public void FlushAndSave()
    {
        foreach (var (t, _) in _open) t.FlushBuffer(true);
        SaveSessionNow();
    }

    protected override void OnClosing(System.ComponentModel.CancelEventArgs e)
    {
        // 끌 때는 묻지 않는다. 저장 안 한 글은 따로 보관했다가 다음에 되살린다.
        FlushAndSave();
        _terminating = true;
        base.OnClosing(e);
    }
}
