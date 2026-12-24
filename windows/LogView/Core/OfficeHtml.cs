using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Net;
using System.Text;
using System.Text.RegularExpressions;
using System.Xml;
using System.Xml.Linq;

namespace LogView.Core;

/// 워드(docx)·엑셀(xlsx)·파워포인트(pptx)를 미리 보기용 HTML 한 장으로 바꾼다.
/// Office 없이 파일 안의 XML 을 직접 읽어 글·표·그림 위주로 그린다(원본과 모양이 다를 수 있음).
/// 화면(WPF)과 떨어져 있어 맥에서도 CoreTest 로 시험할 수 있다.
public static class OfficeHtml
{
    static readonly HashSet<string> Exts = new(StringComparer.OrdinalIgnoreCase)
        { ".docx", ".docm", ".dotx", ".xlsx", ".xlsm", ".xltx", ".pptx", ".pptm", ".ppsx", ".potx" };

    public static bool Handles(string path) => Exts.Contains(Path.GetExtension(path));

    public sealed record Result(string Html, string Kind, string Summary);

    public static Result Convert(string path)
    {
        using var pkg = new Pkg(path);
        var ext = Path.GetExtension(path).ToLowerInvariant();
        return ext switch
        {
            ".docx" or ".docm" or ".dotx" => new Docx(pkg).Render(),
            ".xlsx" or ".xlsm" or ".xltx" => new Xlsx(pkg).Render(),
            _ => new Pptx(pkg).Render(),
        };
    }

    // ───────────────────────── 공통 ─────────────────────────

    internal static readonly XNamespace W = "http://schemas.openxmlformats.org/wordprocessingml/2006/main";
    internal static readonly XNamespace R = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";
    internal static readonly XNamespace A = "http://schemas.openxmlformats.org/drawingml/2006/main";
    internal static readonly XNamespace P = "http://schemas.openxmlformats.org/presentationml/2006/main";
    internal static readonly XNamespace S = "http://schemas.openxmlformats.org/spreadsheetml/2006/main";
    internal static readonly XNamespace WP = "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing";
    internal static readonly XNamespace MC = "http://schemas.openxmlformats.org/markup-compatibility/2006";
    internal static readonly XNamespace WPS = "http://schemas.microsoft.com/office/word/2010/wordprocessingShape";
    internal static readonly XNamespace V = "urn:schemas-microsoft-com:vml";

    static readonly CultureInfo Inv = CultureInfo.InvariantCulture;

    internal static string Enc(string s) => WebUtility.HtmlEncode(s);
    // 속성 숫자 하나가 수백 자리로 늘어나지 않게 범위를 묶는다
    static double Sane(double v) => double.IsFinite(v) ? Math.Clamp(v, -1e7, 1e7) : 0;
    internal static string Px(double v) => Sane(v).ToString("0.##", Inv) + "px";
    internal static string Num(double v) => Sane(v).ToString("0.###", Inv);

    internal static double Attr(XElement? e, XName n, double def = 0) =>
        e?.Attribute(n) is XAttribute a && double.TryParse(a.Value, NumberStyles.Float, Inv, out var v) ? v : def;

    internal static string? Val(XElement? e, XName n) => e?.Attribute(n)?.Value;

    /// 켜짐/꺼짐 속성(<w:b/>, <w:b w:val="0"/>)
    internal static bool On(XElement? e, XNamespace ns)
    {
        if (e == null) return false;
        var v = Val(e, ns + "val");
        return v == null || !(v == "0" || v == "false" || v == "off" || v == "none");
    }

    /// 색은 6자리 16진수만 통과(스타일 주입 방지)
    internal static string? Hex(string? v) =>
        v != null && v.Length == 6 && v.All(Uri.IsHexDigit) ? "#" + v.ToLowerInvariant() : null;

    /// 글꼴 이름은 글자·숫자·공백·하이픈만(스타일 주입 방지)
    internal static string? Font(string? v)
    {
        if (string.IsNullOrWhiteSpace(v) || v.StartsWith("+") || v.Length > 64) return null;
        return v.All(c => char.IsLetterOrDigit(c) || c == ' ' || c == '-' || c == '_') ? $"'{v}'" : null;
    }

    /// 미리 보기 HTML 한도(넘으면 거기까지만)
    internal const int MaxHtml = 120 << 20;
    /// 칸·글 한 덩어리 글자 수 한도(엑셀 칸 한도와 같음)
    internal const int MaxText = 32767;
    internal static string Cap(string s) => s.Length > MaxText ? s[..MaxText] + "…" : s;

    const string Csp = "default-src 'none'; img-src data:; style-src 'unsafe-inline'";

    /// 본문 StringBuilder 앞뒤에 머리·꼬리를 붙여 한 번만 문자열로 만든다(큰 문서에서 복사본을 줄임)
    internal static string Page(string kind, string css, StringBuilder body) =>
        body.Insert(0, "<!doctype html><html lang=\"ko\"><head><meta charset=\"utf-8\">" +
                       $"<meta http-equiv=\"Content-Security-Policy\" content=\"{Csp}\">" +
                       "<style>" + BaseCss + css + "</style></head><body class=\"" + kind + "\">")
            .Append("</body></html>").ToString();

    const string BaseCss =
        "html,body{margin:0;padding:0}" +
        "body{font-family:'Malgun Gothic','맑은 고딕','Apple SD Gothic Neo',sans-serif;background:#e8e8e8;color:#000}" +
        ".missing{display:inline-block;border:1px dashed #999;color:#777;font-size:12px;padding:4px;box-sizing:border-box;background:#fafafa}";

    /// 압축 파일(zip) 안의 부품 읽기. 너무 큰 항목·DTD 는 거절한다
    internal sealed class Pkg : IDisposable
    {
        const long MaxPart = 64L << 20, MaxImages = 200L << 20;
        const int MaxDepth = 256;
        readonly ZipArchive _zip;
        readonly Dictionary<string, ZipArchiveEntry> _entries = new(StringComparer.OrdinalIgnoreCase);
        long _imageBytes;
        public bool ImagesSkipped;

        public Pkg(string path)
        {
            var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            try { _zip = new ZipArchive(fs, ZipArchiveMode.Read, leaveOpen: false); }
            catch { fs.Dispose(); throw new InvalidDataException("오피스 문서(zip)가 아닙니다"); }
            foreach (var e in _zip.Entries) _entries.TryAdd(e.FullName.TrimStart('/'), e);
        }

        public void Dispose() => _zip.Dispose();

        ZipArchiveEntry? Entry(string part) => _entries.TryGetValue(part.TrimStart('/'), out var e) ? e : null;

        public XDocument? Xml(string part)
        {
            var e = Entry(part);
            if (e == null || e.Length > MaxPart) return null;
            using var s = e.Open();
            var settings = new XmlReaderSettings { DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null, MaxCharactersInDocument = MaxPart * 2 };
            using var r = XmlReader.Create(s, settings);
            var doc = XDocument.Load(r);
            // 아주 깊게 중첩된 문서는 그리는 중 재귀가 넘치지 않게 거절
            if (doc.Root != null) CheckDepth(doc.Root, 1);
            return doc;
        }

        /// 그리는 쪽이 재귀라서, 너무 깊은 요소는 미리 거절한다(스택 넘침은 잡을 수 없음)
        public static XElement CheckDepth(XElement root, int startDepth)
        {
            var stack = new Stack<(XElement, int)>();
            stack.Push((root, startDepth));
            while (stack.Count > 0)
            {
                var (el, depth) = stack.Pop();
                if (depth > MaxDepth) throw new InvalidDataException("너무 깊게 중첩된 문서예요");
                foreach (var c in el.Elements()) stack.Push((c, depth + 1));
            }
            return root;
        }

        /// 큰 부품(엑셀 시트)을 통째로 트리로 올리지 않고 흘려 읽는 리더
        public XmlReader? Reader(string part)
        {
            var e = Entry(part);
            if (e == null || e.Length > MaxPart) return null;
            var settings = new XmlReaderSettings { DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null, MaxCharactersInDocument = MaxPart * 2, CloseInput = true, IgnoreWhitespace = true };
            return XmlReader.Create(e.Open(), settings);
        }

        public byte[]? Bytes(string part, long max)
        {
            var e = Entry(part);
            if (e == null || e.Length > max) return null;
            using var s = e.Open();
            using var ms = new MemoryStream();
            // zip 에 적힌 크기는 속일 수 있으므로 실제로 푼 양으로 한도를 지킨다(압축 폭탄 방지)
            var buf = new byte[81920];
            for (int n; (n = s.Read(buf, 0, buf.Length)) > 0;)
            {
                if (ms.Length + n > max) return null;
                ms.Write(buf, 0, n);
            }
            return ms.ToArray();
        }

        /// 그림을 data: 주소로. 브라우저가 못 그리는 형식(emf·wmf·tiff)이나 한도를 넘으면 null
        public string? ImageUri(string part)
        {
            var mime = Path.GetExtension(part).ToLowerInvariant() switch
            {
                ".png" => "image/png", ".jpg" or ".jpeg" or ".jpe" or ".jfif" => "image/jpeg", ".gif" => "image/gif",
                ".bmp" => "image/bmp", ".webp" => "image/webp", ".svg" => "image/svg+xml", ".ico" => "image/x-icon",
                _ => null,
            };
            if (mime == null) return null;
            var e = Entry(part);
            if (e == null) return null;
            if (_imageBytes + e.Length > MaxImages) { ImagesSkipped = true; return null; }
            var b = Bytes(part, Math.Min(32L << 20, MaxImages - _imageBytes));
            if (b == null) { ImagesSkipped = true; return null; }
            _imageBytes += b.Length;
            return $"data:{mime};base64,{System.Convert.ToBase64String(b)}";
        }

        /// 부품의 관계(rels): id → (대상 경로, 종류)
        public Dictionary<string, (string Target, string Type)> Rels(string part)
        {
            var map = new Dictionary<string, (string, string)>();
            var dir = part.Contains('/') ? part[..part.LastIndexOf('/')] : "";
            var relsPath = (dir.Length > 0 ? dir + "/" : "") + "_rels/" + part[(part.LastIndexOf('/') + 1)..] + ".rels";
            var doc = Xml(relsPath);
            if (doc?.Root == null) return map;
            foreach (var r in doc.Root.Elements())
            {
                var id = Val(r, "Id"); var target = Val(r, "Target"); var type = Val(r, "Type") ?? "";
                if (id == null || target == null || Val(r, "TargetMode") == "External") continue;
                map[id] = (Resolve(dir, target), type);
            }
            return map;
        }

        public static string Resolve(string dir, string target)
        {
            if (target.StartsWith("/")) return target.TrimStart('/');
            var parts = new List<string>(dir.Length > 0 ? dir.Split('/') : Array.Empty<string>());
            foreach (var seg in target.Split('/'))
            {
                if (seg == "..") { if (parts.Count > 0) parts.RemoveAt(parts.Count - 1); }
                else if (seg != "." && seg.Length > 0) parts.Add(seg);
            }
            return string.Join("/", parts);
        }

        /// 문서 본문 부품 경로(_rels/.rels 의 officeDocument)
        public string? MainPart()
        {
            foreach (var (_, (t, type)) in Rels(""))
                if (type.EndsWith("/officeDocument")) return t;
            return null;
        }
    }

    // ───────────────────────── 색(테마) ─────────────────────────

    internal sealed class ThemeColors
    {
        readonly Dictionary<string, string> _c = new();

        public ThemeColors(XDocument? theme)
        {
            var scheme = theme?.Descendants(A + "clrScheme").FirstOrDefault();
            if (scheme == null) return;
            foreach (var e in scheme.Elements())
            {
                var hex = Val(e.Element(A + "srgbClr"), "val") ?? Val(e.Element(A + "sysClr"), "lastClr");
                if (Hex(hex) is string h) _c[e.Name.LocalName] = h;
            }
        }

