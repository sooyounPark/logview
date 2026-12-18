using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using LogView.Core;

namespace LogView;

/// 줄 수와 상관없이 화면에 보이는 줄만 그리는 보기
public sealed class LinesView : Grid
{
    public Func<int, string> Provider = _ => "";
    public event Action? SelectionChanged;
    public event Action? UserScrolled;
    public event Action? CopyRequested;

    public int LineCount { get; private set; }
    public int TopLine { get; private set; }
    public int? Anchor { get; private set; }
    public int? CursorLine { get; private set; }
    string _highlight = "";
    public string Highlight { get => _highlight; set { if (_highlight != value) { _highlight = value; InvalidateVisual(); } } }
    bool _ignoreCase;
    public bool IgnoreCase { get => _ignoreCase; set { if (_ignoreCase != value) { _ignoreCase = value; InvalidateVisual(); } } }
    int? _currentMatch;
    public int? CurrentMatchLine { get => _currentMatch; set { if (_currentMatch != value) { _currentMatch = value; InvalidateVisual(); } } }
    string? _emptyText;
    public string? EmptyText { get => _emptyText; set { if (_emptyText != value) { _emptyText = value; InvalidateVisual(); } } }

    readonly ScrollBar _v = new() { Orientation = Orientation.Vertical, SmallChange = 1 };
    readonly ScrollBar _h = new() { Orientation = Orientation.Horizontal, Visibility = Visibility.Collapsed };
    readonly Dictionary<int, string> _cache = new();
    int _maxUnits;
    double _xOffset, _pendingScroll;
    double _rowHeight = 18, _lineHeight = 15, _charWidth = 8, _gutter = 50;
    bool _dragging;

    public LinesView()
    {
        Focusable = true;
        FocusVisualStyle = null;
        ClipToBounds = true;
        AllowDrop = true;
        ColumnDefinitions.Add(new ColumnDefinition());
        ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        RowDefinitions.Add(new RowDefinition());
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        SetColumn(_v, 1);
        SetRow(_h, 1);
        Children.Add(_v);
        Children.Add(_h);
        _v.Scroll += (_, _) => { TopLine = (int)Math.Round(_v.Value); TrimCache(); InvalidateVisual(); UserScrolled?.Invoke(); };
        _h.Scroll += (_, _) => { _xOffset = _h.Value; InvalidateVisual(); };
        DragOver += MainWindow.FileDragOver;
        DragEnter += MainWindow.FileDragOver;
        Drop += MainWindow.FileDrop;
        CommandBindings.Add(new CommandBinding(ApplicationCommands.Copy, (_, _) => CopyRequested?.Invoke(), (_, e) => e.CanExecute = Anchor != null));
        CommandBindings.Add(new CommandBinding(ApplicationCommands.SelectAll, (_, _) => SelectAll(), (_, e) => e.CanExecute = LineCount > 0));
        ApplyFont();
        Loaded += (_, _) => ApplyFont();
        Theme.Changed += ApplyTheme;
        ApplyTheme();
    }

    void ApplyTheme() { Background = Theme.Background; InvalidateVisual(); }

    // 화면 배율이 정해지거나 바뀌면 글자 크기를 다시 잰다
    protected override void OnDpiChanged(DpiScale oldDpi, DpiScale newDpi) { base.OnDpiChanged(oldDpi, newDpi); ApplyFont(); }

    double Ppd => VisualTreeHelper.GetDpi(this).PixelsPerDip;

    FormattedText Text(string s, double size, Brush b) =>
        new(s, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight, Look.MonoFace, size, b, Ppd);

    public void ApplyFont()
    {
        var m = Text("Mg", Look.FontSize, Brushes.Black);
        _lineHeight = Math.Ceiling(m.Height);
        _rowHeight = _lineHeight + Look.LineGap;
        _charWidth = Text("M", Look.FontSize, Brushes.Black).WidthIncludingTrailingWhitespace;
        UpdateGutter();
        UpdateScrollers();
        InvalidateVisual();
    }

    void UpdateGutter()
    {
        int digits = Math.Max(Look.GutterMinDigits, Math.Max(1, LineCount).ToString().Length);
        double w = Text("8", Look.GutterFontSize, Brushes.Black).WidthIncludingTrailingWhitespace;
        _gutter = Math.Ceiling(digits * w + Look.GutterLeftPad + Look.GutterRightPad);
    }

