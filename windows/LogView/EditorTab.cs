using System;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using ICSharpCode.AvalonEdit;
using ICSharpCode.AvalonEdit.Document;
using ICSharpCode.AvalonEdit.Rendering;
using ICSharpCode.AvalonEdit.Search;
using LogView.Core;

namespace LogView;

/// 탭 하나가 가진 기능. 일반 편집기와 대용량 보기가 각자 구현한다.
public interface ITab
{
    string TabId { get; }
    string? FilePath { get; }
    string DisplayName { get; }
    bool IsDirty { get; }
    FrameworkElement View { get; }
    event Action? TitleChanged;
    TabState MakeState();
    void FlushBuffer(bool sync);
    bool ConfirmClose();
    void ClosedPermanently();
    void CheckExternalChange();
    void FocusContent();
    void Find();
    void FindNext();
    void FindPrevious();
    void Replace();
    void GoToLine();
    void ReopenWithEncoding(int codePage);
    int CodePage { get; }
}

/// ERROR·WARN 같은 로그 단계 단어에 글자색(보기 > 로그 단계 색)
sealed class LevelColorizer : DocumentColorizingTransformer
{
    protected override void ColorizeLine(DocumentLine line)
    {
        if (!Prefs.LevelColors || line.Length == 0) return;
        var text = CurrentContext.Document.GetText(line.Offset, Math.Min(line.Length, 200));
        if (Look.LevelRange(text) is not (int s, int len, bool err)) return;
        var brush = err ? Theme.Error : Theme.Warn;
        ChangeLinePart(line.Offset + s, line.Offset + s + len, el => el.TextRunProperties.SetForegroundBrush(brush));
    }
}

sealed class KoreanSearch : ICSharpCode.AvalonEdit.Search.Localization
{
    public override string MatchCaseText => "대소문자 구분";
    public override string MatchWholeWordsText => "단어 단위로";
    public override string UseRegexText => "정규식";
    public override string FindNextText => "다음 찾기 (F3)";
    public override string FindPreviousText => "이전 찾기 (Shift+F3)";
    public override string ErrorText => "찾을 수 없는 식: ";
    public override string NoMatchesFoundText => "찾는 내용 없음";
}

public sealed class EditorTab : ITab
{
    public string TabId { get; }
    public string? FilePath { get; private set; }
    public string UntitledName { get; }
    string? _saveDir;
    /// 새 문서를 저장할 때 처음 보여 줄 폴더
    public string? SaveDir { get => _saveDir; set { _saveDir = value; TitleChanged?.Invoke(); } }
    public string? Subtitle => FilePath != null ? System.IO.Path.GetDirectoryName(FilePath)
        : SaveDir != null ? "저장할 곳 " + SaveDir : null;
    public int CodePage { get; private set; }
    bool _bom;
    LineEnding _lineEnding;
    DateTime? _savedTime;
    bool _dirty;
    bool _askingExternal;
    readonly TextEditor _editor;
    readonly SearchPanel _search;
    readonly StatusLine _status = new();
    readonly DispatcherTimer _bufferTimer = new() { Interval = TimeSpan.FromMilliseconds(800) };
    readonly Grid _root = new();

    public event Action? TitleChanged;
    public FrameworkElement View => _root;
    public string DisplayName => FilePath != null ? Path.GetFileName(FilePath) : UntitledName;
    public bool IsDirty
    {
        get => _dirty;
        private set { if (_dirty != value) { _dirty = value; TitleChanged?.Invoke(); } }
    }