        public string? Get(string name)
        {
            name = name switch { "tx1" => "dk1", "bg1" => "lt1", "tx2" => "dk2", "bg2" => "lt2", _ => name };
            return _c.TryGetValue(name, out var v) ? v : null;
        }

        /// 엑셀 theme 번호(0=lt1, 1=dk1, 2=lt2, 3=dk2, 4~9=accent1~6)
        public string? ByIndex(int i) => i switch
        {
            0 => Get("lt1"), 1 => Get("dk1"), 2 => Get("lt2"), 3 => Get("dk2"),
            >= 4 and <= 9 => Get("accent" + (i - 3)), 10 => Get("hlink"), 11 => Get("folHlink"), _ => null,
        };

        /// DrawingML 색 요소(solidFill 안 등)를 #rrggbb 로. lumMod·lumOff·tint·shade 반영
        public string? Resolve(XElement? fill)
        {
            if (fill == null) return null;
            var c = fill.Elements().FirstOrDefault(e => e.Name.Namespace == A);
            if (c == null) return null;
            string? baseHex = c.Name.LocalName switch
            {
                "srgbClr" => Hex(Val(c, "val")),
                "schemeClr" => Get(Val(c, "val") ?? ""),
                "sysClr" => Hex(Val(c, "lastClr")),
                "prstClr" => Val(c, "val") switch { "white" => "#ffffff", "black" => "#000000", "red" => "#ff0000", "blue" => "#0000ff", "green" => "#008000", "yellow" => "#ffff00", "gray" => "#808080", _ => null },
                _ => null,
            };
            if (baseHex == null) return null;
            return Modify(baseHex, c);
        }

        static string Modify(string hex, XElement c)
        {
            double r = System.Convert.ToInt32(hex.Substring(1, 2), 16) / 255.0, g = System.Convert.ToInt32(hex.Substring(3, 2), 16) / 255.0, b = System.Convert.ToInt32(hex.Substring(5, 2), 16) / 255.0;
            foreach (var m in c.Elements())
            {
                double v = Attr(m, "val") / 100000.0;
                switch (m.Name.LocalName)
                {
                    case "lumMod": case "lumOff":
                        RgbToHsl(r, g, b, out var h, out var s, out var l);
                        l = m.Name.LocalName == "lumMod" ? l * v : l + v;
                        HslToRgb(h, s, Math.Clamp(l, 0, 1), out r, out g, out b);
                        break;
                    case "tint": r += (1 - r) * (1 - v); g += (1 - g) * (1 - v); b += (1 - b) * (1 - v); break;
                    case "shade": r *= v; g *= v; b *= v; break;
                }
            }
            return "#" + string.Concat(new[] { r, g, b }.Select(x => ((int)Math.Round(Math.Clamp(x, 0, 1) * 255)).ToString("x2")));
        }

        internal static string Tint(string hex, double tint)
        {
            int Ch(int i) { var c = System.Convert.ToInt32(hex.Substring(i, 2), 16); return (int)Math.Round(tint < 0 ? c * (1 + tint) : c + (255 - c) * tint); }
            return $"#{Math.Clamp(Ch(1), 0, 255):x2}{Math.Clamp(Ch(3), 0, 255):x2}{Math.Clamp(Ch(5), 0, 255):x2}";
        }

        static void RgbToHsl(double r, double g, double b, out double h, out double s, out double l)
        {
            double max = Math.Max(r, Math.Max(g, b)), min = Math.Min(r, Math.Min(g, b));
            l = (max + min) / 2; h = s = 0;
            if (max == min) return;
            double d = max - min;
            s = l > 0.5 ? d / (2 - max - min) : d / (max + min);
            h = max == r ? (g - b) / d + (g < b ? 6 : 0) : max == g ? (b - r) / d + 2 : (r - g) / d + 4;
            h /= 6;
        }

        static void HslToRgb(double h, double s, double l, out double r, out double g, out double b)
        {
            if (s == 0) { r = g = b = l; return; }
            double q = l < 0.5 ? l * (1 + s) : l + s - l * s, p = 2 * l - q;
            static double Hue(double p, double q, double t)
            {
                if (t < 0) t += 1; if (t > 1) t -= 1;
                if (t < 1.0 / 6) return p + (q - p) * 6 * t;
                if (t < 0.5) return q;
                if (t < 2.0 / 3) return p + (q - p) * (2.0 / 3 - t) * 6;
                return p;
            }
            r = Hue(p, q, h + 1.0 / 3); g = Hue(p, q, h); b = Hue(p, q, h - 1.0 / 3);
        }
    }

    // ───────────────────────── 워드 ─────────────────────────

    sealed class Docx
    {
        readonly Pkg _pkg;
        readonly string _main;
        readonly Dictionary<string, (string Target, string Type)> _rels;
        readonly Dictionary<string, XElement> _styles = new();
        readonly Dictionary<string, XElement> _abstractNums = new();
        readonly Dictionary<string, (string AbsId, XElement Num)> _nums = new();
        readonly Dictionary<string, int[]> _counters = new();
        XElement? _defaultRPr, _defaultPPr;
        readonly ThemeColors _theme;
        int _pages = 1, _tables, _images;
        bool _truncated;

        public Docx(Pkg pkg)
        {
            _pkg = pkg;
            _main = pkg.MainPart() ?? "word/document.xml";
            _rels = pkg.Rels(_main);
            var stylesDoc = pkg.Xml(Rel("/styles") ?? "word/styles.xml");
            if (stylesDoc?.Root != null)
            {
                foreach (var s in stylesDoc.Root.Elements(W + "style"))
                    if (Val(s, W + "styleId") is string id) _styles[id] = s;
                _defaultRPr = stylesDoc.Root.Element(W + "docDefaults")?.Element(W + "rPrDefault")?.Element(W + "rPr");
                _defaultPPr = stylesDoc.Root.Element(W + "docDefaults")?.Element(W + "pPrDefault")?.Element(W + "pPr");
            }
            var numDoc = pkg.Xml(Rel("/numbering") ?? "word/numbering.xml");
            if (numDoc?.Root != null)
            {
                foreach (var a in numDoc.Root.Elements(W + "abstractNum"))
                    if (Val(a, W + "abstractNumId") is string id) _abstractNums[id] = a;
                foreach (var n in numDoc.Root.Elements(W + "num"))
                    if (Val(n, W + "numId") is string id && Val(n.Element(W + "abstractNumId"), W + "val") is string abs) _nums[id] = (abs, n);
            }
            _theme = new ThemeColors(pkg.Xml(Rel("/theme") ?? "word/theme/theme1.xml"));
        }

        string? Rel(string typeSuffix) => _rels.Values.Where(r => r.Type.EndsWith(typeSuffix)).Select(r => r.Target).FirstOrDefault();

        public Result Render()
        {
            var doc = _pkg.Xml(_main) ?? throw new InvalidDataException("word/document.xml 이 없습니다");
            var body = doc.Root?.Element(W + "body") ?? throw new InvalidDataException("본문이 없습니다");
            var sect = body.Element(W + "sectPr");
            double pageW = Attr(sect?.Element(W + "pgSz"), W + "w", 11906) / 15.0;
            var mar = sect?.Element(W + "pgMar");
            double ml = Attr(mar, W + "left", 1440) / 15.0, mr = Attr(mar, W + "right", 1440) / 15.0;
            double mt = Attr(mar, W + "top", 1440) / 15.0, mb = Attr(mar, W + "bottom", 1440) / 15.0;
            var baseSize = Attr(_defaultRPr?.Element(W + "sz"), W + "val", 20) / 2.0;
            var baseFont = Font(Val(_defaultRPr?.Element(W + "rFonts"), W + "eastAsia") ?? Val(_defaultRPr?.Element(W + "rFonts"), W + "ascii"));

            var sb = new StringBuilder();
            sb.Append("<div class=\"page\">");
            Blocks(body.Elements(), sb);
            sb.Append("</div>");

            var css =
                $".page{{background:#fff;width:{Px(pageW)};min-height:{Px(pageW * 1.414)};margin:16px auto;padding:{Px(mt)} {Px(mr)} {Px(mb)} {Px(ml)};box-sizing:border-box;box-shadow:0 1px 4px rgba(0,0,0,.25);font-size:{Num(baseSize)}pt;{(baseFont != null ? $"font-family:{baseFont},'Malgun Gothic',sans-serif;" : "")}line-height:1.4;overflow-wrap:break-word}}" +
                ".page p{margin:0;min-height:1.2em;white-space:pre-wrap}" +
                ".page h1,.page h2,.page h3,.page h4,.page h5,.page h6{margin:.4em 0;white-space:pre-wrap}" +
                ".page table{border-collapse:collapse;margin:4px 0;max-width:100%}" +
                ".page td{border:1px solid #888;padding:2px 5px;vertical-align:top}" +
                ".page img{max-width:100%;height:auto;vertical-align:bottom}" +
                ".pb{border:0;border-top:2px dashed #bbb;margin:18px -40px}" +
                ".box{border:1px solid #bbb;padding:4px;margin:4px 0}";
            var summary = $"쪽 나눔 {_pages - 1}곳 · 표 {_tables}개 · 그림 {_images}개" + (_pkg.ImagesSkipped ? " · 그림 일부 생략(용량)" : "");
            return new Result(Page("docx", css, sb), "워드", summary);
        }

        void Blocks(IEnumerable<XElement> els, StringBuilder sb)
        {
            foreach (var e in els)
            {
                if (sb.Length > MaxHtml) { if (!_truncated) { _truncated = true; sb.Append("<p class=\"missing\">미리 보기 한도를 넘어 뒷부분은 생략했어요</p>"); } return; }
                if (e.Name == W + "p") Paragraph(e, sb);
                else if (e.Name == W + "tbl") Table(e, sb);
                else if (e.Name == W + "sdt") Blocks(e.Element(W + "sdtContent")?.Elements() ?? Enumerable.Empty<XElement>(), sb);
                else if (e.Name == W + "customXml" || e.Name == W + "ins" || e.Name == W + "smartTag") Blocks(e.Elements(), sb);
                else if (e.Name == MC + "AlternateContent") Blocks(Choice(e), sb);
            }
        }

        static IEnumerable<XElement> Choice(XElement alt) =>
            (alt.Element(MC + "Choice") ?? alt.Element(MC + "Fallback"))?.Elements() ?? Enumerable.Empty<XElement>();

        /// 스타일을 basedOn 사슬을 따라 찾아본다(가까운 것부터)
        IEnumerable<XElement> StyleChain(string? id)
        {
            for (int i = 0; id != null && i < 8 && _styles.TryGetValue(id, out var s); i++)
            {
                yield return s;
                id = Val(s.Element(W + "basedOn"), W + "val");
            }
        }

        int HeadingLevel(string? styleId, XElement? pPr)
        {
            var lvl = Val(pPr?.Element(W + "outlineLvl"), W + "val");
            foreach (var s in StyleChain(styleId))
            {
                var name = (Val(s.Element(W + "name"), W + "val") ?? "").ToLowerInvariant();
                if (name == "title") return 1;
                var m = Regex.Match(name, @"^heading (\d)$");
                if (m.Success) return Math.Min(6, int.Parse(m.Groups[1].Value));
                lvl ??= Val(s.Element(W + "pPr")?.Element(W + "outlineLvl"), W + "val");
            }
            return int.TryParse(lvl, out var l) && l < 6 ? l + 1 : 0;
        }

        /// 문단·글자 속성 하나를 직접 → 스타일 → 문서 기본 순서로 찾는다
        XElement? Prop(XElement? direct, string? styleId, string container, XName name)
        {
            if (direct?.Element(name) is XElement d) return d;
            foreach (var s in StyleChain(styleId))
                if (s.Element(W + container)?.Element(name) is XElement x) return x;
            return (container == "rPr" ? _defaultRPr : _defaultPPr)?.Element(name);
        }