    double VBarWidth => _v.ActualWidth > 0 ? _v.ActualWidth : SystemParameters.VerticalScrollBarWidth;
    double HBarHeight => _h.ActualHeight > 0 ? _h.ActualHeight : SystemParameters.HorizontalScrollBarHeight;
    double ViewWidth => Math.Max(0, ActualWidth - VBarWidth);
    double TextHeight => Math.Max(0, ActualHeight - (_h.Visibility == Visibility.Visible ? HBarHeight : 0));
    public int VisibleRows => Math.Max(1, (int)(TextHeight / _rowHeight));
    int MaxTop => Math.Max(0, LineCount - VisibleRows);
    public bool IsAtBottom => TopLine >= MaxTop;
    double ContentWidth => _gutter + 1 + Look.TextLeftPad + _maxUnits * _charWidth + 24;

    protected override void OnRenderSizeChanged(SizeChangedInfo info)
    {
        base.OnRenderSizeChanged(info);
        UpdateScrollers();
    }

    public void SetLineCount(int n)
    {
        int oldDigits = Math.Max(1, LineCount).ToString().Length;
        LineCount = n;
        if (Math.Max(1, n).ToString().Length != oldDigits) UpdateGutter();
        if (TopLine > MaxTop) TopLine = MaxTop;
        if (n == 0) { Anchor = null; CursorLine = null; _currentMatch = null; }
        UpdateScrollers();
        InvalidateVisual();
    }

    public void InvalidateLines() { _cache.Clear(); _maxUnits = 0; InvalidateVisual(); }

    /// 마지막 줄은 자라고 있을 수 있어 캐시에서 뺀다
    public void InvalidateLine(int n) { _cache.Remove(n); InvalidateVisual(); }

    void TrimCache() { if (_cache.Count > 2000) _cache.Clear(); }

    void UpdateScrollers()
    {
        // 가로 막대는 정말 넘칠 때만 보인다
        bool needH = ContentWidth > ViewWidth + 1;
        var vis = needH ? Visibility.Visible : Visibility.Collapsed;
        if (_h.Visibility != vis) { _h.Visibility = vis; if (!needH) _xOffset = 0; }
        _v.Maximum = MaxTop;
        _v.ViewportSize = VisibleRows;
        _v.LargeChange = VisibleRows;
        _v.Value = TopLine;
        _v.IsEnabled = LineCount > VisibleRows;
        if (needH)
        {
            double range = ContentWidth - ViewWidth;
            _xOffset = Math.Min(_xOffset, range);
            _h.Maximum = range;
            _h.ViewportSize = ViewWidth;
            _h.LargeChange = ViewWidth * 0.8;
            _h.SmallChange = _charWidth * 4;
            _h.Value = _xOffset;
        }
    }

    public void ScrollToTop(int n)
    {
        int t = Math.Clamp(n, 0, MaxTop);
        if (t != TopLine) { TopLine = t; TrimCache(); InvalidateVisual(); }
        UpdateScrollers();
    }

    void UserScrollTo(int n) { ScrollToTop(n); UserScrolled?.Invoke(); }

    public void ScrollToLine(int n, bool center)
    {
        if (center) ScrollToTop(n - VisibleRows / 2);
        else if (n < TopLine) ScrollToTop(n);
        else if (n >= TopLine + VisibleRows) ScrollToTop(n - VisibleRows + 1);
    }

    public void Select(int n, bool center = true)
    {
        if (LineCount == 0) return;
        n = Math.Clamp(n, 0, LineCount - 1);
        Anchor = n; CursorLine = n;
        ScrollToLine(n, center);
        InvalidateVisual();
        SelectionChanged?.Invoke();
    }

    public (int Lo, int Hi)? Selection => Anchor is int a && CursorLine is int c ? (Math.Min(a, c), Math.Max(a, c)) : null;

    string LineAt(int n)
    {
        if (_cache.TryGetValue(n, out var s)) return s;
        s = Provider(n);
        _cache[n] = s;
        int units = 0;
        foreach (char ch in s)
        {
            if (char.IsLowSurrogate(ch)) continue;
            units += ch >= 0x1100 && (ch <= 0x115F || ch >= 0x2E80) ? 2 : 1;
            if (units >= 200_000) break;
        }
        if (units > _maxUnits) { _maxUnits = units; Dispatcher.BeginInvoke(UpdateScrollers); }
        return s;
    }