    public EditorTab(string tabId, string? path, string untitledName, string text, int codePage, bool bom, LineEnding le, bool dirty, int selection)
    {
        TabId = tabId;
        FilePath = path;
        UntitledName = untitledName;
        CodePage = codePage;
        _bom = bom;
        _lineEnding = le;
        _dirty = dirty;
        _savedTime = path != null ? MTime(path) : null;

        _editor = new TextEditor
        {
            ShowLineNumbers = true,
            FontFamily = Look.Mono,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Padding = new Thickness(Look.TextLeftPad - 2, 4, 0, 0),
        };
        _editor.Options.EnableHyperlinks = false;
        _editor.Options.EnableEmailHyperlinks = false;
        _editor.Options.EnableRectangularSelection = true;
        _editor.Options.AllowScrollBelowDocument = false;
        _editor.Document.Text = text;
        _editor.Document.UndoStack.ClearAll();
        _editor.TextArea.Caret.Offset = Math.Clamp(selection, 0, _editor.Document.TextLength);
        _editor.TextArea.TextView.LineTransformers.Add(new LevelColorizer());
        _search = SearchPanel.Install(_editor.TextArea);
        _search.Localization = new KoreanSearch();

        _editor.TextChanged += (_, _) =>
        {
            IsDirty = FilePath != null || _editor.Document.TextLength > 0;
            UpdateStatus();
            _bufferTimer.Stop();
            _bufferTimer.Start();
        };
        _bufferTimer.Tick += (_, _) => { _bufferTimer.Stop(); FlushBuffer(false); MainWindow.Instance?.ScheduleSessionSave(); };
        _editor.TextArea.Caret.PositionChanged += (_, _) => UpdateStatus();
        _editor.TextArea.SelectionChanged += (_, _) => UpdateStatus();

        // 파일을 끌어다 놓으면 글자로 넣지 않고 새 탭으로 연다
        _editor.AllowDrop = true;
        _editor.PreviewDragOver += MainWindow.FileDragOver;
        _editor.PreviewDragEnter += MainWindow.FileDragOver;
        _editor.PreviewDrop += MainWindow.FileDrop;

        Grid.SetRow(_editor, 0);
        Grid.SetRow(_status, 1);
        _root.RowDefinitions.Add(new RowDefinition());
        _root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        _root.Children.Add(_editor);
        _root.Children.Add(_status);

        ApplyPrefs();
        ApplyTheme();
        Prefs.Changed += ApplyPrefs;
        Theme.Changed += ApplyTheme;
        UpdateStatus();
        // 되살린 탭은 커서가 있는 곳을 보여 준다(처음 화면에 붙을 때 한 번)
        RoutedEventHandler? first = null;
        first = (_, _) => { _editor.Loaded -= first; _editor.ScrollToLine(_editor.TextArea.Caret.Line); };
        _editor.Loaded += first;
    }

    static DateTime? MTime(string p) { try { return File.GetLastWriteTimeUtc(p); } catch { return null; } }

    void ApplyPrefs()
    {
        _editor.FontSize = Look.FontSize;
        _editor.WordWrap = Prefs.Wrap;
        _editor.TextArea.TextView.Redraw();
    }

    void ApplyTheme()
    {
        _editor.Background = Theme.Background;
        _editor.Foreground = Theme.Foreground;
        _editor.LineNumbersForeground = Theme.Gutter;
        _editor.TextArea.SelectionBrush = Theme.Selection;
        _editor.TextArea.SelectionForeground = null;
        _editor.TextArea.SelectionBorder = null;
        _editor.TextArea.Caret.CaretBrush = Theme.Foreground;
        _editor.TextArea.TextView.Redraw();
    }

    public void FocusContent() => _editor.Dispatcher.BeginInvoke(() => { _editor.Focus(); _editor.TextArea.Focus(); }, DispatcherPriority.Input);

    void UpdateStatus()
    {
        var c = _editor.TextArea.Caret;
        int sel = _editor.SelectionLength;
        _status.Set(
            $"줄 {c.Line:N0}, 칸 {c.Column:N0}",
            sel > 0 ? $"{sel:N0}자 선택" : "",
            $"{_editor.Document.LineCount:N0}줄",
            TextCodec.Name(CodePage) + (_bom ? " (BOM)" : ""),
            TextCodec.LineEndingLabel(_lineEnding),
            IsDirty ? "수정됨, 자동 보관 중" : "저장됨");
    }

    public TabState MakeState() => new()
    {
        Id = TabId, Path = FilePath, UntitledName = FilePath == null ? UntitledName : null, Dirty = IsDirty,
        CodePage = CodePage, Bom = _bom, LineEnding = _lineEnding, Selection = _editor.TextArea.Caret.Offset, Large = false,
        SaveDir = FilePath == null ? SaveDir : null,
    };