        void Paragraph(XElement p, StringBuilder sb)
        {
            var pPr = p.Element(W + "pPr");
            var styleId = Val(pPr?.Element(W + "pStyle"), W + "val");
            if (On(pPr?.Element(W + "pageBreakBefore"), W)) PageBreak(sb);
            int h = HeadingLevel(styleId, pPr);
            var tag = h > 0 ? "h" + h : "p";
            var css = new StringBuilder();
            switch (Val(Prop(pPr, styleId, "pPr", W + "jc"), W + "val"))
            {
                case "center": css.Append("text-align:center;"); break;
                case "right" or "end": css.Append("text-align:right;"); break;
                case "both" or "distribute": css.Append("text-align:justify;"); break;
            }
            var ind = Prop(pPr, styleId, "pPr", W + "ind");
            var numPr = Prop(pPr, styleId, "pPr", W + "numPr");
            var (label, lvlInd) = ListLabel(numPr);
            ind ??= lvlInd;
            double left = Attr(ind, W + "left", Attr(ind, W + "start")) / 15.0, first = Attr(ind, W + "firstLine") / 15.0 - Attr(ind, W + "hanging") / 15.0;
            if (left != 0) css.Append($"margin-left:{Px(left)};");
            if (first != 0) css.Append($"text-indent:{Px(first)};");
            var sp = Prop(pPr, styleId, "pPr", W + "spacing");
            if (Attr(sp, W + "before") is var bf && bf > 0) css.Append($"margin-top:{Num(bf / 20)}pt;");
            if (Attr(sp, W + "after") is var af && af > 0) css.Append($"margin-bottom:{Num(af / 20)}pt;");
            if (Hex(Val(Prop(pPr, styleId, "pPr", W + "shd"), W + "fill")) is string pbg) css.Append($"background:{pbg};");
            if (Prop(pPr, styleId, "pPr", W + "pBdr") is XElement bdr)
                foreach (var side in new[] { "top", "bottom", "left", "right" })
                    if (bdr.Element(W + side) is XElement b && Val(b, W + "val") is string bv && bv is not ("nil" or "none"))
                        css.Append($"border-{side}:{Px(Math.Max(1, Attr(b, W + "sz", 4) / 8 * 96 / 72))} solid {Hex(Val(b, W + "color")) ?? "#000000"};padding-{side}:{Px(Attr(b, W + "space") * 96 / 72)};");
            var styleRPr = StyleChain(styleId).Select(s => s.Element(W + "rPr")).FirstOrDefault(x => x != null);

            sb.Append('<').Append(tag);
            if (css.Length > 0) sb.Append(" style=\"").Append(css).Append('"');
            sb.Append('>');
            if (label != null) sb.Append("<span>").Append(Enc(label)).Append("</span>\u00a0");
            Inline(p.Elements(), sb, styleId);
            sb.Append("</").Append(tag).Append('>');
        }

        void PageBreak(StringBuilder sb) { _pages++; sb.Append("<hr class=\"pb\" title=\"쪽 나눔\">"); }

        /// 번호 매기기 글자(1. 가. ① • 등)
        (string? Label, XElement? Ind) ListLabel(XElement? numPr)
        {
            var numId = Val(numPr?.Element(W + "numId"), W + "val");
            if (numId == null || numId == "0" || !_nums.TryGetValue(numId, out var num) || !_abstractNums.TryGetValue(num.AbsId, out var abs)) return (null, null);
            int ilvl = (int)Attr(numPr!.Element(W + "ilvl"), W + "val");
            XElement? Lvl(int i) =>
                num.Num.Elements(W + "lvlOverride").FirstOrDefault(o => Val(o, W + "ilvl") == i.ToString())?.Element(W + "lvl")
                ?? abs.Elements(W + "lvl").FirstOrDefault(l => Val(l, W + "ilvl") == i.ToString());
            var lvl = Lvl(ilvl);
            if (lvl == null) return (null, null);
            if (!_counters.TryGetValue(numId, out var cnt)) _counters[numId] = cnt = new int[9];
            ilvl = Math.Clamp(ilvl, 0, 8);
            if (cnt[ilvl] == 0) cnt[ilvl] = (int)Math.Clamp(Attr(lvl.Element(W + "start"), W + "val", 1), 0, 32767) - 1;
            cnt[ilvl]++;
            for (int i = ilvl + 1; i < 9; i++) cnt[i] = 0;
            var fmt = Val(lvl.Element(W + "numFmt"), W + "val") ?? "decimal";
            var text = Val(lvl.Element(W + "lvlText"), W + "val") ?? "";
            string label;
            if (fmt == "bullet") label = text.Length == 0 || text[0] >= '\uf000' ? "•" : text;
            else if (fmt == "none") label = Regex.Replace(text, "%[1-9]", "");
            else label = Regex.Replace(text, "%([1-9])", m =>
            {
                int i = m.Groups[1].Value[0] - '1';
                var f = i == ilvl ? fmt : Val(Lvl(i)?.Element(W + "numFmt"), W + "val") ?? "decimal";
                return FormatNumber(Math.Max(1, cnt[i]), f);
            });
            if (label.Length > 40) label = label[..40];
            return (label, lvl.Element(W + "pPr")?.Element(W + "ind"));
        }

        static string FormatNumber(int n, string fmt)
        {
            const string ganada = "가나다라마바사아자차카타파하", chosung = "ㄱㄴㄷㄹㅁㅂㅅㅇㅈㅊㅋㅌㅍㅎ";
            return fmt switch
            {
                "lowerLetter" => ((char)('a' + (n - 1) % 26)).ToString(),
                "upperLetter" => ((char)('A' + (n - 1) % 26)).ToString(),
                "lowerRoman" => Roman(n).ToLowerInvariant(),
                "upperRoman" => Roman(n),
                "ganada" or "koreanDigital" => ganada[(n - 1) % ganada.Length].ToString(),
                "chosung" => chosung[(n - 1) % chosung.Length].ToString(),
                "decimalEnclosedCircle" or "decimalEnclosedCircleChinese" => n is >= 1 and <= 20 ? ((char)('\u2460' + n - 1)).ToString() : n.ToString(),
                "decimalZero" => n.ToString("00"),
                _ => n.ToString(),
            };
        }

        static string Roman(int n)
        {
            if (n is < 1 or > 3999) return n.ToString();
            var vals = new[] { 1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1 };
            var syms = new[] { "M", "CM", "D", "CD", "C", "XC", "L", "XL", "X", "IX", "V", "IV", "I" };
            var sb = new StringBuilder();
            for (int i = 0; i < vals.Length; i++) while (n >= vals[i]) { sb.Append(syms[i]); n -= vals[i]; }
            return sb.ToString();
        }

        void Inline(IEnumerable<XElement> els, StringBuilder sb, string? pStyle)
        {
            foreach (var e in els)
            {
                if (sb.Length > MaxHtml) return;
                var n = e.Name;
                if (n == W + "r") Run(e, sb, pStyle);
                else if (n == W + "hyperlink" || n == W + "ins" || n == W + "smartTag" || n == W + "fldSimple" || n == W + "customXml" || n == W + "bdo" || n == W + "dir")
                    Inline(e.Elements(), sb, pStyle);
                else if (n == W + "sdt") Inline(e.Element(W + "sdtContent")?.Elements() ?? Enumerable.Empty<XElement>(), sb, pStyle);
                else if (n == MC + "AlternateContent") Inline(Choice(e), sb, pStyle);
            }
        }

        void Run(XElement r, StringBuilder sb, string? pStyle)
        {
            var rPr = r.Element(W + "rPr");
            var rStyle = Val(rPr?.Element(W + "rStyle"), W + "val");
            XElement? Get(XName name) => rPr?.Element(name)
                ?? StyleChain(rStyle).Select(s => s.Element(W + "rPr")?.Element(name)).FirstOrDefault(x => x != null)
                ?? StyleChain(pStyle).Select(s => s.Element(W + "rPr")?.Element(name)).FirstOrDefault(x => x != null);
            if (On(Get(W + "vanish"), W)) return;
            var css = new StringBuilder();
            if (On(Get(W + "b"), W)) css.Append("font-weight:bold;");
            if (On(Get(W + "i"), W)) css.Append("font-style:italic;");
            var u = Get(W + "u");
            bool under = u != null && Val(u, W + "val") != "none", strike = On(Get(W + "strike"), W) || On(Get(W + "dstrike"), W);
            if (under || strike) css.Append("text-decoration:").Append(under ? "underline " : "").Append(strike ? "line-through" : "").Append(';');
            var color = Get(W + "color");
            var c = Hex(Val(color, W + "val")) ?? (Val(color, W + "themeColor") is string tc ? _theme.Get(tc switch { "text1" => "dk1", "text2" => "dk2", "background1" => "lt1", "background2" => "lt2", _ => tc }) : null);
            if (c != null) css.Append($"color:{c};");
            if (Attr(Get(W + "sz"), W + "val") is var sz && sz > 0) css.Append($"font-size:{Num(sz / 2)}pt;");
            var fonts = Get(W + "rFonts");
            if (Font(Val(fonts, W + "eastAsia") ?? Val(fonts, W + "ascii") ?? Val(fonts, W + "hAnsi")) is string f) css.Append($"font-family:{f},'Malgun Gothic',sans-serif;");
            var hl = Val(Get(W + "highlight"), W + "val");
            var bg = hl switch
            {
                "yellow" => "#ffff00", "green" => "#00ff00", "cyan" => "#00ffff", "magenta" => "#ff00ff", "blue" => "#0000ff", "red" => "#ff0000",
                "darkBlue" => "#000080", "darkCyan" => "#008080", "darkGreen" => "#008000", "darkMagenta" => "#800080", "darkRed" => "#800000",
                "darkYellow" => "#808000", "darkGray" => "#808080", "lightGray" => "#c0c0c0", "black" => "#000000", _ => null,
            } ?? Hex(Val(Get(W + "shd"), W + "fill"));
            if (bg != null) css.Append($"background:{bg};");
            switch (Val(Get(W + "vertAlign"), W + "val"))
            {
                case "superscript": css.Append("vertical-align:super;font-size:smaller;"); break;
                case "subscript": css.Append("vertical-align:sub;font-size:smaller;"); break;
            }
            bool open = css.Length > 0;
            if (open) sb.Append("<span style=\"").Append(css).Append("\">");
            foreach (var e in r.Elements())
            {
                if (sb.Length > MaxHtml) break;
                var n = e.Name;
                if (n == W + "t") sb.Append(Enc(Cap(e.Value)));
                else if (n == W + "tab" || n == W + "ptab") sb.Append("\t");
                else if (n == W + "br" || n == W + "cr")
                {
                    if (Val(e, W + "type") == "page") PageBreak(sb); else sb.Append("<br>");
                }
                else if (n == W + "noBreakHyphen") sb.Append('-');
                else if (n == W + "sym" && Val(e, W + "char") is string ch && int.TryParse(ch, NumberStyles.HexNumber, Inv, out var code))
                    sb.Append(Enc(code >= 0xF000 ? "•" : char.ConvertFromUtf32(code)));
                else if (n == W + "drawing" || n == W + "pict" || n == W + "object") Drawing(e, sb);
                else if (n == MC + "AlternateContent") foreach (var x in Choice(e)) if (x.Name == W + "drawing" || x.Name == W + "pict") Drawing(x, sb);
            }
            if (open) sb.Append("</span>");
        }

        void Drawing(XElement d, StringBuilder sb)
        {
            // 글상자(도형 안 글)
            var txbx = d.Descendants(W + "txbxContent").FirstOrDefault();
            if (txbx != null)
            {
                sb.Append("<div class=\"box\">");
                Blocks(txbx.Elements(), sb);
                sb.Append("</div>");
                return;
            }
            var blip = d.Descendants(A + "blip").FirstOrDefault();
            var id = Val(blip, R + "embed") ?? Val(d.Descendants(V + "imagedata").FirstOrDefault(), R + "id");
            var ext = d.Descendants(WP + "extent").FirstOrDefault();
            double w = Attr(ext, "cx") / 9525, h = Attr(ext, "cy") / 9525;
            if (id == null || !_rels.TryGetValue(id, out var rel)) return;
            _images++;
            var uri = _pkg.ImageUri(rel.Target);
            if (uri == null)
            {
                sb.Append($"<span class=\"missing\" style=\"width:{Px(Math.Max(w, 60))};height:{Px(Math.Max(h, 24))}\">[그림: {Enc(Path.GetExtension(rel.Target).TrimStart('.').ToUpperInvariant())} 형식은 미리 보기에서 못 그려요]</span>");
                return;
            }
            sb.Append("<img alt=\"\" src=\"").Append(uri).Append('"');
            if (w > 0) sb.Append($" style=\"width:{Px(w)}\"");
            sb.Append('>');
        }

        void Table(XElement tbl, StringBuilder sb)
        {
            _tables++;
            var grid = tbl.Element(W + "tblGrid")?.Elements(W + "gridCol").Select(g => Attr(g, W + "w") / 15.0).ToList() ?? new();
            var rows = tbl.Elements(W + "tr").ToList();
            // 세로 병합: 각 행의 칸이 몇 번째 격자에서 시작하는지 계산
            var layout = rows.Select(tr =>
            {
                var cells = new List<(XElement Tc, int Col, int Span, string? VMerge)>();
                int col = (int)Attr(tr.Element(W + "trPr")?.Element(W + "gridBefore"), W + "val");
                foreach (var tc in tr.Elements().SelectMany(x => x.Name == W + "sdt" ? x.Element(W + "sdtContent")?.Elements() ?? Enumerable.Empty<XElement>() : new[] { x }).Where(x => x.Name == W + "tc"))
                {
                    var tcPr = tc.Element(W + "tcPr");
                    int span = Math.Max(1, (int)Attr(tcPr?.Element(W + "gridSpan"), W + "val", 1));
                    var vm = tcPr?.Element(W + "vMerge");
                    cells.Add((tc, col, span, vm == null ? null : Val(vm, W + "val") ?? "continue"));
                    col += span;
                }
                return cells;
            }).ToList();

            sb.Append("<table>");
            if (grid.Count > 0 && grid.Sum() > 0)
            {
                sb.Append("<colgroup>");
                foreach (var g in grid) sb.Append($"<col style=\"width:{Px(g)}\">");
                sb.Append("</colgroup>");
            }
            for (int ri = 0; ri < rows.Count && sb.Length <= MaxHtml; ri++)
            {
                sb.Append("<tr>");
                foreach (var (tc, col, span, vm) in layout[ri])
                {
                    if (vm == "continue") continue;
                    int rowspan = 1;
                    if (vm == "restart")
                        for (int k = ri + 1; k < rows.Count && layout[k].Any(c => c.Col == col && c.VMerge == "continue"); k++) rowspan++;
                    var tcPr = tc.Element(W + "tcPr");
                    sb.Append("<td");
                    if (span > 1) sb.Append($" colspan=\"{span}\"");
                    if (rowspan > 1) sb.Append($" rowspan=\"{rowspan}\"");
                    var css = "";
                    if (Hex(Val(tcPr?.Element(W + "shd"), W + "fill")) is string bg) css += $"background:{bg};";
                    if (Val(tcPr?.Element(W + "vAlign"), W + "val") is string va) css += va == "center" ? "vertical-align:middle;" : va == "bottom" ? "vertical-align:bottom;" : "";
                    if (css.Length > 0) sb.Append($" style=\"{css}\"");
                    sb.Append('>');
                    Blocks(tc.Elements(), sb);
                    sb.Append("</td>");
                }
                sb.Append("</tr>");
            }
            sb.Append("</table>");
        }
    }