    protected override void OnRender(DrawingContext dc)
    {
        base.OnRender(dc);
        double w = ViewWidth, h = TextHeight;
        dc.DrawRectangle(Theme.Separator, null, new Rect(_gutter, 0, 1, h));
        double textX = _gutter + 1;

        if (LineCount == 0 && EmptyText != null)
        {
            var ft = new FormattedText(EmptyText, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight,
                new Typeface("Segoe UI"), 14, Theme.Gutter, Ppd);
            dc.DrawText(ft, new Point(textX + (w - textX - ft.Width) / 2, (h - ft.Height) / 2));
        }

        var sel = Selection;
        int maxVisibleChars = (int)((_xOffset + w) / _charWidth) + 40;
        string needle = IgnoreCase ? Look.FoldAscii(Highlight) : Highlight;
        dc.PushClip(new RectangleGeometry(new Rect(0, 0, w, h)));
        for (int i = 0; i <= VisibleRows; i++)
        {
            int n = TopLine + i;
            if (n >= LineCount) break;
            double y = i * _rowHeight;
            if (y > h) break;
            bool selected = sel is (int lo, int hi) && n >= lo && n <= hi;
            if (selected) dc.DrawRectangle(Theme.Selection, null, new Rect(textX, y, Math.Max(0, w - textX), _rowHeight));

            var num = Text((n + 1).ToString(), Look.GutterFontSize, selected ? Theme.GutterSelected : Theme.Gutter);
            dc.DrawText(num, new Point(_gutter - num.WidthIncludingTrailingWhitespace - Look.GutterRightPad, y + (_rowHeight - num.Height) / 2));

            var s = LineAt(n);
            if (s.Length > maxVisibleChars) s = s[..maxVisibleChars];
            if (s.Length == 0) continue;
            var ft = Text(s, Look.FontSize, Theme.Foreground);
            var origin = new Point(textX + Look.TextLeftPad - _xOffset, y + Math.Floor(Look.LineGap / 2));
            if (Prefs.LevelColors && Look.LevelRange(s) is (int ls, int ll, bool err))
                ft.SetForegroundBrush(err ? Theme.Error : Theme.Warn, ls, ll);
            dc.PushClip(new RectangleGeometry(new Rect(textX, y, Math.Max(0, w - textX), _rowHeight)));
            if (needle.Length > 0)
            {
                string hay = IgnoreCase ? Look.FoldAscii(s) : s;
                bool first = n == CurrentMatchLine;
                int at = hay.IndexOf(needle, StringComparison.Ordinal);
                while (at >= 0)
                {
                    var g = ft.BuildHighlightGeometry(origin, at, needle.Length);
                    if (g != null) dc.DrawGeometry(first ? Theme.CurrentMatch : Theme.OtherMatch, null, g);
                    // 로그 단계 색 위에 겹쳐도 읽히도록 나머지 일치는 기본 글자색으로
                    ft.SetForegroundBrush(first ? Theme.CurrentMatchText : Theme.Foreground, at, needle.Length);
                    first = false;
                    at = hay.IndexOf(needle, at + needle.Length, StringComparison.Ordinal);
                }
            }
            dc.DrawText(ft, origin);
            dc.Pop();
        }
        dc.Pop();
    }

    // 마우스·키보드

