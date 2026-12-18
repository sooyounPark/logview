using System;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using Microsoft.Win32;

namespace LogView;

/// 화면 색. 윈도우 "앱 모드"(밝게/어둡게)를 따른다.
public static class Theme
{
    public static bool Dark { get; private set; }
    public static event Action? Changed;

    public static Brush Background = Brushes.White, Foreground = Brushes.Black, Gutter = Brushes.Gray, GutterSelected = Brushes.DimGray,
        Separator = Brushes.LightGray, Selection = Brushes.LightBlue, Secondary = Brushes.Gray, Bar = Brushes.WhiteSmoke,
        CurrentMatch = Brushes.Yellow, OtherMatch = Brushes.Yellow, CurrentMatchText = Brushes.Black, Error = Brushes.Red, Warn = Brushes.Orange;

    static Brush B(uint argb)
    {
        var b = new SolidColorBrush(Color.FromArgb((byte)(argb >> 24), (byte)(argb >> 16), (byte)(argb >> 8), (byte)argb));
        b.Freeze();
        return b;
    }

    public static void Refresh()
    {
        bool dark = false;
        try
        {
            using var k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            dark = k?.GetValue("AppsUseLightTheme") is int v && v == 0;
        }
        catch { }
        Dark = dark;
        if (dark)
        {
            Background = B(0xFF1E1F22); Foreground = B(0xFFDCDCDC); Gutter = B(0xFF6B7078); GutterSelected = B(0xFFB0B4BA);
            Separator = B(0xFF35373B); Selection = B(0xFF2F4F78); Secondary = B(0xFF9A9EA5); Bar = B(0xFF26282C);
            Error = B(0xFFFF6B66); Warn = B(0xFFF2A33A);
        }
        else
        {
            Background = B(0xFFFFFFFF); Foreground = B(0xFF1F1F1F); Gutter = B(0xFFA0A4AA); GutterSelected = B(0xFF505459);
            Separator = B(0xFFE3E4E6); Selection = B(0xFFCCE2FF); Secondary = B(0xFF6B6F75); Bar = B(0xFFF5F6F7);
            Error = B(0xFFD03030); Warn = B(0xFFB86E00);
        }
        // 찾기 강조: 지금 결과는 진한 노랑 + 검은 글자, 나머지는 옅게(글자색 그대로)
        CurrentMatch = B(0xFFFFD60A); CurrentMatchText = B(0xFF000000);
        OtherMatch = B(dark ? 0x66FFD60Au : 0x80FFE680u);
        Changed?.Invoke();
    }

    static Theme()
    {
        Refresh();
        SystemEvents.UserPreferenceChanged += (_, e) =>
        {
            if (e.Category == UserPreferenceCategory.General)
                Application.Current?.Dispatcher.BeginInvoke(new Action(Refresh));
        };
    }
}

/// 편집기와 대용량 보기가 같이 쓰는 모양 값
public static class Look
{
    public static readonly FontFamily Mono = new("Cascadia Mono, Consolas, D2Coding, Malgun Gothic");
    public static readonly Typeface MonoFace = new(Mono, FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
    public static double FontSize => Core.Prefs.FontSize * 96.0 / 72.0;   // 맥과 같은 pt 값을 WPF 단위로
    public static double GutterFontSize => Math.Max(9, Core.Prefs.FontSize - 2) * 96.0 / 72.0;
    public const double LineGap = 3;
    public const double GutterRightPad = 8, GutterLeftPad = 10, TextLeftPad = 8;
    public const int GutterMinDigits = 3;

    static readonly (string Word, bool Error)[] Levels = { ("FATAL", true), ("ERROR", true), ("WARNING", false), ("WARN", false) };

    /// 줄 앞쪽 200자 안에서 처음 나오는 로그 단계 단어 하나(위치, 길이, 오류인지)
    public static (int Start, int Length, bool Error)? LevelRange(string s)
    {
        int limit = Math.Min(s.Length, 200);
        (int, int, bool)? best = null;
        foreach (var (w, err) in Levels)
        {
            int from = 0;
            while (from < limit)
            {
                int i = s.IndexOf(w, from, Math.Max(0, limit - from), StringComparison.Ordinal);
                if (i < 0) break;
                if (Edge(s, i - 1) && Edge(s, i + w.Length))
                {
                    if (best == null || i < best.Value.Item1) best = (i, w.Length, err);
                    break;
                }
                from = i + 1;
            }
        }
        return best;
    }

    static bool Edge(string s, int i) => i < 0 || i >= s.Length || !(char.IsAsciiLetterOrDigit(s[i]) || s[i] == '_');

    /// 영문 대문자만 소문자로(길이 그대로라 위치를 원문에 그대로 쓸 수 있다)
    public static string FoldAscii(string s) => s.Any(c => c is >= 'A' and <= 'Z')
        ? string.Create(s.Length, s, (span, src) => { for (int i = 0; i < src.Length; i++) span[i] = src[i] is >= 'A' and <= 'Z' ? (char)(src[i] + 32) : src[i]; })
        : s;
}

/// 창 아래 한 줄 상태 표시
public sealed class StatusLine : Border
{
    readonly TextBlock _text = new() { VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis, FontSize = 12 };
    readonly ProgressBar _progress = new() { Width = 80, Height = 4, Minimum = 0, Maximum = 1, Margin = new Thickness(0, 0, 8, 0), Visibility = Visibility.Collapsed, VerticalAlignment = VerticalAlignment.Center };