    // ───────────────────────── 엑셀 ─────────────────────────

    sealed class Xlsx
    {
        public const int MaxRows = 5000, MaxCols = 200;
        /// 통째로 그릴 칸 수 한도(넘으면 시트 앞부분만·뒤 시트는 생략). 화면이 멈추지 않게
        int _cellBudget = 400_000;
        const int SheetCells = 60_000;
        readonly HashSet<int> _usedXf = new();
        int _skippedSheets;
        readonly Pkg _pkg;
        readonly string _main;
        readonly Dictionary<string, (string Target, string Type)> _rels;
        readonly List<string> _shared = new();
        readonly ThemeColors _theme;
        readonly Dictionary<int, string> _numFmts = new();
        readonly List<(int NumFmt, string Css)> _xfs = new();
        bool _date1904;

        public Xlsx(Pkg pkg)
        {
            _pkg = pkg;
            _main = pkg.MainPart() ?? "xl/workbook.xml";
            _rels = pkg.Rels(_main);
            _theme = new ThemeColors(pkg.Xml(Rel("/theme") ?? "xl/theme/theme1.xml"));
            var ss = pkg.Xml(Rel("/sharedStrings") ?? "xl/sharedStrings.xml");
            if (ss?.Root != null)
                foreach (var si in ss.Root.Elements(S + "si"))
                    _shared.Add(Cap(string.Concat(si.Descendants(S + "t").Where(t => t.Parent?.Name != S + "rPh").Select(t => t.Value))));
            LoadStyles(pkg.Xml(Rel("/styles") ?? "xl/styles.xml"));
        }

        string? Rel(string typeSuffix) => _rels.Values.Where(r => r.Type.EndsWith(typeSuffix)).Select(r => r.Target).FirstOrDefault();

        string? Color(XElement? c)
        {
            if (c == null) return null;
            if (Val(c, "rgb") is string rgb && rgb.Length == 8) { var h = Hex(rgb[2..]); return h; }
            if (Val(c, "rgb") is string rgb6 && Hex(rgb6) is string h6) return h6;
            if (Val(c, "theme") is string t && int.TryParse(t, out var ti) && _theme.ByIndex(ti) is string th)
                return Attr(c, "tint") is var tint && tint != 0 ? ThemeColors.Tint(th, tint) : th;
            return null;
        }

        void LoadStyles(XDocument? doc)
        {
            var root = doc?.Root;
            if (root == null) return;
            foreach (var f in root.Element(S + "numFmts")?.Elements(S + "numFmt") ?? Enumerable.Empty<XElement>())
                _numFmts[(int)Attr(f, "numFmtId")] = Val(f, "formatCode") ?? "";
            var fonts = root.Element(S + "fonts")?.Elements(S + "font").Select(f =>
            {
                var css = "";
                if (f.Element(S + "b") is XElement b && On(b, "")) css += "font-weight:bold;";
                if (f.Element(S + "i") is XElement i && On(i, "")) css += "font-style:italic;";
                if (f.Element(S + "u") != null) css += "text-decoration:underline;";
                if (f.Element(S + "strike") is XElement st && On(st, "")) css += "text-decoration:line-through;";
                if (Color(f.Element(S + "color")) is string c && c != "#000000") css += $"color:{c};";
                if (Attr(f.Element(S + "sz"), "val") is var sz && sz > 0 && Math.Abs(sz - 11) > 0.01) css += $"font-size:{Num(sz)}pt;";
                return css;
            }).ToList() ?? new();
            var fills = root.Element(S + "fills")?.Elements(S + "fill").Select(f =>
            {
                var pf = f.Element(S + "patternFill");
                if (pf == null || Val(pf, "patternType") is null or "none") return "";
                return Color(pf.Element(S + "fgColor")) is string c ? $"background:{c};" : "";
            }).ToList() ?? new();
            var borders = root.Element(S + "borders")?.Elements(S + "border").Select(b =>
            {
                var css = "";
                foreach (var side in new[] { "left", "right", "top", "bottom" })
                {
                    var e = b.Element(S + side);
                    if (e == null || Val(e, "style") == null) continue;
                    var w = Val(e, "style") is "medium" or "thick" or "double" ? 2 : 1;
                    css += $"border-{side}:{w}px solid {Color(e.Element(S + "color")) ?? "#000"};";
                }
                return css;
            }).ToList() ?? new();
            foreach (var xf in root.Element(S + "cellXfs")?.Elements(S + "xf") ?? Enumerable.Empty<XElement>())
            {
                var css = new StringBuilder();
                int fi = (int)Attr(xf, "fontId"), fl = (int)Attr(xf, "fillId"), bi = (int)Attr(xf, "borderId");
                if (fi < fonts.Count) css.Append(fonts[fi]);
                if (fl < fills.Count) css.Append(fills[fl]);
                if (bi < borders.Count) css.Append(borders[bi]);
                var al = xf.Element(S + "alignment");
                switch (Val(al, "horizontal"))
                {
                    case "center" or "centerContinuous": css.Append("text-align:center;"); break;
                    case "right": css.Append("text-align:right;"); break;
                    case "left": css.Append("text-align:left;"); break;
                }
                switch (Val(al, "vertical"))
                {
                    case "center": css.Append("vertical-align:middle;"); break;
                    case "top": css.Append("vertical-align:top;"); break;
                }
                if (Val(al, "wrapText") is "1" or "true") css.Append("white-space:pre-wrap;");
                _xfs.Add(((int)Attr(xf, "numFmtId"), css.ToString()));
            }
        }

        public Result Render()
        {
            var wb = _pkg.Xml(_main) ?? throw new InvalidDataException("xl/workbook.xml 이 없습니다");
            _date1904 = Val(wb.Root?.Element(S + "workbookPr"), "date1904") is "1" or "true";
            var sheets = wb.Root?.Element(S + "sheets")?.Elements(S + "sheet")
                .Where(s => Val(s, "state") is null or "visible")
                .Select(s => (Name: Val(s, "name") ?? "?", Id: Val(s, R + "id")))
                .Where(s => s.Id != null && _rels.ContainsKey(s.Id)).ToList() ?? new();
            var sb = new StringBuilder();
            if (sheets.Count > 1)
            {
                sb.Append("<nav class=\"tabs\">");
                for (int i = 0; i < sheets.Count; i++) sb.Append($"<a href=\"#sheet{i + 1}\">{Enc(sheets[i].Name)}</a>");
                sb.Append("</nav>");
            }
            bool cut = false;
            for (int i = 0; i < sheets.Count; i++)
            {
                sb.Append($"<section class=\"sheet\" id=\"sheet{i + 1}\"><h2>{Enc(sheets[i].Name)}</h2>");
                if (_cellBudget <= 0 || sb.Length > MaxHtml) { _skippedSheets++; sb.Append("<p style=\"margin:8px;color:#777\">미리 보기 한도를 넘어 이 시트는 생략했어요. Excel에서 열어 보세요.</p>"); }
                else cut |= Sheet(_rels[sheets[i].Id!].Target, sb);
                sb.Append("</section>");
            }
            var css =
                "body{background:#fff;font-size:11pt}" +
                ".tabs{position:sticky;top:0;z-index:5;background:#f3f3f3;border-bottom:1px solid #ccc;padding:4px 8px;display:flex;gap:4px;flex-wrap:wrap}" +
                ".tabs a{padding:2px 10px;border:1px solid #bbb;border-radius:3px;background:#fff;color:#222;text-decoration:none;font-size:12px}" +
                ".sheet{padding:8px 0 24px}.sheet h2{font-size:13px;margin:4px 8px;color:#333}" +
                ".grid{overflow:auto}" +
                "table{border-collapse:collapse;table-layout:fixed}" +
                "td{border:1px solid #e2e2e2;padding:1px 3px;white-space:pre;overflow:visible;vertical-align:bottom;height:20px}" +
                "td .c{overflow:hidden}" +
                "th{background:#f3f3f3;border:1px solid #d0d0d0;color:#555;font-weight:normal;font-size:11px;padding:0 3px}" +
                "td.n{text-align:right}td.b{text-align:center}" +
                string.Concat(_usedXf.OrderBy(x => x).Select(x => $"td.x{x}{{{_xfs[x].Css}}}"));
            var summary = $"시트 {sheets.Count}개" + (sheets.Count > 1 ? "(위에서 아래로 이어서)" : "") + (cut ? " · 큰 시트는 앞부분만" : "")
                          + (_skippedSheets > 0 ? $" · 뒤 시트 {_skippedSheets}개 생략" : "") + " · 그림·차트는 빠져요";
            return new Result(Page("xlsx", css, sb), "엑셀", summary);
        }