    int LineAtY(double y)
    {
        int n = TopLine + (int)(Math.Clamp(y, 0, Math.Max(0, TextHeight - 1)) / _rowHeight);
        return Math.Clamp(n, 0, Math.Max(0, LineCount - 1));
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonDown(e);
        var p = e.GetPosition(this);
        if (p.X > ViewWidth || p.Y > TextHeight) return;   // 스크롤 막대
        Focus();
        if (LineCount == 0) return;
        int n = LineAtY(p.Y);
        if (Keyboard.Modifiers.HasFlag(ModifierKeys.Shift) && Anchor != null) CursorLine = n; else { Anchor = n; CursorLine = n; }
        _dragging = CaptureMouse();
        InvalidateVisual();
        SelectionChanged?.Invoke();
        e.Handled = true;
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        base.OnMouseMove(e);
        if (!_dragging || Anchor == null || LineCount == 0) return;
        var p = e.GetPosition(this);
        if (p.Y < 0) UserScrollTo(TopLine - 1); else if (p.Y > TextHeight) UserScrollTo(TopLine + 1);
        CursorLine = LineAtY(p.Y);
        InvalidateVisual();
        SelectionChanged?.Invoke();
    }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonUp(e);
        if (_dragging) { _dragging = false; ReleaseMouseCapture(); }
    }

    protected override void OnMouseWheel(MouseWheelEventArgs e)
    {
        base.OnMouseWheel(e);
        e.Handled = true;
        if (Keyboard.Modifiers.HasFlag(ModifierKeys.Shift))
        {
            if (_h.Visibility != Visibility.Visible) return;
            _xOffset = Math.Clamp(_xOffset - e.Delta / 120.0 * _charWidth * 6, 0, Math.Max(0, ContentWidth - ViewWidth));
            UpdateScrollers();
            InvalidateVisual();
            return;
        }
        _pendingScroll -= e.Delta / 120.0 * SystemParameters.WheelScrollLines;
        int lines = (int)_pendingScroll;
        if (lines != 0) { _pendingScroll -= lines; UserScrollTo(TopLine + lines); }
    }

    void Move(int delta, bool extend)
    {
        if (LineCount == 0) return;
        long target = (long)(CursorLine ?? TopLine) + delta;
        int c = (int)Math.Clamp(target, 0, LineCount - 1);
        if (!extend || Anchor == null) Anchor = c;
        CursorLine = c;
        ScrollToLine(c, false);
        InvalidateVisual();
        SelectionChanged?.Invoke();
        UserScrolled?.Invoke();
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        bool shift = Keyboard.Modifiers.HasFlag(ModifierKeys.Shift), ctrl = Keyboard.Modifiers.HasFlag(ModifierKeys.Control);
        switch (e.Key)
        {
            case Key.Up: Move(-1, shift); break;
            case Key.Down: Move(1, shift); break;
            case Key.PageUp: Move(-VisibleRows, shift); break;
            case Key.PageDown: Move(VisibleRows, shift); break;
            case Key.Home when ctrl: Move(int.MinValue / 2, shift); break;
            case Key.End when ctrl: Move(int.MaxValue / 2, shift); break;
            case Key.Home: UserScrollTo(0); break;
            case Key.End: UserScrollTo(MaxTop); break;
            case Key.Left when _h.Visibility == Visibility.Visible:
                _xOffset = Math.Max(0, _xOffset - _charWidth * 4); UpdateScrollers(); InvalidateVisual(); break;
            case Key.Right when _h.Visibility == Visibility.Visible:
                _xOffset = Math.Min(Math.Max(0, ContentWidth - ViewWidth), _xOffset + _charWidth * 4); UpdateScrollers(); InvalidateVisual(); break;
            case Key.A when ctrl: SelectAll(); break;
            case Key.C when ctrl: CopyRequested?.Invoke(); break;
            default: return;
        }
        e.Handled = true;
    }

    public void SelectAll()
    {
        if (LineCount == 0) return;
        Anchor = 0; CursorLine = LineCount - 1;
        InvalidateVisual();
        SelectionChanged?.Invoke();
    }

    protected override void OnGotKeyboardFocus(KeyboardFocusChangedEventArgs e) { base.OnGotKeyboardFocus(e); InvalidateVisual(); }
    protected override void OnLostKeyboardFocus(KeyboardFocusChangedEventArgs e) { base.OnLostKeyboardFocus(e); InvalidateVisual(); }
}

/// 큰 파일 전용 읽기 화면. 보이는 줄만 그때그때 읽는다.
public sealed class LargeTab : ITab
{
    public string TabId { get; }
    public string? FilePath { get; }
    public int CodePage { get; private set; }
    public bool IsDirty => false;
    public string DisplayName => Path.GetFileName(FilePath) ?? "?";
    public FrameworkElement View => _root;
    public event Action? TitleChanged { add { } remove { } }   // 대용량 보기는 제목이 안 바뀐다

    LineIndex _index;
    ScanJob _job = new(), _searchJob = new();
    bool _scanning, _rescanNeeded, _missing, _followPaused, _searching, _closed;
    int _displayed, _newWhilePaused;
    int? _pendingTop;
    DateTime _lastTick = DateTime.MinValue;
    FileId? _fileId;
    readonly bool _binary;