    public void FlushBuffer(bool sync)
    {
        _bufferTimer.Stop();
        if (IsDirty) SessionStore.Shared.WriteBuffer(TabId, _editor.Document.Text, sync);
        else SessionStore.Shared.RemoveBuffer(TabId);
    }

    // 저장

    public bool Save() => FilePath == null ? SaveAs() : Write(FilePath);

    public bool SaveAs()
    {
        var d = new Microsoft.Win32.SaveFileDialog
        {
            FileName = FilePath != null ? Path.GetFileName(FilePath) : UntitledName + ".txt",
            Filter = "모든 파일 (*.*)|*.*|텍스트 (*.txt)|*.txt",
        };
        if ((FilePath != null ? Path.GetDirectoryName(FilePath) : SaveDir) is string dir) d.InitialDirectory = dir;
        if (d.ShowDialog(MainWindow.Instance) != true) return false;
        if (!Write(d.FileName)) return false;
        FilePath = d.FileName;
        _savedTime = MTime(FilePath);
        TitleChanged?.Invoke();
        UpdateStatus();
        MainWindow.Instance?.ScheduleSessionSave();
        return true;
    }

    bool Write(string path)
    {
        var data = TextCodec.Encode(_editor.Document.Text, CodePage, _bom, _lineEnding);
        if (data == null)
        {
            var r = MessageBox.Show(MainWindow.Instance!, $"{TextCodec.Name(CodePage)}(으)로는 저장할 수 없는 글자가 있습니다.\nUTF-8로 바꿔서 저장할까요?",
                "로그뷰", MessageBoxButton.OKCancel, MessageBoxImage.Question);
            if (r != MessageBoxResult.OK) return false;
            CodePage = TextCodec.Utf8;
            _bom = false;
            data = TextCodec.Encode(_editor.Document.Text, CodePage, false, _lineEnding);
        }
        if (data == null) return false;
        try
        {
            var tmp = path + ".logview-tmp";
            try
            {
                File.WriteAllBytes(tmp, data);
                File.Move(tmp, path, true);
            }
            catch { try { File.Delete(tmp); } catch { } throw; }
        }
        catch
        {
            try { File.WriteAllBytes(path, data); }
            catch (Exception e) { Ui.Error("저장하지 못했습니다", e.Message); return false; }
        }
        _savedTime = MTime(path);
        IsDirty = false;
        SessionStore.Shared.RemoveBuffer(TabId);
        UpdateStatus();
        MainWindow.Instance?.ScheduleSessionSave();
        return true;
    }

    public bool ConfirmClose()
    {
        if (!IsDirty) return true;
        var r = MessageBox.Show(MainWindow.Instance!, $"'{DisplayName}'의 변경 내용을 저장할까요?\n\n예: 저장   아니요: 저장 안 함   취소: 닫지 않음",
            "로그뷰", MessageBoxButton.YesNoCancel, MessageBoxImage.Question);
        return r switch { MessageBoxResult.Yes => Save(), MessageBoxResult.No => true, _ => false };
    }

    public void ClosedPermanently()
    {
        _bufferTimer.Stop();
        ReplaceWindow.Detach(_editor);
        Prefs.Changed -= ApplyPrefs;
        Theme.Changed -= ApplyTheme;
        SessionStore.Shared.RemoveBuffer(TabId);
    }

    // 디스크에서 다시 읽기

    public void CheckExternalChange()
    {
        if (FilePath == null || _askingExternal || MTime(FilePath) is not DateTime m || m == _savedTime) return;
        if (!IsDirty) { Reload(CodePage, keepOverride: false); return; }
        _askingExternal = true;
        try
        {
            var r = MessageBox.Show(MainWindow.Instance!, $"'{DisplayName}' 파일이 다른 곳에서 바뀌었습니다.\n디스크의 내용으로 다시 읽을까요? 여기서 고친 내용은 사라집니다.",
                "로그뷰", MessageBoxButton.YesNo, MessageBoxImage.Question);
            if (r == MessageBoxResult.Yes) Reload(CodePage, keepOverride: false); else _savedTime = m;
        }
        finally { _askingExternal = false; }
    }