        static (int Row, int Col) Ref(string r)
        {
            int col = 0, i = 0;
            for (; i < r.Length && char.IsLetter(r[i]); i++) col = col * 26 + (char.ToUpperInvariant(r[i]) - 'A' + 1);
            int.TryParse(r.AsSpan(i), NumberStyles.None, Inv, out var row);
            return (row, i > 3 ? int.MaxValue : col);
        }

        static string ColName(int c)
        {
            var s = "";
            for (; c > 0; c = (c - 1) / 26) s = (char)('A' + (c - 1) % 26) + s;
            return s;
        }

        /// 시트 하나. 잘렸으면 true
        bool Sheet(string part, StringBuilder sb)
        {
            var cells = new Dictionary<(int, int), (string Text, string Css, char Kind, int Xf)>();
            var heights = new Dictionary<int, double>();
            var hiddenRows = new HashSet<int>();
            int maxR = 0, maxC = 0;
            bool cut = false, stop = false;
            int rowNo = 0;
            int cap = Math.Min(_cellBudget, SheetCells);
            // 시트는 수십 MB 일 수 있어 흘려 읽는다. 행은 한 줄씩만 트리로 만들고, 한도가 차면 나머지 행은 건너뛴다.
            // 열 너비·병합 같은 작은 부분만 모아 root 에 담는다.
            var root = new XElement(S + "worksheet");
            try
            {
                using var rd = _pkg.Reader(part);
                if (rd == null) { sb.Append("<p>읽을 수 없는 시트예요</p>"); return false; }
                rd.MoveToContent();
                if (!rd.IsEmptyElement) rd.Read();
                while (!rd.EOF && rd.Depth >= 1)
                {
                    if (rd.NodeType != XmlNodeType.Element) { rd.Read(); continue; }
                    if (rd.LocalName == "sheetData" && rd.NamespaceURI == S.NamespaceName)
                    {
                        if (rd.IsEmptyElement) { rd.Read(); continue; }
                        rd.Read();
                        while (!rd.EOF && !(rd.NodeType == XmlNodeType.EndElement && rd.LocalName == "sheetData"))
                        {
                            if (rd.NodeType != XmlNodeType.Element || rd.LocalName != "row") { if (rd.NodeType == XmlNodeType.Element) rd.Skip(); else rd.Read(); continue; }
                            if (stop) { rd.Skip(); continue; }
                            int d0 = rd.Depth + 1;
                            var row = Pkg.CheckDepth((XElement)XNode.ReadFrom(rd), d0);
                            if (Row(row)) { stop = true; cut = true; }
                        }
                        rd.Read();
                    }
                    else if (rd.LocalName is "cols" or "sheetFormatPr" or "mergeCells") { int d0 = rd.Depth + 1; root.Add(Pkg.CheckDepth((XElement)XNode.ReadFrom(rd), d0)); }
                    else rd.Skip();
                }
            }
            catch (XmlException) { if (maxR == 0) { sb.Append("<p>읽을 수 없는 시트예요</p>"); return false; } cut = true; }

            // 한 행을 읽어 칸에 담는다. 더 읽을 필요가 없으면 true
            bool Row(XElement row)
            {
                rowNo = (int)Attr(row, "r", rowNo + 1);
                if (rowNo > MaxRows) return true;
                if (rowNo > 50 && (long)rowNo * Math.Max(1, maxC) > cap) return true;
                if (Val(row, "hidden") is "1" or "true") hiddenRows.Add(rowNo);
                if (Attr(row, "ht") is var ht && ht > 0) heights[rowNo] = ht;
                int colNo = 0;
                foreach (var c in row.Elements(S + "c"))
                {
                    var (r, col) = Val(c, "r") is string rf ? Ref(rf) : (rowNo, colNo + 1);
                    colNo = col;
                    if (col > MaxCols) { cut = true; continue; }
                    int s = (int)Attr(c, "s");
                    var (fmt, css) = s < _xfs.Count ? _xfs[s] : (0, "");
                    var (text, kind) = Value(c, fmt);
                    if (text.Length == 0 && css.Length == 0) continue;
                    cells[(rowNo, col)] = (text, css, kind, s < _xfs.Count ? s : -1);
                    if (text.Length > 0 || css.Contains("background") || css.Contains("border")) { maxR = Math.Max(maxR, rowNo); maxC = Math.Max(maxC, col); }
                }
                return false;
            }
            if (maxR == 0) { sb.Append("<p style=\"margin:8px\">빈 시트</p>"); return cut; }
            // 칸 수 한도: 열이 많을수록 행을 덜 그린다
            int allowRows = Math.Max(50, Math.Min(_cellBudget, SheetCells) / Math.Max(1, maxC));
            if (maxR > allowRows) { maxR = allowRows; cut = true; }
            _cellBudget -= maxR * maxC;

            var widths = new double[maxC + 1];
            var hiddenCols = new bool[maxC + 1];
            double defW = Attr(root.Element(S + "sheetFormatPr"), "defaultColWidth", 8.43);
            for (int c = 1; c <= maxC; c++) widths[c] = defW;
            foreach (var col in root.Element(S + "cols")?.Elements(S + "col") ?? Enumerable.Empty<XElement>())
                for (int c = (int)Attr(col, "min"); c <= Math.Min(maxC, (int)Attr(col, "max")); c++)
                {
                    if (c < 1) continue;
                    if (Attr(col, "width") is var w && w > 0) widths[c] = w;
                    if (Val(col, "hidden") is "1" or "true") hiddenCols[c] = true;
                }
            var covered = new HashSet<(int, int)>();
            var spans = new Dictionary<(int, int), (int Rows, int Cols)>();
            long mergeBudget = 4L * maxR * maxC + 10_000;
            foreach (var m in root.Element(S + "mergeCells")?.Elements(S + "mergeCell") ?? Enumerable.Empty<XElement>())
            {
                var rf = (Val(m, "ref") ?? "").Split(':');
                if (rf.Length != 2) continue;
                var (r1, c1) = Ref(rf[0]); var (r2, c2) = Ref(rf[1]);
                if (r1 < 1 || c1 < 1 || r2 < r1 || c2 < c1 || r1 > maxR || c1 > maxC) continue;
                if (covered.Contains((r1, c1)) || spans.ContainsKey((r1, c1))) continue;   // 겹치는 병합은 무시
                r2 = Math.Min(r2, maxR); c2 = Math.Min(c2, maxC);
                // 병합 칸 표시는 그리는 칸 수 안에서만(겹친 병합이 많아도 멈추지 않게)
                mergeBudget -= (long)(r2 - r1 + 1) * (c2 - c1 + 1);
                if (mergeBudget < 0) break;
                int rows = Enumerable.Range(r1, r2 - r1 + 1).Count(r => !hiddenRows.Contains(r));
                int cols = Enumerable.Range(c1, c2 - c1 + 1).Count(c => !hiddenCols[c]);
                spans[(r1, c1)] = (rows, cols);
                for (int r = r1; r <= r2; r++) for (int c = c1; c <= c2; c++) if (r != r1 || c != c1) covered.Add((r, c));
            }

            sb.Append("<div class=\"grid\"><table><colgroup><col style=\"width:40px\">");
            for (int c = 1; c <= maxC; c++) if (!hiddenCols[c]) sb.Append($"<col style=\"width:{Px(Math.Round(widths[c] * 7 + 5))}\">");
            sb.Append("</colgroup><tr><th></th>");
            for (int c = 1; c <= maxC; c++) if (!hiddenCols[c]) sb.Append("<th>").Append(ColName(c)).Append("</th>");
            sb.Append("</tr>");
            for (int r = 1; r <= maxR; r++)
            {
                if (sb.Length > MaxHtml) { cut = true; break; }
                if (hiddenRows.Contains(r)) continue;
                sb.Append(heights.TryGetValue(r, out var h) ? $"<tr style=\"height:{Px(h * 96 / 72)}\">" : "<tr>");
                sb.Append("<th>").Append(r).Append("</th>");
                for (int c = 1; c <= maxC; c++)
                {
                    if (hiddenCols[c] || covered.Contains((r, c))) continue;
                    sb.Append("<td");
                    if (spans.TryGetValue((r, c), out var sp))
                    {
                        if (sp.Rows > 1) sb.Append($" rowspan=\"{sp.Rows}\"");
                        if (sp.Cols > 1) sb.Append($" colspan=\"{sp.Cols}\"");
                    }
                    if (cells.TryGetValue((r, c), out var cell))
                    {
                        var cls = (cell.Kind == 'n' ? "n " : cell.Kind == 'b' ? "b " : "") + (cell.Css.Length > 0 ? "x" + cell.Xf : "");
                        if (cell.Css.Length > 0) _usedXf.Add(cell.Xf);
                        if (cls.Trim().Length > 0) sb.Append(" class=\"").Append(cls.Trim()).Append('"');
                        sb.Append('>');
                        // 엑셀처럼: 줄 바꿈 없는 글은 오른쪽 칸이 비어 있으면 넘쳐 보이고, 아니면 칸 안에서 잘린다
                        bool wrap = cell.Css.Contains("pre-wrap"), merged = spans.ContainsKey((r, c));
                        int nc = c + 1;
                        while (nc <= maxC && hiddenCols[nc]) nc++;
                        bool spill = !wrap && !merged && cell.Kind == 's' && !cell.Css.Contains("text-align:center") && !cell.Css.Contains("text-align:right")
                                     && !covered.Contains((r, nc)) && !(cells.TryGetValue((r, nc), out var next) && next.Text.Length > 0);
                        if (spill || cell.Text.Length == 0) sb.Append(Enc(cell.Text));
                        else
                        {
                            sb.Append("<div class=\"c\"");
                            if (wrap && !merged && heights.TryGetValue(r, out var rh)) sb.Append($" style=\"max-height:{Px(rh * 96 / 72)}\"");
                            sb.Append('>').Append(Enc(cell.Text)).Append("</div>");
                        }
                    }
                    else sb.Append('>');
                    sb.Append("</td>");
                }
                sb.Append("</tr>");
            }
            sb.Append("</table></div>");
            return cut;
        }

        (string Text, char Kind) Value(XElement c, int fmt)
        {
            var t = Val(c, "t");
            var v = c.Element(S + "v")?.Value;
            switch (t)
            {
                case "s": return (int.TryParse(v, out var i) && i >= 0 && i < _shared.Count ? _shared[i] : "", 's');
                case "inlineStr": return (Cap(string.Concat(c.Element(S + "is")?.Descendants(S + "t").Select(x => x.Value) ?? Enumerable.Empty<string>())), 's');
                case "str": return (Cap(v ?? ""), 's');
                case "b": return (v == "1" ? "TRUE" : "FALSE", 'b');
                case "e": return (Cap(v ?? ""), 'b');
                case "d": return (Cap(v ?? ""), 'n');
            }
            if (v == null) return ("", 's');
            if (!double.TryParse(v, NumberStyles.Float, Inv, out var d)) return (Cap(v), 's');
            var code = _numFmts.TryGetValue(fmt, out var custom) ? custom : BuiltIn(fmt);
            return (NumberFormat.Format(d, code, _date1904), 'n');
        }

        static string BuiltIn(int id) => id switch
        {
            1 => "0", 2 => "0.00", 3 => "#,##0", 4 => "#,##0.00", 9 => "0%", 10 => "0.00%", 11 => "0.00E+00",
            14 => "yyyy-mm-dd", 15 => "d-mmm-yy", 16 => "d-mmm", 17 => "mmm-yy", 18 => "h:mm AM/PM", 19 => "h:mm:ss AM/PM",
            20 => "h:mm", 21 => "h:mm:ss", 22 => "yyyy-mm-dd h:mm", 37 => "#,##0 ;(#,##0)", 38 => "#,##0 ;(#,##0)",
            39 => "#,##0.00;(#,##0.00)", 40 => "#,##0.00;(#,##0.00)", 45 => "mm:ss", 46 => "[h]:mm:ss", 47 => "mm:ss.0", 48 => "##0.0E+0", 49 => "@",
            // 한국어 엑셀 기본 날짜 형식들
            27 or 28 or 29 or 30 or 31 or 34 or 35 or 36 or 50 or 51 or 52 or 53 or 54 or 55 or 56 or 57 or 58 => "yyyy-mm-dd",
            32 or 33 => "h:mm",
            _ => "General",
        };
    }