    readonly Grid _root = new();
    readonly LinesView _lines = new();
    readonly TextBox _search, _lineBox;
    readonly ToggleButton _matchCase = new() { Content = "Aa", Width = 32, MinHeight = 28, Margin = new Thickness(6, 0, 0, 0), ToolTip = "대소문자 구분 (끄면 영문 대소문자를 무시합니다. UTF-8 파일만)" };
    readonly ProgressBar _spinner = new() { IsIndeterminate = true, Width = 40, Height = 4, Margin = new Thickness(10, 0, 0, 0), Visibility = Visibility.Collapsed, VerticalAlignment = VerticalAlignment.Center };
    readonly TextBlock _result = new() { Margin = new Thickness(10, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center, MaxWidth = 240, TextTrimming = TextTrimming.CharacterEllipsis };
    readonly CheckBox _follow = new() { Content = "끝까지 따라가기", VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(16, 0, 0, 0),
        ToolTip = "파일 끝에 새 줄이 붙으면 따라 내려갑니다. 위로 스크롤하면 멈추고, Ctrl+End로 다시 켭니다." };
    readonly NoticeLine _notice = new();
    readonly StatusLine _status = new();
    readonly Border _bar = new() { BorderThickness = new Thickness(0, 0, 0, 1), Padding = new Thickness(10, 5, 12, 5) };
    readonly DispatcherTimer _watch = new() { Interval = TimeSpan.FromMilliseconds(500) };

    LargeTab(string tabId, string path, FileReader reader, int topLine, int? codePage)
    {
        TabId = tabId;
        FilePath = path;
        _index = new LineIndex(reader);
        var sample = reader.Read(0, 4 << 20);
        _binary = TextCodec.LooksBinary(sample);
        CodePage = codePage ?? TextCodec.Detect(sample, reader.Size > sample.Length).CodePage;
        _pendingTop = topLine > 0 ? topLine : null;
        _fileId = FileId.Of(reader.Handle);

        var (searchHost, search) = Ui.PlaceholderBox("찾기 (Enter 다음, Shift+Enter 이전)", 320);
        _search = search;
        var (lineHost, lineBox) = Ui.PlaceholderBox("줄 번호로 이동 (Ctrl+G)", 170);
        _lineBox = lineBox;
        _search.KeyDown += (_, e) =>
        {
            if (e.Key == Key.Enter) { e.Handled = true; SearchEntered(!Keyboard.Modifiers.HasFlag(ModifierKeys.Shift)); }
            else if (e.Key == Key.Escape) { e.Handled = true; CancelSearch(); }
        };
        _search.TextChanged += (_, _) => { if (_search.Text.Length == 0) { _searchJob.Cancelled = true; _searchJob = new(); _lines.Highlight = ""; _lines.CurrentMatchLine = null; SetResult(""); } };
        _lineBox.KeyDown += (_, e) => { if (e.Key == Key.Enter) { e.Handled = true; LineEntered(); } };
        _matchCase.IsChecked = !Prefs.IgnoreCase;
        _matchCase.Click += (_, _) => { Prefs.IgnoreCase = _matchCase.IsChecked != true; _lines.IgnoreCase = IgnoreCaseActive; };
        var prev = IconButton("", "이전 결과 (Shift+F3)");
        var next = IconButton("", "다음 결과 (F3)");
        prev.Click += (_, _) => RunSearch(false);
        next.Click += (_, _) => RunSearch(true);
        _follow.Click += (_, _) => FollowToggled();

        var left = new StackPanel { Orientation = Orientation.Horizontal };
        left.Children.Add(searchHost);
        left.Children.Add(_matchCase);
        var nav = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(8, 0, 0, 0) };
        nav.Children.Add(prev); nav.Children.Add(next);
        left.Children.Add(nav);
        left.Children.Add(_spinner);
        left.Children.Add(_result);
        var right = new StackPanel { Orientation = Orientation.Horizontal };
        right.Children.Add(lineHost);
        right.Children.Add(_follow);
        var dock = new DockPanel { LastChildFill = true };
        DockPanel.SetDock(right, Dock.Right);
        dock.Children.Add(right);
        dock.Children.Add(left);
        _bar.Child = dock;

        _lines.Provider = n => LineText(n);
        _lines.SelectionChanged += UpdateStatus;
        _lines.UserScrolled += UserScrolled;
        _lines.CopyRequested += CopySelection;
        _lines.IgnoreCase = IgnoreCaseActive;

        for (int i = 0; i < 4; i++) _root.RowDefinitions.Add(new RowDefinition { Height = i == 2 ? new GridLength(1, GridUnitType.Star) : GridLength.Auto });
        Grid.SetRow(_bar, 0); Grid.SetRow(_notice, 1); Grid.SetRow(_lines, 2); Grid.SetRow(_status, 3);
        _root.Children.Add(_bar); _root.Children.Add(_notice); _root.Children.Add(_lines); _root.Children.Add(_status);

        if (_binary) _notice.Show("글자 파일이 아닌 것 같습니다. 읽을 수 없는 바이트는 ·로 바꿔 보여 줍니다.");
        ApplyTheme();
        Theme.Changed += ApplyTheme;
        Prefs.Changed += ApplyPrefs;
        _watch.Tick += (_, _) => Poll();
        _watch.Start();
        StartScan();
    }