    void Reload(int? codePage, bool keepOverride)
    {
        if (FilePath == null) return;
        byte[] data;
        try
        {
            // 로그를 쓰는 중인 파일도 읽을 수 있게 모두 공유해서 연다
            using var fs = new FileStream(FilePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            data = new byte[fs.Length];
            fs.ReadExactly(data);
        }
        catch { _savedTime = MTime(FilePath); return; }
        var dec = TextCodec.Decode(data, keepOverride ? codePage : null);
        int caret = _editor.TextArea.Caret.Offset;
        _editor.Document.Text = dec.Text;
        _editor.Document.UndoStack.ClearAll();
        CodePage = dec.CodePage;
        _bom = dec.Bom;
        _lineEnding = dec.LineEnding;
        _savedTime = MTime(FilePath);
        IsDirty = false;
        SessionStore.Shared.RemoveBuffer(TabId);
        _editor.TextArea.Caret.Offset = Math.Min(caret, _editor.Document.TextLength);
        UpdateStatus();
    }

    public void Revert()
    {
        if (FilePath == null) return;
        if (IsDirty && MessageBox.Show(MainWindow.Instance!, "저장한 내용으로 되돌릴까요? 여기서 고친 내용은 사라집니다.", "로그뷰",
                MessageBoxButton.OKCancel, MessageBoxImage.Question) != MessageBoxResult.OK) return;
        Reload(CodePage, keepOverride: true);
    }

    public void ReopenWithEncoding(int cp)
    {
        if (FilePath == null) return;
        if (IsDirty && MessageBox.Show(MainWindow.Instance!, "다른 인코딩으로 다시 읽을까요? 여기서 고친 내용은 사라집니다.", "로그뷰",
                MessageBoxButton.OKCancel, MessageBoxImage.Question) != MessageBoxResult.OK) return;
        Reload(cp, keepOverride: true);
    }

    public void SetSaveEncoding(int cp)
    {
        CodePage = cp;
        _bom = false;
        IsDirty = true;
        UpdateStatus();
        FlushBuffer(false);
    }

    public LineEnding LineEnding => _lineEnding;

    public void SetLineEnding(LineEnding le)
    {
        _lineEnding = le;
        IsDirty = true;
        UpdateStatus();
        FlushBuffer(false);
    }

    // 찾기·줄 이동

    public void Find()
    {
        if (_editor.SelectionLength > 0 && !_editor.SelectedText.Contains('\n')) _search.SearchPattern = _editor.SelectedText;
        _search.Open();
        _search.Reactivate();
    }

    // 찾기 막대를 Esc로 닫으면 결과가 지워져서, 다시 열고 찾는다
    public void FindNext() { if (string.IsNullOrEmpty(_search.SearchPattern)) Find(); else { if (_search.IsClosed) _search.Open(); _search.FindNext(); } }
    public void FindPrevious() { if (string.IsNullOrEmpty(_search.SearchPattern)) Find(); else { if (_search.IsClosed) _search.Open(); _search.FindPrevious(); } }

    public void Replace() => ReplaceWindow.Show(_editor, _search.SearchPattern);

    public void GoToLine()
    {
        if (Ui.AskLine(_editor.Document.LineCount) is not int n) return;
        var line = _editor.Document.GetLineByNumber(n);
        _editor.TextArea.Caret.Offset = line.Offset;
        _editor.ScrollToLine(n);
        FocusContent();
    }
}

/// 찾아 바꾸기 창(편집기 전용)
sealed class ReplaceWindow : Window
{
    static ReplaceWindow? _open;
    TextEditor _editor;
    readonly TextBox _find = new() { MinHeight = 28, VerticalContentAlignment = VerticalAlignment.Center };
    readonly TextBox _with = new() { MinHeight = 28, VerticalContentAlignment = VerticalAlignment.Center };
    readonly CheckBox _case = new() { Content = "대소문자 구분", Margin = new Thickness(0, 8, 0, 0) };
    readonly TextBlock _msg = new() { Margin = new Thickness(0, 8, 0, 0), Opacity = 0.7 };