    /// 엑셀 숫자 서식(일부): 날짜·시간, 천 단위 쉼표, 소수 자리, 백분율, 앞뒤 글자
    public static class NumberFormat
    {
        public static string Format(double v, string code, bool date1904 = false)
        {
            if (string.IsNullOrEmpty(code) || code.Equals("General", StringComparison.OrdinalIgnoreCase)) return General(v);
            if (code == "@") return General(v);
            var sections = SplitSections(code);
            string sec = sections[0];
            bool neg = v < 0;
            if (neg && sections.Count > 1) { sec = sections[1]; v = -v; neg = false; }
            else if (v == 0 && sections.Count > 2) sec = sections[2];
            // [Red] [$-412] 같은 꺾쇠 묶음 제거(경과 시간 [h] 는 남김)
            sec = Regex.Replace(sec, @"\[(?![hms]+\])[^\]]*\]", "", RegexOptions.IgnoreCase);
            if (IsDate(sec)) return Date(v, sec, date1904);
            return Number(v, sec, neg);
        }

        static List<string> SplitSections(string code)
        {
            var list = new List<string>(); var cur = new StringBuilder(); bool q = false;
            for (int i = 0; i < code.Length; i++)
            {
                char ch = code[i];
                if (ch == '"') q = !q;
                if (ch == '\\' && i + 1 < code.Length) { cur.Append(ch).Append(code[++i]); continue; }
                if (ch == ';' && !q) { list.Add(cur.ToString()); cur.Clear(); continue; }
                cur.Append(ch);
            }
            list.Add(cur.ToString());
            return list;
        }

        static string StripLiterals(string s) => Regex.Replace(s, "\"[^\"]*\"|\\\\.", "");

        static bool IsDate(string sec)
        {
            var s = StripLiterals(sec).ToLowerInvariant();
            return Regex.IsMatch(s, "[ydhs]|aaa|m(?![^0#?]*[0#?])") && !Regex.IsMatch(s, "^[#0,.%e+\\- ]*$");
        }

        public static string General(double v)
        {
            if (v == Math.Floor(v) && Math.Abs(v) < 1e15) return v.ToString("0", Inv);
            var s = Math.Abs(v) is >= 1e-9 and < 1e11 ? v.ToString("0.##########", Inv) : v.ToString("0.#####E+00", Inv);
            return s.Length > 12 && s.Contains('.') ? Math.Round(v, Math.Max(0, 10 - s.IndexOf('.'))).ToString("0.##########", Inv) : s;
        }

        static string Number(double v, string sec, bool neg)
        {
            var lit = StripLiterals(sec);
            bool pct = lit.Contains('%');
            if (pct) v *= 100;
            if (lit.Contains("E+", StringComparison.OrdinalIgnoreCase))
            {
                int dec = Math.Max(0, lit.IndexOf('E', StringComparison.OrdinalIgnoreCase) - lit.IndexOf('.') - 1);
                return (neg ? "-" : "") + Math.Abs(v).ToString((lit.Contains('.') ? "0." + new string('0', dec) : "0") + "E+00", Inv);
            }
            int dot = lit.IndexOf('.');
            int decimals = dot < 0 ? 0 : lit.Skip(dot + 1).TakeWhile(ch => ch is '0' or '#' or '?').Count();
            int optional = dot < 0 ? 0 : lit.Skip(dot + 1).TakeWhile(ch => ch is '0' or '#' or '?').Count(ch => ch == '#');
            var intPart = dot < 0 ? lit : lit[..dot];
            bool thousands = Regex.IsMatch(intPart, "[0#?],[0#?]");
            // 끝의 쉼표는 1000 으로 나누기
            int scale = Regex.Match(intPart, ",+$").Length;
            v /= Math.Pow(1000, scale);
            var fmt = (thousands ? "#,##0" : "0") + (decimals > 0 ? "." + new string('0', decimals - optional) + new string('#', optional) : "");
            var num = Math.Abs(v).ToString(fmt, Inv);
            if (!Regex.IsMatch(intPart, "0") && num.StartsWith("0") && Math.Abs(v) < 1 && intPart.Contains('#')) num = num.TrimStart('0');
            // 숫자 자리 앞뒤의 글자("원", "개" 등)를 붙인다
            var (pre, post) = Affixes(sec);
            return (neg ? "-" : "") + pre + num + post + (pct && !post.Contains('%') ? "%" : "");
        }

        static (string Pre, string Post) Affixes(string sec)
        {
            var pre = new StringBuilder(); var post = new StringBuilder();
            bool seenDigit = false;
            for (int i = 0; i < sec.Length; i++)
            {
                char ch = sec[i];
                string? text = null;
                if (ch == '"') { int j = sec.IndexOf('"', i + 1); if (j < 0) j = sec.Length; text = sec[(i + 1)..Math.Min(j, sec.Length)]; i = j; }
                else if (ch == '\\' && i + 1 < sec.Length) text = sec[++i].ToString();
                else if (ch is '0' or '#' or '?' or '.' or ',') { seenDigit = true; continue; }
                else if (ch == '%') text = "%";
                else if (ch is '_' && i + 1 < sec.Length) { i++; text = " "; }
                else if (ch is '*') { i++; continue; }
                else if (ch is '$' or '-' or '+' or '(' or ')' or ':' or ' ' or '/' || ch > 127) text = ch.ToString();
                if (text == null) continue;
                (seenDigit ? post : pre).Append(text);
            }
            return (pre.ToString(), post.ToString());
        }

        static string Date(double v, string sec, bool date1904)
        {
            DateTime dt;
            try { dt = date1904 ? new DateTime(1904, 1, 1).AddDays(v) : DateTime.FromOADate(v); }
            catch { return General(v); }
            var sb = new StringBuilder();
            bool ampm = Regex.IsMatch(StripLiterals(sec), "AM/PM|A/P", RegexOptions.IgnoreCase);
            var tokens = Regex.Matches(sec, "\"[^\"]*\"|\\\\.|yyyy|yy|mmmmm|mmmm|mmm|mm|m|dddd|ddd|dd|d|aaaa|aaa|hh|h|ss|s|AM/PM|am/pm|A/P|\\.0+|\\[h+\\]|\\[m+\\]|\\[s+\\]|.", RegexOptions.IgnoreCase)
                .Select(m => m.Value).ToList();
            for (int i = 0; i < tokens.Count; i++)
            {
                var t = tokens[i];
                var lower = t.ToLowerInvariant();
                bool minute = lower is "m" or "mm" && (PrevIs(tokens, i, "h") || NextIs(tokens, i, "s"));
                sb.Append(lower switch
                {
                    "yyyy" => dt.Year.ToString("0000"),
                    "yy" => (dt.Year % 100).ToString("00"),
                    "mmmmm" => dt.ToString("MMMM", Inv)[..1],
                    "mmmm" => dt.ToString("MMMM", Inv),
                    "mmm" => dt.ToString("MMM", Inv),
                    "mm" => minute ? dt.Minute.ToString("00") : dt.Month.ToString("00"),
                    "m" => minute ? dt.Minute.ToString() : dt.Month.ToString(),
                    "dddd" => dt.ToString("dddd", Inv),
                    "ddd" => dt.ToString("ddd", Inv),
                    "dd" => dt.Day.ToString("00"),
                    "d" => dt.Day.ToString(),
                    "aaaa" => "일월화수목금토"[(int)dt.DayOfWeek] + "요일",
                    "aaa" => "일월화수목금토"[(int)dt.DayOfWeek].ToString(),
                    "hh" => (ampm ? (dt.Hour % 12 == 0 ? 12 : dt.Hour % 12) : dt.Hour).ToString("00"),
                    "h" => (ampm ? (dt.Hour % 12 == 0 ? 12 : dt.Hour % 12) : dt.Hour).ToString(),
                    "ss" => dt.Second.ToString("00"),
                    "s" => dt.Second.ToString(),
                    "am/pm" => dt.Hour < 12 ? (t == "am/pm" ? "am" : "AM") : (t == "am/pm" ? "pm" : "PM"),
                    "a/p" => dt.Hour < 12 ? "A" : "P",
                    _ when lower.StartsWith("[h") => Math.Floor(v * 24).ToString(Inv),
                    _ when lower.StartsWith("[m") => Math.Floor(v * 1440).ToString(Inv),
                    _ when lower.StartsWith("[s") => Math.Floor(v * 86400).ToString(Inv),
                    _ when t.StartsWith(".0") => (dt.Millisecond / 1000.0).ToString("." + new string('0', t.Length - 1), Inv).TrimStart('0'),
                    _ when t.StartsWith("\"") => t.Trim('"'),
                    _ when t.StartsWith("\\") => t[1..],
                    _ => t is "_" or "*" ? "" : t,
                });
            }
            return sb.ToString();
        }

        static bool PrevIs(List<string> t, int i, string what)
        {
            for (int k = i - 1; k >= 0; k--)
            {
                var x = t[k].ToLowerInvariant();
                if (x.StartsWith(what) || x.StartsWith("[" + what)) return true;
                if (Regex.IsMatch(x, "^(y+|m+|d+|s+|a+)$")) return false;
            }
            return false;
        }

        static bool NextIs(List<string> t, int i, string what)
        {
            for (int k = i + 1; k < t.Count; k++)
            {
                var x = t[k].ToLowerInvariant();
                if (x.StartsWith(what)) return true;
                if (Regex.IsMatch(x, "^(y+|m+|d+|h+|a+)$")) return false;
            }
            return false;
        }
    }

    // ───────────────────────── 파워포인트 ─────────────────────────

    sealed class Pptx
    {
        const double SlideWidthPx = 960;
        readonly Pkg _pkg;
        readonly string _main;
        double _scale = 1;   // EMU → 화면 px
        int _images;

        /// 그룹 도형 좌표 변환: 화면 x = Ox + (EMU x - Cx) * Sx
        readonly record struct Tf(double Ox, double Oy, double Cx, double Cy, double Sx, double Sy)
        {
            public static readonly Tf Identity = new(0, 0, 0, 0, 1, 1);
            public double X(double x) => Ox + (x - Cx) * Sx;
            public double Y(double y) => Oy + (y - Cy) * Sy;
        }

        sealed class Ctx
        {
            public required string Part;
            public required Dictionary<string, (string Target, string Type)> Rels;
            public required ThemeColors Theme;
            public XElement? Layout, Master;
            public Dictionary<string, (string Target, string Type)>? LayoutRels, MasterRels;
        }

        public Pptx(Pkg pkg)
        {
            _pkg = pkg;
            _main = pkg.MainPart() ?? "ppt/presentation.xml";
        }