    public static LargeTab? Open(string tabId, string path, int topLine, int? codePage)
    {
        var r = FileReader.Open(path);
        return r == null ? null : new LargeTab(tabId, path, r, topLine, codePage);
    }

    static Button IconButton(string glyph, string tip) => new()
    {
        Content = new TextBlock { Text = glyph, FontFamily = new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"), FontSize = 12 },
        Width = 32, MinHeight = 28, ToolTip = tip, Margin = new Thickness(0, 0, 2, 0),
    };

    void ApplyTheme() { _bar.Background = Theme.Bar; _bar.BorderBrush = Theme.Separator; _result.Foreground = Theme.Secondary; }
    void ApplyPrefs() { _lines.ApplyFont(); _lines.InvalidateVisual(); }

    public void FocusContent() => _lines.Dispatcher.BeginInvoke(() => _lines.Focus(), DispatcherPriority.Input);

    /// 대소문자 무시는 영문 바이트가 늘 영문인 인코딩(UTF-8·Latin-1)에서만 쓴다
    bool IgnoreCaseActive => Prefs.IgnoreCase && TextCodec.AsciiSafe(CodePage);

    string LineText(int n)
    {
        var s = _index.LineText(n, CodePage);
        if (s.Any(c => c < 32 && c != '\t'))
            s = string.Create(s.Length, s, (span, src) => { for (int i = 0; i < src.Length; i++) span[i] = src[i] < 32 && src[i] != '\t' ? '·' : src[i]; });
        return s.Replace("\t", "    ");
    }

    // 색인

    void StartScan()
    {
        if (_scanning) { _rescanNeeded = true; return; }
        _scanning = true;
        var job = _job;
        var idx = _index;
        var d = _root.Dispatcher;
        Task.Run(() =>
        {
            idx.Scan(() => d.BeginInvoke(() => ProgressTick(false)), () => job.Cancelled);
            d.BeginInvoke(() =>
            {
                if (!ReferenceEquals(_job, job) || _closed) return;
                _scanning = false;
                ProgressTick(true);
                if (_rescanNeeded) { _rescanNeeded = false; _index.Reader.RefreshSize(); StartScan(); }
            });
        });
    }

    void ProgressTick(bool final)
    {
        if (_closed) return;
        var now = DateTime.UtcNow;
        if (!final && (now - _lastTick).TotalMilliseconds < 150) return;
        _lastTick = now;
        int c = _index.LineCount;
        if (c != _displayed)
        {
            int old = _displayed;
            _displayed = c;
            if (old > 0) _lines.InvalidateLine(old - 1);
            _lines.SetLineCount(c);
            if (_follow.IsChecked == true && c > 0) _lines.ScrollToTop(c);
            if (_followPaused && old > 0 && c > old) _newWhilePaused += c - old;
        }
        else if (final && c > 0) _lines.InvalidateLine(c - 1);
        if (_pendingTop is int top && top < c) { _pendingTop = null; _lines.ScrollToTop(top); }
        if (_index.IsDone) _lines.EmptyText = _index.Reader.Size == 0 ? "빈 파일입니다" : null;
        UpdateStatus();
    }

    void UpdateStatus()
    {
        long size = _index.Reader.Size;
        bool counting = !_index.IsDone && size > 0 && !_missing;
        var parts = new List<string>();
        if (_lines.Selection is (int lo, int hi))
            parts.Add(hi > lo ? $"{hi - lo + 1:N0}줄 선택" : $"줄 {lo + 1:N0}");
        parts.Add((counting ? "약 " : "") + $"{_displayed:N0}줄");
        parts.Add(FormatSize(size));
        parts.Add(_binary ? "바이너리" : TextCodec.Name(CodePage));
        parts.Add("읽기 전용");
        if (_follow.IsChecked == true) parts.Add("따라가는 중");
        else if (_followPaused) parts.Add(_newWhilePaused > 0 ? $"따라가기 멈춤, 새 줄 +{_newWhilePaused:N0} (Ctrl+End로 다시)" : "따라가기 멈춤 (Ctrl+End로 다시)");
        _status.SetProgress(counting ? (double)_index.ScannedBytes / size : null);
        _status.Set(parts.ToArray());
    }

    internal static string FormatSize(long b) => b switch
    {
        < 1024 => $"{b}바이트",
        < 1024 * 1024 => $"{b / 1024.0:0.#}KB",
        < 1024L * 1024 * 1024 => $"{b / 1048576.0:0.#}MB",
        _ => $"{b / 1073741824.0:0.##}GB",
    };

    // 따라가기

    void UserScrolled()
    {
        if (_follow.IsChecked == true && !_lines.IsAtBottom)
        {
            _follow.IsChecked = false; _followPaused = true; _newWhilePaused = 0; UpdateStatus();
        }
        else if (_followPaused && _lines.IsAtBottom)
        {
            _follow.IsChecked = true; _followPaused = false; _newWhilePaused = 0; UpdateStatus();
        }
    }

    void FollowToggled()
    {
        _followPaused = false;
        _newWhilePaused = 0;
        if (_follow.IsChecked == true && _displayed > 0) _lines.ScrollToTop(_displayed);
        UpdateStatus();
    }

    // 파일 감시(로그처럼 계속 커지는 파일). 0.5초마다 크기를 본다.

    void Poll()
    {
        if (_closed || FilePath == null) return;
        if (!File.Exists(FilePath))
        {
            if (!_missing)
            {
                _missing = true;
                // 붙잡고 있으면 로그 프로그램이 같은 이름으로 새로 못 만들 수 있어 바로 놓는다
                _job.Cancelled = true;
                _job = new ScanJob();
                _scanning = false;
                _rescanNeeded = false;
                _index.Reader.Dispose();
                _displayed = 0;
                _lines.SetLineCount(0);
                _lines.InvalidateLines();
                _lines.EmptyText = "파일이 없습니다";
                _notice.Show("파일이 없어졌습니다. 같은 이름으로 다시 생기면 이어서 읽습니다.");
                UpdateStatus();
            }
            return;
        }
        if (_missing) { Reopen(); return; }
        // 로그 교체(이름 바꾸고 같은 이름으로 새로 만듦): 열어 둔 파일과 경로의 파일이 다른 파일이 된다
        var pathId = FileId.OfPath(FilePath);
        if (pathId != null && _fileId != null && pathId != _fileId) { Reopen(); return; }
        long old = _index.Reader.Size;
        long now = _index.Reader.RefreshSize();
        if (now < old) Reopen();
        else if (now > old) { _index.InvalidateCache(); StartScan(); }
    }

    void Reopen()
    {
        if (FilePath == null) return;
        var r = FileReader.Open(FilePath);
        if (r == null) return;
        int keepTop = _lines.TopLine;
        bool wasMissing = _missing;
        _missing = false;
        _job.Cancelled = true;
        _job = new ScanJob();
        _scanning = false;
        _rescanNeeded = false;
        if (!wasMissing) _index.Reader.Dispose();
        _index = new LineIndex(r);
        _fileId = FileId.Of(r.Handle);
        _displayed = 0;
        if (_follow.IsChecked != true && keepTop > 0) _pendingTop = keepTop;
        _lines.SetLineCount(0);
        _lines.InvalidateLines();
        _lines.EmptyText = null;
        _notice.Show(wasMissing ? "파일이 다시 생겨서 새로 읽었습니다." : "파일이 새로 만들어지거나 줄어들어 처음부터 다시 읽었습니다.", 6);
        StartScan();
    }

    void CopySelection()
    {
        if (_lines.Selection is not (int lo, int hi)) return;
        if (hi - lo + 1 > 200_000) { Ui.Error("너무 많은 줄을 골랐습니다", "한 번에 20만 줄까지 복사할 수 있습니다."); return; }
        var sb = new StringBuilder();
        for (int n = lo; n <= hi; n++) { if (n > lo) sb.Append("\r\n"); sb.Append(_index.LineText(n, CodePage, 1 << 20)); }
        try { Clipboard.SetText(sb.ToString()); } catch { }
    }

    // 찾기·줄 이동

    void SetResult(string s, bool busy = false)
    {
        _searching = busy;
        _result.Text = s;
        _spinner.Visibility = busy ? Visibility.Visible : Visibility.Collapsed;
    }

    void CancelSearch()
    {
        if (!_searching) return;
        _searchJob.Cancelled = true;
        SetResult("찾기 멈춤");
    }

    void SearchEntered(bool forward)
    {
        _lines.Highlight = _search.Text;
        if (_search.Text.Length > 0) RunSearch(forward);
    }

    void RunSearch(bool forward)
    {
        var q = _search.Text;
        _lines.Highlight = q;
        if (q.Length == 0) { _search.Focus(); return; }
        byte[] needle;
        try { needle = TextCodec.Get(CodePage).GetBytes(q); }
        catch { SetResult("이 인코딩으로 찾을 수 없는 글자"); return; }
        _searchJob.Cancelled = true;
        var job = new ScanJob();
        _searchJob = job;
        var idx = _index;
        bool ignore = IgnoreCaseActive;
        long? fwd = null, bwd = null;
        if (_lines.CursorLine is int c && idx.LineRange(c) is (long s, long e)) { if (forward) fwd = e; else bwd = s; }
        else if (forward) fwd = 0;
        SetResult("찾는 중", true);
        var d = _root.Dispatcher;
        Task.Run(() =>
        {
            var hit = idx.Search(needle, fwd, bwd, ignore, () => job.Cancelled);
            int? line = hit is { } h ? idx.LineForOffset(h.Offset) : null;
            d.BeginInvoke(() =>
            {
                if (!ReferenceEquals(_searchJob, job) || _closed) return;
                if (line is int ln && hit is { } hh)
                {
                    if (ln >= _displayed) { _displayed = idx.LineCount; _lines.SetLineCount(_displayed); }
                    _lines.CurrentMatchLine = ln;
                    _lines.Select(ln);
                    if (_follow.IsChecked == true && !_lines.IsAtBottom) { _follow.IsChecked = false; _followPaused = true; _newWhilePaused = 0; }
                    SetResult(hh.Wrapped ? (forward ? "처음부터 다시 찾음" : "끝에서부터 다시 찾음") : $"줄 {ln + 1:N0}");
                }
                else if (job.Cancelled) SetResult("찾기 멈춤");
                else { _lines.CurrentMatchLine = null; SetResult("찾는 내용 없음"); System.Media.SystemSounds.Beep.Play(); }
                UpdateStatus();
            });
        });
    }

    public void Find() { _search.Focus(); _search.SelectAll(); }
    public void FindNext() => RunSearch(true);
    public void FindPrevious() => RunSearch(false);
    public void Replace() { }
    public void GoToLine() { _lineBox.Focus(); _lineBox.SelectAll(); }

    void LineEntered()
    {
        if (!int.TryParse(_lineBox.Text.Trim().Replace(",", ""), out int n) || _displayed == 0) return;
        if (n > _displayed) SetResult($"마지막 줄은 {_displayed:N0}");
        else if (n < 1) SetResult("첫 줄로 이동");
        _lines.Select(Math.Clamp(n, 1, _displayed) - 1);
        UserScrolled();
        _lines.Focus();
    }

    public void ReopenWithEncoding(int cp)
    {
        CodePage = cp;
        _lines.IgnoreCase = IgnoreCaseActive;
        _lines.InvalidateLines();
        UpdateStatus();
    }

    // 탭

    public TabState MakeState() => new()
    {
        Id = TabId, Path = FilePath, CodePage = CodePage, TopLine = Math.Max(0, _pendingTop ?? _lines.TopLine), Large = true,
    };

    public void FlushBuffer(bool sync) { }
    public bool ConfirmClose() => true;
    public void CheckExternalChange() { }

    public void ClosedPermanently()
    {
        _closed = true;
        _watch.Stop();
        _job.Cancelled = true;
        _searchJob.Cancelled = true;
        Theme.Changed -= ApplyTheme;
        Prefs.Changed -= ApplyPrefs;
        if (!_missing) _index.Reader.Dispose();
    }
}

/// 파일 고유 번호(볼륨 + 파일 번호). 이름이 같아도 새로 만든 파일이면 다르다.
public sealed record FileId(uint Volume, uint High, uint Low)
{
    [System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)]
    struct Info
    {
        public uint Attributes;
        public System.Runtime.InteropServices.ComTypes.FILETIME Created, Accessed, Written;
        public uint Volume, SizeHigh, SizeLow, Links, IndexHigh, IndexLow;
    }

    [System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetFileInformationByHandle(Microsoft.Win32.SafeHandles.SafeFileHandle h, out Info info);

    public static FileId? Of(Microsoft.Win32.SafeHandles.SafeFileHandle h)
    {
        try { return GetFileInformationByHandle(h, out var i) ? new FileId(i.Volume, i.IndexHigh, i.IndexLow) : null; }
        catch { return null; }
    }

    public static FileId? OfPath(string path)
    {
        try
        {
            using var h = File.OpenHandle(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            return Of(h);
        }
        catch { return null; }
    }
}
