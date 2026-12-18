using System;
using System.Collections.Generic;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using LogView.Core;

namespace LogView;

/// 그림 파일(png·jpg·gif 등)은 글자 대신 그림으로 보여 준다.
public sealed class ImageTab : ITab
{
    // svg는 글자로 고칠 일이 많아 편집기로 연다
    static readonly HashSet<string> Exts = new(StringComparer.OrdinalIgnoreCase)
        { ".png", ".jpg", ".jpeg", ".jfif", ".gif", ".bmp", ".tif", ".tiff", ".ico", ".webp", ".heic", ".heif" };

    public static bool Handles(string path) => Exts.Contains(Path.GetExtension(path));

    public string TabId { get; }
    public string? FilePath { get; }
    public int CodePage => TextCodec.Utf8;
    public bool IsDirty => false;
    public string DisplayName => Path.GetFileName(FilePath) ?? "?";
    public FrameworkElement View => _root;
    public event Action? TitleChanged { add { } remove { } }

    readonly DockPanel _root = new();
    readonly ScrollViewer _scroll = new() { Focusable = true };
    readonly Image _image = new() { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
    readonly StatusLine _status = new();
    int _pw, _ph;
    long _size;
    DateTime _modified;
    /// 창 크기에 맞춰 보는 중인지(직접 확대·축소하면 풀린다)
    bool _fitting = true;
    double _zoom = 1;

    ImageTab(string id, string path)
    {
        TabId = id;
        FilePath = path;
        RenderOptions.SetBitmapScalingMode(_image, BitmapScalingMode.HighQuality);
        _scroll.Content = _image;
        DockPanel.SetDock(_status, Dock.Bottom);
        _root.Children.Add(_status);
        _root.Children.Add(_scroll);
        ApplyTheme();
        Theme.Changed += ApplyTheme;
        _scroll.SizeChanged += (_, _) => UpdateStatus();
        _scroll.PreviewMouseWheel += (_, e) =>
        {
            if (Keyboard.Modifiers != ModifierKeys.Control) return;
            e.Handled = true;
            if (e.Delta > 0) ZoomIn(); else ZoomOut();
        };
        _image.MouseLeftButtonDown += (_, e) => { if (e.ClickCount == 2) ZoomReset(); };
    }

    public static ImageTab? Open(string id, string path)
    {
        var t = new ImageTab(id, path);
        return t.Load() ? t : null;
    }

    bool Load()
    {
        try
        {
            var bmp = new BitmapImage();
            using (var fs = new FileStream(FilePath!, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            {
                bmp.BeginInit();
                bmp.CacheOption = BitmapCacheOption.OnLoad;
                bmp.StreamSource = fs;
                bmp.EndInit();
            }
            bmp.Freeze();
            var fi = new FileInfo(FilePath!);
            _size = fi.Length;
            _modified = fi.LastWriteTimeUtc;
            BitmapSource src = Orient(bmp, ReadOrientation(FilePath!));
            if (!src.IsFrozen) src.Freeze();
            _pw = src.PixelWidth;
            _ph = src.PixelHeight;
            _image.Source = src;
            Apply();
            return true;
        }
        catch { return false; }
    }

    /// JPEG 등의 EXIF 회전 값(1~8). 없으면 1. 휴대폰 사진이 옆으로 눕지 않게 쓴다.
    static int ReadOrientation(string path)
    {
        try
        {
            using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var frame = BitmapFrame.Create(fs, BitmapCreateOptions.DelayCreation, BitmapCacheOption.None);
            if (frame.Metadata is BitmapMetadata md)
                foreach (var q in new[] { "/app1/ifd/{ushort=274}", "/ifd/{ushort=274}" })
                    if (md.ContainsQuery(q) && md.GetQuery(q) is ushort o) return o;
        }
        catch { }
        return 1;
    }

    static BitmapSource Orient(BitmapSource src, int o)
    {
        Transform? t = o switch
        {
            2 => new ScaleTransform(-1, 1),
            3 => new RotateTransform(180),
            4 => new ScaleTransform(1, -1),
            5 => new TransformGroup { Children = { new RotateTransform(90), new ScaleTransform(-1, 1) } },
            6 => new RotateTransform(90),
            7 => new TransformGroup { Children = { new RotateTransform(270), new ScaleTransform(-1, 1) } },
            8 => new RotateTransform(270),
            _ => null,
        };
        return t == null ? src : new TransformedBitmap(src, t);
    }

    void ApplyTheme() => _scroll.Background = Theme.Bar;

    void Apply()
    {
        if (_fitting)
        {
            // 창 안에 다 보이게. 작은 그림은 키우지 않는다.
            _scroll.HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled;
            _scroll.VerticalScrollBarVisibility = ScrollBarVisibility.Disabled;
            _image.Stretch = Stretch.Uniform;
            _image.StretchDirection = StretchDirection.DownOnly;
            _image.Width = double.NaN;
            _image.Height = double.NaN;
            _image.MaxWidth = _pw;
            _image.MaxHeight = _ph;
        }
        else
        {
            _scroll.HorizontalScrollBarVisibility = ScrollBarVisibility.Auto;
            _scroll.VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
            _image.Stretch = Stretch.Fill;
            _image.StretchDirection = StretchDirection.Both;
            _image.MaxWidth = double.PositiveInfinity;
            _image.MaxHeight = double.PositiveInfinity;
            _image.Width = _pw * _zoom;
            _image.Height = _ph * _zoom;
        }
        UpdateStatus();
    }

    double FitScale()
    {
        if (_pw <= 0 || _ph <= 0 || _scroll.ActualWidth <= 0) return 1;
        return Math.Min(1, Math.Min(_scroll.ActualWidth / _pw, _scroll.ActualHeight / _ph));
    }

    double CurrentScale => _fitting ? FitScale() : _zoom;

    void SetZoom(double z)
    {
        _zoom = Math.Clamp(z, 0.02, 32);
        _fitting = false;
        Apply();
    }

    public void ZoomIn() => SetZoom(CurrentScale * 1.25);
    public void ZoomOut() => SetZoom(CurrentScale / 1.25);
    /// 실제 크기 ↔ 창에 맞춤
    public void ZoomReset()
    {
        if (!_fitting && Math.Abs(_zoom - 1) < 0.001) { _fitting = true; Apply(); }
        else SetZoom(1);
    }

    void UpdateStatus()
    {
        var ext = Path.GetExtension(FilePath ?? "").TrimStart('.').ToUpperInvariant();
        _status.Set($"{_pw} × {_ph} 픽셀",
            $"{Math.Round(CurrentScale * 100)}%" + (_fitting ? " (창에 맞춤)" : ""),
            LargeTab.FormatSize(_size), ext,
            "Ctrl+휠·Ctrl± 확대·축소, Ctrl+0 실제 크기·창에 맞춤");
    }

    public TabState MakeState() => new() { Id = TabId, Path = FilePath };
    public void FlushBuffer(bool sync) { }
    public bool ConfirmClose() => true;
    public void ClosedPermanently() => Theme.Changed -= ApplyTheme;

    /// 창으로 돌아왔을 때 파일이 바뀌었으면 다시 읽는다
    public void CheckExternalChange()
    {
        try { if (FilePath != null && new FileInfo(FilePath).LastWriteTimeUtc != _modified) Load(); }
        catch { }
    }

    public void FocusContent() => _scroll.Focus();
    public void Find() { }
    public void FindNext() { }
    public void FindPrevious() { }
    public void Replace() { }
    public void GoToLine() { }
    public void ReopenWithEncoding(int codePage) { }
}