        public Result Render()
        {
            var pres = _pkg.Xml(_main) ?? throw new InvalidDataException("ppt/presentation.xml 이 없습니다");
            var rels = _pkg.Rels(_main);
            var sz = pres.Root?.Element(P + "sldSz");
            double cx = Attr(sz, "cx", 12192000), cy = Attr(sz, "cy", 6858000);
            _scale = SlideWidthPx / cx;
            double hPx = cy * _scale;
            var ids = pres.Root?.Element(P + "sldIdLst")?.Elements(P + "sldId").Select(e => Val(e, R + "id")).Where(id => id != null && rels.ContainsKey(id)).ToList() ?? new();
            var sb = new StringBuilder();
            int n = 0;
            foreach (var id in ids)
            {
                n++;
                if (sb.Length > MaxHtml) { sb.Append("<p class=\"missing\">미리 보기 한도를 넘어 뒤 슬라이드는 생략했어요</p>"); break; }
                var part = rels[id!].Target;
                var slide = _pkg.Xml(part)?.Root;
                if (slide == null) continue;
                if (Val(slide, "show") is "0" or "false") continue;
                var ctx = MakeCtx(part);
                sb.Append($"<div class=\"slide\" style=\"width:{Px(SlideWidthPx)};height:{Px(hPx)};{Background(slide, ctx)}\">");
                // 마스터·레이아웃의 장식(로고·선 등)을 먼저, 그 위에 슬라이드 도형
                if (Val(slide, "showMasterSp") is not ("0" or "false"))
                {
                    if (ctx.Master != null && Val(ctx.Layout, "showMasterSp") is not ("0" or "false"))
                        Shapes(ctx.Master.Element(P + "cSld")?.Element(P + "spTree"), sb, WithRels(ctx, ctx.MasterRels), Tf.Identity, decorOnly: true);
                    if (ctx.Layout != null)
                        Shapes(ctx.Layout.Element(P + "cSld")?.Element(P + "spTree"), sb, WithRels(ctx, ctx.LayoutRels), Tf.Identity, decorOnly: true);
                }
                Shapes(slide.Element(P + "cSld")?.Element(P + "spTree"), sb, ctx, Tf.Identity, decorOnly: false);
                sb.Append("</div>");
                sb.Append($"<div class=\"num\">{n} / {ids.Count}</div>");
            }
            var css =
                ".slide{position:relative;margin:16px auto 4px;background:#fff;box-shadow:0 1px 4px rgba(0,0,0,.3);overflow:hidden}" +
                ".num{text-align:center;color:#666;font-size:12px;margin-bottom:12px}" +
                ".sp{position:absolute;box-sizing:border-box;display:flex;flex-direction:column;overflow:visible}" +
                ".sp p{margin:0;white-space:pre-wrap;line-height:1.15}" +
                ".sp img{width:100%;height:100%;display:block}" +
                ".sp table{border-collapse:collapse;width:100%;height:100%}.sp td{border:1px solid #888;vertical-align:top;padding:2px 4px}";
            var summary = $"슬라이드 {ids.Count}장 · 그림 {_images}개 · 글·그림 위치 위주(효과·차트는 빠져요)" + (_pkg.ImagesSkipped ? " · 그림 일부 생략(용량)" : "");
            return new Result(Page("pptx", css, sb), "파워포인트", summary);
        }

        // C# 의 with 식을 클래스에 못 써서 직접 만든다
        static Ctx WithRels(Ctx c, Dictionary<string, (string Target, string Type)>? rels) =>
            new() { Part = c.Part, Rels = rels ?? c.Rels, Theme = c.Theme, Layout = c.Layout, Master = c.Master, LayoutRels = c.LayoutRels, MasterRels = c.MasterRels };

        Ctx MakeCtx(string part)
        {
            var rels = _pkg.Rels(part);
            var layoutPart = rels.Values.FirstOrDefault(r => r.Type.EndsWith("/slideLayout")).Target;
            XElement? layout = null, master = null;
            Dictionary<string, (string, string)>? lrels = null, mrels = null;
            ThemeColors theme = new(null);
            if (layoutPart != null)
            {
                layout = _pkg.Xml(layoutPart)?.Root;
                lrels = _pkg.Rels(layoutPart);
                var masterPart = lrels.Values.FirstOrDefault(r => r.Item2.EndsWith("/slideMaster")).Item1;
                if (masterPart != null)
                {
                    master = _pkg.Xml(masterPart)?.Root;
                    mrels = _pkg.Rels(masterPart);
                    var themePart = mrels.Values.FirstOrDefault(r => r.Item2.EndsWith("/theme")).Item1;
                    if (themePart != null) theme = new ThemeColors(_pkg.Xml(themePart));
                }
            }
            return new Ctx { Part = part, Rels = rels, Theme = theme, Layout = layout, Master = master, LayoutRels = lrels, MasterRels = mrels };
        }

        string Background(XElement slide, Ctx ctx)
        {
            foreach (var (src, rels) in new[] { (slide, ctx.Rels), (ctx.Layout, ctx.LayoutRels), (ctx.Master, ctx.MasterRels) })
            {
                var bg = src?.Element(P + "cSld")?.Element(P + "bg");
                if (bg == null) continue;
                var pr = bg.Element(P + "bgPr");
                if (pr != null)
                {
                    if (ctx.Theme.Resolve(pr.Element(A + "solidFill")) is string c) return $"background:{c};";
                    if (pr.Element(A + "gradFill")?.Descendants(A + "gs").FirstOrDefault() is XElement gs && ctx.Theme.Resolve(gs) is string g) return $"background:{g};";
                    if (pr.Element(A + "blipFill")?.Element(A + "blip") is XElement blip && Val(blip, R + "embed") is string id
                        && rels != null && rels.TryGetValue(id, out var rel) && _pkg.ImageUri(rel.Target) is string uri)
                        return $"background:url('{uri}') center/cover no-repeat;";
                }
                if (bg.Element(P + "bgRef") is XElement bref && ctx.Theme.Resolve(bref) is string rc) return $"background:{rc};";
            }
            return "";
        }

        /// 자리 표시자(제목·본문 등)는 위치가 레이아웃·마스터에만 있는 경우가 많다
        XElement? PlaceholderXfrm(XElement? ph, Ctx ctx, out XElement? inherited)
        {
            inherited = null;
            if (ph == null) return null;
            var type = Val(ph, "type") ?? "body"; var idx = Val(ph, "idx");
            foreach (var src in new[] { ctx.Layout, ctx.Master })
            {
                var sps = src?.Element(P + "cSld")?.Element(P + "spTree")?.Descendants(P + "sp") ?? Enumerable.Empty<XElement>();
                XElement? Match(Func<XElement, bool> f) => sps.FirstOrDefault(s => s.Element(P + "nvSpPr")?.Element(P + "nvPr")?.Element(P + "ph") is XElement p && f(p));
                var m = (idx != null ? Match(p => Val(p, "idx") == idx) : null)
                        ?? Match(p => (Val(p, "type") ?? "body") == type)
                        ?? (type is "ctrTitle" ? Match(p => Val(p, "type") == "title") : type is "subTitle" ? Match(p => (Val(p, "type") ?? "body") == "body") : null);
                if (m?.Element(P + "spPr")?.Element(A + "xfrm") is XElement x) { inherited = m; return x; }
                if (m != null) inherited ??= m;
            }
            return null;
        }

        void Shapes(XElement? tree, StringBuilder sb, Ctx ctx, Tf tf, bool decorOnly)
        {
            if (tree == null) return;
            foreach (var e in tree.Elements())
            {
                if (sb.Length > MaxHtml) return;
                var el = e.Name == MC + "AlternateContent" ? (e.Element(MC + "Choice") ?? e.Element(MC + "Fallback"))?.Elements().FirstOrDefault() : e;
                if (el == null) continue;
                var ph = el.Element(el.Name.LocalName switch { "sp" => P + "nvSpPr", "pic" => P + "nvPicPr", "graphicFrame" => P + "nvGraphicFramePr", "grpSp" => P + "nvGrpSpPr", _ => P + "nvCxnSpPr" })?
                    .Element(P + "nvPr")?.Element(P + "ph");
                // 마스터·레이아웃의 자리 표시자는 "여기에 제목 입력" 같은 안내라 그리지 않는다
                if (decorOnly && ph != null) continue;
                if (el.Name == P + "sp") Shape(el, ph, sb, ctx, tf);
                else if (el.Name == P + "pic") Picture(el, sb, ctx, tf);
                else if (el.Name == P + "graphicFrame") Frame(el, sb, ctx, tf);
                else if (el.Name == P + "cxnSp") Line(el, sb, ctx, tf);
                else if (el.Name == P + "grpSp")
                {
                    var x = el.Element(P + "grpSpPr")?.Element(A + "xfrm");
                    var off = x?.Element(A + "off"); var ext = x?.Element(A + "ext");
                    var chOff = x?.Element(A + "chOff"); var chExt = x?.Element(A + "chExt");
                    double ecx = Attr(ext, "cx"), ecy = Attr(ext, "cy"), ccx = Attr(chExt, "cx", ecx), ccy = Attr(chExt, "cy", ecy);
                    var inner = new Tf(tf.X(Attr(off, "x")), tf.Y(Attr(off, "y")), Attr(chOff, "x"), Attr(chOff, "y"),
                        tf.Sx * (ccx > 0 ? ecx / ccx : 1), tf.Sy * (ccy > 0 ? ecy / ccy : 1));
                    Shapes(el, sb, ctx, inner, decorOnly);
                }
            }
        }

        /// 위치·크기(px)와 회전
        (double X, double Y, double W, double H, string Extra)? Box(XElement? xfrm, Tf tf)
        {
            var off = xfrm?.Element(A + "off"); var ext = xfrm?.Element(A + "ext");
            if (off == null || ext == null) return null;
            double x = tf.X(Attr(off, "x")) * _scale, y = tf.Y(Attr(off, "y")) * _scale;
            double w = Attr(ext, "cx") * tf.Sx * _scale, h = Attr(ext, "cy") * tf.Sy * _scale;
            var extra = "";
            double rot = Attr(xfrm, "rot") / 60000;
            bool fh = Val(xfrm, "flipH") is "1" or "true", fv = Val(xfrm, "flipV") is "1" or "true";
            if (rot != 0 || fh || fv) extra = $"transform:rotate({Num(rot)}deg){(fh ? " scaleX(-1)" : "")}{(fv ? " scaleY(-1)" : "")};";
            return (x, y, w, h, extra);
        }

        static string Pos((double X, double Y, double W, double H, string Extra) b) =>
            $"left:{Px(b.X)};top:{Px(b.Y)};width:{Px(Math.Max(b.W, 1))};height:{Px(Math.Max(b.H, 1))};{b.Extra}";

        void Shape(XElement sp, XElement? ph, StringBuilder sb, Ctx ctx, Tf tf)
        {
            var spPr = sp.Element(P + "spPr");
            var xfrm = spPr?.Element(A + "xfrm") ?? PlaceholderXfrm(ph, ctx, out _);
            PlaceholderXfrm(ph, ctx, out var inherited);
            var box = Box(xfrm, tf);
            if (box == null) return;
            var css = new StringBuilder(Pos(box.Value));
            // 채우기: 직접 → 스타일(fillRef)
            if (spPr?.Element(A + "noFill") == null)
            {
                var fill = ctx.Theme.Resolve(spPr?.Element(A + "solidFill"))
                           ?? (spPr?.Element(A + "gradFill")?.Descendants(A + "gs").FirstOrDefault() is XElement gs ? ctx.Theme.Resolve(gs) : null)
                           ?? (Attr(sp.Element(P + "style")?.Element(A + "fillRef"), "idx") > 0 && spPr?.Element(A + "solidFill") == null ? ctx.Theme.Resolve(sp.Element(P + "style")?.Element(A + "fillRef")) : null);
                if (fill != null) css.Append($"background:{fill};");
            }
            var ln = spPr?.Element(A + "ln");
            if (ln?.Element(A + "noFill") == null)
            {
                var lc = ctx.Theme.Resolve(ln?.Element(A + "solidFill"))
                         ?? (ln == null || ln.Element(A + "solidFill") == null ? (Attr(sp.Element(P + "style")?.Element(A + "lnRef"), "idx") > 0 ? ctx.Theme.Resolve(sp.Element(P + "style")?.Element(A + "lnRef")) : null) : null);
                if (lc != null) css.Append($"border:{Px(Math.Max(1, Attr(ln, "w", 12700) * _scale))} solid {lc};");
            }
            switch (Val(spPr?.Element(A + "prstGeom"), "prst"))
            {
                case "ellipse": css.Append("border-radius:50%;"); break;
                case "roundRect": css.Append($"border-radius:{Px(Math.Min(box.Value.W, box.Value.H) * 0.16)};"); break;
            }
            // 글
            var body = sp.Element(P + "txBody");
            var bodyPr = body?.Element(A + "bodyPr");
            var inhBodyPr = inherited?.Element(P + "txBody")?.Element(A + "bodyPr");
            double Ins(string n, double def) => Attr(bodyPr, n, Attr(inhBodyPr, n, def)) * _scale;
            css.Append($"padding:{Px(Ins("tIns", 45720))} {Px(Ins("rIns", 91440))} {Px(Ins("bIns", 45720))} {Px(Ins("lIns", 91440))};");
            var anchor = Val(bodyPr, "anchor") ?? Val(inhBodyPr, "anchor") ?? (Val(ph, "type") is "title" or "ctrTitle" ? "ctr" : "t");
            css.Append(anchor switch { "ctr" => "justify-content:center;", "b" => "justify-content:flex-end;", _ => "" });
            if (Val(bodyPr, "vert") is "vert" or "eaVert") css.Append("writing-mode:vertical-rl;");
            sb.Append("<div class=\"sp\" style=\"").Append(css).Append("\">");
            if (body != null) Text(body, ph, sb, ctx);
            sb.Append("</div>");
        }