    public StatusLine()
    {
        Height = 24;
        BorderThickness = new Thickness(0, 1, 0, 0);
        Padding = new Thickness(10, 0, 10, 0);
        var p = new StackPanel { Orientation = Orientation.Horizontal };
        p.Children.Add(_progress);
        p.Children.Add(_text);
        Child = p;
        ApplyTheme();
        Theme.Changed += ApplyTheme;
        Unloaded += (_, _) => Theme.Changed -= ApplyTheme;
        Loaded += (_, _) => { Theme.Changed -= ApplyTheme; Theme.Changed += ApplyTheme; ApplyTheme(); };
    }

    void ApplyTheme() { Background = Theme.Bar; BorderBrush = Theme.Separator; _text.Foreground = Theme.Secondary; }

    public void Set(params string[] parts) => _text.Text = string.Join("  ·  ", parts.Where(p => !string.IsNullOrEmpty(p)));

    public void SetProgress(double? v)
    {
        if (v is double d) { _progress.Value = d; _progress.Visibility = Visibility.Visible; }
        else _progress.Visibility = Visibility.Collapsed;
    }
}

/// 본문 위 한 줄 안내(파일이 없어짐, 다시 읽음 등). 색 띠 없이 글자만.
public sealed class NoticeLine : Border
{
    readonly TextBlock _text = new() { VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
    System.Windows.Threading.DispatcherTimer? _hide;

    public NoticeLine()
    {
        Height = 30;
        Padding = new Thickness(12, 0, 12, 0);
        BorderThickness = new Thickness(0, 0, 0, 1);
        Child = _text;
        Visibility = Visibility.Collapsed;
        ApplyTheme();
        Theme.Changed += ApplyTheme;
    }

    void ApplyTheme() { Background = Theme.Bar; BorderBrush = Theme.Separator; _text.Foreground = Theme.Foreground; }

    public void Show(string text, double? autoHideSeconds = null)
    {
        _hide?.Stop();
        _text.Text = text;
        Visibility = Visibility.Visible;
        if (autoHideSeconds is double s)
        {
            _hide = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(s) };
            _hide.Tick += (_, _) => { _hide.Stop(); Hide(); };
            _hide.Start();
        }
    }

    public void Hide() { _hide?.Stop(); Visibility = Visibility.Collapsed; }
}

public static class Ui
{
    /// 안내 글이 보이는 입력칸(WPF 기본 입력칸에는 안내 글 기능이 없다)
    public static (Grid Host, TextBox Box) PlaceholderBox(string hint, double width = double.NaN)
    {
        var box = new TextBox { VerticalContentAlignment = VerticalAlignment.Center, MinHeight = 28 };
        var tip = new TextBlock
        {
            Text = hint, IsHitTestVisible = false, VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(10, 0, 0, 0), Opacity = 0.55,
        };
        var g = new Grid { Width = width };
        g.Children.Add(box);
        g.Children.Add(tip);
        box.TextChanged += (_, _) => tip.Visibility = box.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        return (g, box);
    }

    public static void Error(string title, string detail) =>
        MessageBox.Show(Application.Current?.MainWindow!, detail, title, MessageBoxButton.OK, MessageBoxImage.Warning);

    /// 한 줄 입력 창. 취소하면 null.
    public static string? Ask(string title, string prompt, string initial = "")
    {
        var w = new Window
        {
            Title = title, Width = 360, SizeToContent = SizeToContent.Height, ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, Owner = Application.Current?.MainWindow, ShowInTaskbar = false,
        };
        var box = new TextBox { Text = initial, Margin = new Thickness(0, 8, 0, 12), MinHeight = 28, VerticalContentAlignment = VerticalAlignment.Center };
        var ok = new Button { Content = "확인", IsDefault = true, MinWidth = 80, Margin = new Thickness(0, 0, 8, 0) };
        var cancel = new Button { Content = "취소", IsCancel = true, MinWidth = 80 };
        ok.Click += (_, _) => w.DialogResult = true;
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        buttons.Children.Add(ok);
        buttons.Children.Add(cancel);
        var p = new StackPanel { Margin = new Thickness(16) };
        p.Children.Add(new TextBlock { Text = prompt, TextWrapping = TextWrapping.Wrap });
        p.Children.Add(box);
        p.Children.Add(buttons);
        w.Content = p;
        w.Loaded += (_, _) => { box.Focus(); box.SelectAll(); };
        return w.ShowDialog() == true ? box.Text : null;
    }

    public static int? AskLine(int maxLine)
    {
        var s = Ask("줄로 이동", $"1부터 {Math.Max(1, maxLine):N0}까지");
        if (s == null) return null;
        if (!int.TryParse(s.Trim().Replace(",", ""), out int n)) return null;
        return Math.Clamp(n, 1, Math.Max(1, maxLine));
    }
}