    /// 탭을 닫으면 그 탭에 묶인 바꾸기 창도 닫는다
    public static void Detach(TextEditor editor) { if (_open?._editor == editor) _open.Close(); }

    public static void Show(TextEditor editor, string pattern)
    {
        if (_open != null) { _open._editor = editor; _open.Activate(); return; }
        _open = new ReplaceWindow(editor, editor.SelectionLength > 0 && !editor.SelectedText.Contains('\n') ? editor.SelectedText : pattern);
        _open.Closed += (_, _) => _open = null;
        _open.Show();
    }

    ReplaceWindow(TextEditor editor, string pattern)
    {
        _editor = editor;
        Title = "찾아 바꾸기";
        Width = 380;
        SizeToContent = SizeToContent.Height;
        ResizeMode = ResizeMode.NoResize;
        Owner = MainWindow.Instance;
        ShowInTaskbar = false;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        _find.Text = pattern;
        var next = new Button { Content = "다음 찾기", MinWidth = 84, IsDefault = true };
        var one = new Button { Content = "바꾸기", MinWidth = 84, Margin = new Thickness(8, 0, 0, 0) };
        var all = new Button { Content = "모두 바꾸기", MinWidth = 84, Margin = new Thickness(8, 0, 0, 0) };
        next.Click += (_, _) => FindNextMatch();
        one.Click += (_, _) => ReplaceOne();
        all.Click += (_, _) => ReplaceAll();
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 12, 0, 0) };
        buttons.Children.Add(next); buttons.Children.Add(one); buttons.Children.Add(all);
        var p = new StackPanel { Margin = new Thickness(16) };
        p.Children.Add(new TextBlock { Text = "찾을 내용" });
        p.Children.Add(_find);
        p.Children.Add(new TextBlock { Text = "바꿀 내용", Margin = new Thickness(0, 8, 0, 0) });
        p.Children.Add(_with);
        p.Children.Add(_case);
        p.Children.Add(_msg);
        p.Children.Add(buttons);
        Content = p;
        Loaded += (_, _) => { _find.Focus(); _find.SelectAll(); };
        KeyDown += (_, e) => { if (e.Key == System.Windows.Input.Key.Escape) Close(); };
    }

    StringComparison Cmp => _case.IsChecked == true ? StringComparison.Ordinal : StringComparison.OrdinalIgnoreCase;

    bool FindNextMatch()
    {
        var q = _find.Text;
        if (q.Length == 0) return false;
        var text = _editor.Document.Text;
        int from = _editor.SelectionStart + _editor.SelectionLength;
        int i = text.IndexOf(q, Math.Min(from, text.Length), Cmp);
        bool wrapped = false;
        if (i < 0) { i = text.IndexOf(q, 0, Cmp); wrapped = true; }
        if (i < 0) { _msg.Text = "찾는 내용 없음"; return false; }
        _editor.Select(i, q.Length);
        _editor.ScrollTo(_editor.Document.GetLineByOffset(i).LineNumber, 0);
        _msg.Text = wrapped ? "처음부터 다시 찾음" : "";
        return true;
    }

    void ReplaceOne()
    {
        if (_editor.SelectionLength > 0 && string.Equals(_editor.SelectedText, _find.Text, Cmp))
            _editor.Document.Replace(_editor.SelectionStart, _editor.SelectionLength, _with.Text);
        FindNextMatch();
    }

    void ReplaceAll()
    {
        var q = _find.Text;
        if (q.Length == 0) return;
        var text = _editor.Document.Text;
        int count = 0;
        var sb = new System.Text.StringBuilder(text.Length);
        int pos = 0;
        while (true)
        {
            int i = text.IndexOf(q, pos, Cmp);
            if (i < 0) break;
            sb.Append(text, pos, i - pos).Append(_with.Text);
            pos = i + q.Length;
            count++;
        }
        if (count == 0) { _msg.Text = "찾는 내용 없음"; return; }
        sb.Append(text, pos, text.Length - pos);
        _editor.Document.BeginUpdate();
        _editor.Document.Replace(0, _editor.Document.TextLength, sb.ToString());
        _editor.Document.EndUpdate();
        _msg.Text = $"{count:N0}곳 바꿈";
    }
}