        /// 마스터의 글 스타일(제목·본문·기타)에서 단계별 기본 글자 크기·글머리
        XElement? MasterLevel(Ctx ctx, XElement? ph, int lvl)
        {
            var styles = ctx.Master?.Element(P + "txStyles");
            if (styles == null) return null;
            var type = ph == null ? null : Val(ph, "type") ?? "body";
            var st = type switch
            {
                "title" or "ctrTitle" => styles.Element(P + "titleStyle"),
                "body" or "subTitle" or "obj" => styles.Element(P + "bodyStyle"),
                _ => styles.Element(P + "otherStyle"),
            };
            return st?.Element(A + $"lvl{lvl + 1}pPr");
        }

        void Text(XElement body, XElement? ph, StringBuilder sb, Ctx ctx)
        {
            double fontScale = Attr(body.Element(A + "bodyPr")?.Element(A + "normAutofit"), "fontScale", 100000) / 100000;
            var lst = body.Element(A + "lstStyle");
            var counters = new int[9];
            foreach (var p in body.Elements(A + "p"))
            {
                if (sb.Length > MaxHtml) return;
                var pPr = p.Element(A + "pPr");
                int lvl = Math.Clamp((int)Attr(pPr, "lvl"), 0, 8);
                var lstLvl = lst?.Element(A + $"lvl{lvl + 1}pPr");
                var mLvl = MasterLevel(ctx, ph, lvl);
                var algn = Val(pPr, "algn") ?? Val(lstLvl, "algn") ?? Val(mLvl, "algn");
                var css = new StringBuilder();
                css.Append(algn switch { "ctr" => "text-align:center;", "r" => "text-align:right;", "just" or "dist" => "text-align:justify;", _ => "" });
                double marL = Attr(pPr, "marL", Attr(lstLvl, "marL", Attr(mLvl, "marL"))) * _scale, indent = Attr(pPr, "indent", Attr(lstLvl, "indent", Attr(mLvl, "indent"))) * _scale;
                if (marL != 0) css.Append($"padding-left:{Px(marL)};");
                if (indent != 0) css.Append($"text-indent:{Px(indent)};");
                var defSize = Attr(lstLvl?.Element(A + "defRPr"), "sz", Attr(mLvl?.Element(A + "defRPr"), "sz", 1800));
                var defColor = ctx.Theme.Resolve(lstLvl?.Element(A + "defRPr")?.Element(A + "solidFill")) ?? ctx.Theme.Resolve(mLvl?.Element(A + "defRPr")?.Element(A + "solidFill"));
                var runs = p.Elements().Where(x => x.Name == A + "r" || x.Name == A + "br" || x.Name == A + "fld").ToList();
                double firstSize = runs.Select(r => Attr(r.Element(A + "rPr"), "sz")).FirstOrDefault(s => s > 0);
                if (firstSize == 0) firstSize = Attr(p.Element(A + "endParaRPr"), "sz", defSize);
                css.Append($"font-size:{Px(firstSize / 100 * 96 / 72 * _scale * 9525 * fontScale)};");
                if (defColor != null) css.Append($"color:{defColor};");
                // 글머리
                string? bullet = null;
                bool noBullet = pPr?.Element(A + "buNone") != null || (pPr?.Element(A + "buChar") == null && pPr?.Element(A + "buAutoNum") == null && lstLvl?.Element(A + "buNone") != null);
                var buChar = pPr?.Element(A + "buChar") ?? lstLvl?.Element(A + "buChar") ?? (ph != null && !noBullet ? mLvl?.Element(A + "buChar") : null);
                var buNum = pPr?.Element(A + "buAutoNum") ?? lstLvl?.Element(A + "buAutoNum");
                if (!noBullet && runs.Count > 0)
                {
                    if (buNum != null)
                    {
                        counters[lvl]++;
                        for (int i = lvl + 1; i < 9; i++) counters[i] = 0;
                        int n = counters[lvl] + (int)Math.Clamp(Attr(buNum, "startAt", 1), 1, 32767) - 1;
                        var t = Val(buNum, "type") ?? "arabicPeriod";
                        bullet = (t.StartsWith("alphaLc") ? ((char)('a' + (n - 1) % 26)).ToString() : t.StartsWith("alphaUc") ? ((char)('A' + (n - 1) % 26)).ToString()
                                 : t.StartsWith("circleNum") && n <= 20 ? ((char)('\u2460' + n - 1)).ToString() : n.ToString())
                                 + (t.EndsWith("ParenR") ? ")" : t.EndsWith("ParenBoth") ? ")" : t.EndsWith("Period") ? "." : "");
                        if (t.EndsWith("ParenBoth")) bullet = "(" + bullet;
                    }
                    else if (Val(buChar, "char") is string ch && ch.Length > 0) bullet = ch[0] >= '\uf000' ? "•" : ch.Length > 4 ? ch[..4] : ch;
                }
                sb.Append("<p style=\"").Append(css).Append("\">");
                if (bullet != null) sb.Append("<span>").Append(Enc(bullet)).Append("</span>\u00a0");
                foreach (var r in runs)
                {
                    if (sb.Length > MaxHtml) break;
                    if (r.Name == A + "br") { sb.Append("<br>"); continue; }
                    var rPr = r.Element(A + "rPr");
                    var rc = new StringBuilder();
                    if (Attr(rPr, "sz") is var s && s > 0 && Math.Abs(s - firstSize) > 1) rc.Append($"font-size:{Px(s / 100 * 96 / 72 * _scale * 9525 * fontScale)};");
                    if (Val(rPr, "b") is "1" or "true") rc.Append("font-weight:bold;");
                    if (Val(rPr, "i") is "1" or "true") rc.Append("font-style:italic;");
                    if (Val(rPr, "u") is string u && u != "none") rc.Append("text-decoration:underline;");
                    if (Val(rPr, "strike") is string st && st != "noStrike") rc.Append("text-decoration:line-through;");
                    if (ctx.Theme.Resolve(rPr?.Element(A + "solidFill")) is string c) rc.Append($"color:{c};");
                    if (ctx.Theme.Resolve(rPr?.Element(A + "highlight")) is string hl) rc.Append($"background:{hl};");
                    if (Font(Val(rPr?.Element(A + "ea"), "typeface") ?? Val(rPr?.Element(A + "latin"), "typeface")) is string f) rc.Append($"font-family:{f},'Malgun Gothic',sans-serif;");
                    var text = Cap(r.Element(A + "t")?.Value ?? "");
                    if (rc.Length > 0) sb.Append("<span style=\"").Append(rc).Append("\">").Append(Enc(text)).Append("</span>");
                    else sb.Append(Enc(text));
                }
                sb.Append("</p>");
            }
        }

        void Picture(XElement pic, StringBuilder sb, Ctx ctx, Tf tf)
        {
            var box = Box(pic.Element(P + "spPr")?.Element(A + "xfrm"), tf);
            if (box == null) return;
            var id = Val(pic.Element(P + "blipFill")?.Element(A + "blip"), R + "embed");
            _images++;
            var uri = id != null && ctx.Rels.TryGetValue(id, out var rel) ? _pkg.ImageUri(rel.Target) : null;
            if (uri == null)
            {
                sb.Append($"<div class=\"sp missing\" style=\"{Pos(box.Value)}\">[그림]</div>");
                return;
            }
            sb.Append($"<div class=\"sp\" style=\"{Pos(box.Value)}\"><img alt=\"\" src=\"{uri}\"></div>");
        }

        void Frame(XElement gf, StringBuilder sb, Ctx ctx, Tf tf)
        {
            var box = Box(gf.Element(P + "xfrm"), tf);
            if (box == null) return;
            var tbl = gf.Descendants(A + "tbl").FirstOrDefault();
            if (tbl == null)
            {
                var what = gf.Descendants(A + "graphicData").FirstOrDefault()?.Attribute("uri")?.Value ?? "";
                sb.Append($"<div class=\"sp missing\" style=\"{Pos(box.Value)}\">[{(what.Contains("chart") ? "차트" : "개체")}는 미리 보기에서 못 그려요]</div>");
                return;
            }
            sb.Append($"<div class=\"sp\" style=\"{Pos(box.Value)}\"><table><colgroup>");
            foreach (var g in tbl.Element(A + "tblGrid")?.Elements(A + "gridCol") ?? Enumerable.Empty<XElement>())
                sb.Append($"<col style=\"width:{Px(Attr(g, "w") * tf.Sx * _scale)}\">");
            sb.Append("</colgroup>");
            foreach (var tr in tbl.Elements(A + "tr"))
            {
                if (sb.Length > MaxHtml) break;
                sb.Append($"<tr style=\"height:{Px(Attr(tr, "h") * tf.Sy * _scale)}\">");
                foreach (var tc in tr.Elements(A + "tc"))
                {
                    if (sb.Length > MaxHtml) break;
                    if (Val(tc, "hMerge") is "1" or "true" || Val(tc, "vMerge") is "1" or "true") continue;
                    sb.Append("<td");
                    if (Attr(tc, "gridSpan") is var gs && gs > 1) sb.Append($" colspan=\"{(int)Math.Min(gs, 1000)}\"");
                    if (Attr(tc, "rowSpan") is var rs && rs > 1) sb.Append($" rowspan=\"{(int)Math.Min(rs, 1000)}\"");
                    if (ctx.Theme.Resolve(tc.Element(A + "tcPr")?.Element(A + "solidFill")) is string bg) sb.Append($" style=\"background:{bg}\"");
                    sb.Append('>');
                    if (tc.Element(A + "txBody") is XElement body) Text(body, null, sb, ctx);
                    sb.Append("</td>");
                }
                sb.Append("</tr>");
            }
            sb.Append("</table></div>");
        }

        void Line(XElement cxn, StringBuilder sb, Ctx ctx, Tf tf)
        {
            var xfrm = cxn.Element(P + "spPr")?.Element(A + "xfrm");
            var box = Box(xfrm, tf);
            if (box == null) return;
            var ln = cxn.Element(P + "spPr")?.Element(A + "ln");
            var color = ctx.Theme.Resolve(ln?.Element(A + "solidFill")) ?? ctx.Theme.Resolve(cxn.Element(P + "style")?.Element(A + "lnRef")) ?? "#000000";
            double w = Math.Max(1, Attr(ln, "w", 12700) * _scale);
            var b = box.Value;
            bool fh = Val(xfrm, "flipH") is "1" or "true", fv = Val(xfrm, "flipV") is "1" or "true";
            double x1 = fh ? b.W : 0, x2 = fh ? 0 : b.W, y1 = fv ? b.H : 0, y2 = fv ? 0 : b.H;
            sb.Append($"<svg style=\"position:absolute;left:{Px(b.X)};top:{Px(b.Y)};overflow:visible\" width=\"{Num(Math.Max(b.W, 1))}\" height=\"{Num(Math.Max(b.H, 1))}\">" +
                      $"<line x1=\"{Num(x1)}\" y1=\"{Num(y1)}\" x2=\"{Num(x2)}\" y2=\"{Num(y2)}\" stroke=\"{color}\" stroke-width=\"{Num(w)}\"/></svg>");
        }
    }
}
