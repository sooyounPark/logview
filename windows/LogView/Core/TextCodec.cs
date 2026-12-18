using System;
using System.Text;

namespace LogView.Core;

public enum LineEnding { LF, CRLF, CR }

public sealed record Decoded(string Text, int CodePage, bool Bom, LineEnding LineEnding);

/// 인코딩·줄 끝 판별과 변환. 맥판 TextCodec.swift 와 같은 규칙.
public static class TextCodec
{
    public const int Utf8 = 65001, Utf16LE = 1200, Utf16BE = 1201, Cp949 = 949, ShiftJis = 932, Latin1 = 28591;

    static TextCodec() => Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);

    public static readonly (string Name, int CodePage)[] Choices =
    {
        ("UTF-8", Utf8),
        ("한국어 (EUC-KR / CP949)", Cp949),
        ("UTF-16 LE", Utf16LE),
        ("UTF-16 BE", Utf16BE),
        ("일본어 (Shift_JIS)", ShiftJis),
        ("서유럽 (Latin-1)", Latin1),
    };

    public static string Name(int cp) => cp switch
    {
        Utf8 => "UTF-8",
        Cp949 => "EUC-KR",
        Utf16LE or Utf16BE => "UTF-16",
        ShiftJis => "Shift_JIS",
        Latin1 => "Latin-1",
        _ => Get(cp).WebName,
    };

    public static string LineEndingLabel(LineEnding le) => le switch { LineEnding.CRLF => "CRLF", LineEnding.CR => "CR", _ => "LF" };

    /// 대소문자 무시 찾기를 써도 되는 인코딩(영문 바이트가 늘 영문)
    public static bool AsciiSafe(int cp) => cp is Utf8 or Latin1 or 20127 or 1252;

    public static Encoding Get(int cp) => cp switch
    {
        Utf8 => new UTF8Encoding(false),
        Utf16LE => new UnicodeEncoding(false, false),
        Utf16BE => new UnicodeEncoding(true, false),
        _ => Encoding.GetEncoding(cp),
    };

    static Encoding Strict(int cp) => cp switch
    {
        Utf8 => new UTF8Encoding(false, true),
        Utf16LE => new UnicodeEncoding(false, false, true),
        Utf16BE => new UnicodeEncoding(true, false, true),
        _ => Encoding.GetEncoding(cp, EncoderFallback.ExceptionFallback, DecoderFallback.ExceptionFallback),
    };

    static bool StartsWith(ReadOnlySpan<byte> d, params byte[] p) => d.Length >= p.Length && d[..p.Length].SequenceEqual(p);

    /// UTF-8 검사. allowTruncatedTail 이면 샘플 끝에서 잘린 글자는 봐준다.
    public static bool IsValidUtf8(ReadOnlySpan<byte> p, bool allowTruncatedTail)
    {
        int n = p.Length, i = 0;
        while (i < n)
        {
            byte c = p[i];
            if (c < 0x80) { i++; continue; }
            int need;
            if (c >= 0xC2 && c <= 0xDF) need = 1;
            else if (c >= 0xE0 && c <= 0xEF) need = 2;
            else if (c >= 0xF0 && c <= 0xF4) need = 3;
            else return false;
            for (int k = 1; k <= need; k++)
            {
                if (i + k >= n) return allowTruncatedTail;
                if ((p[i + k] & 0xC0) != 0x80) return false;
            }
            i += need + 1;
        }
        return true;
    }

    /// (코드 페이지, BOM 있음)
    public static (int CodePage, bool Bom) Detect(ReadOnlySpan<byte> data, bool truncated)
    {
        if (StartsWith(data, 0xEF, 0xBB, 0xBF)) return (Utf8, true);
        if (StartsWith(data, 0xFF, 0xFE)) return (Utf16LE, true);
        if (StartsWith(data, 0xFE, 0xFF)) return (Utf16BE, true);
        if (IsValidUtf8(data, truncated)) return (Utf8, false);
        if (data.Length >= 4)
        {
            var sample = data[..Math.Min(4096, data.Length)];
            int oddZeros = 0;
            for (int i = 1; i < sample.Length; i += 2) if (sample[i] == 0) oddZeros++;
            if (oddZeros > sample.Length / 4) return (Utf16LE, false);
        }
        var body = data;
        if (truncated)
        {
            int nl = data.LastIndexOf((byte)0x0A);
            if (nl >= 0) body = data[..nl];
        }
        try { Strict(Cp949).GetCharCount(body); return (Cp949, false); }
        catch (DecoderFallbackException) { }
        return (Latin1, false);
    }

    public static bool LooksBinary(ReadOnlySpan<byte> sample)
    {
        if (StartsWith(sample, 0xFF, 0xFE) || StartsWith(sample, 0xFE, 0xFF)) return false;
        var head = sample[..Math.Min(8192, sample.Length)];
        if (head.IndexOf((byte)0) < 0) return false;
        // BOM 없는 UTF-16 LE 글은 홀수 자리에만 0이 있다
        return Detect(head, true).CodePage != Utf16LE;
    }

    public static string DecodeLossy(ReadOnlySpan<byte> data, int cp)
    {
        try { return Strict(cp).GetString(data); }
        catch (DecoderFallbackException) { }
        if (cp == Utf8) return Encoding.UTF8.GetString(data);
        // 끝에서 잘린 멀티바이트 글자
        for (int cut = 1; cut <= 3 && cut < data.Length; cut++)
        {
            try { return Strict(cp).GetString(data[..^cut]) + "…"; }
            catch (DecoderFallbackException) { }
        }
        return Get(cp).GetString(data);
    }

    public static Decoded Decode(byte[] data, int? overrideCp)
    {
        var (cp, bom) = Detect(data, false);
        if (overrideCp is int o)
        {
            cp = o;
            bom = (o == Utf8 && StartsWith(data, 0xEF, 0xBB, 0xBF))
                || (o == Utf16LE && StartsWith(data, 0xFF, 0xFE))
                || (o == Utf16BE && StartsWith(data, 0xFE, 0xFF));
        }
        ReadOnlySpan<byte> body = data;
        if (bom) body = body[(cp == Utf8 ? 3 : 2)..];
        var text = DecodeLossy(body, cp);
        var le = DetectLineEnding(text);
        if (le != LineEnding.LF) text = Normalize(text);
        return new Decoded(text, cp, bom, le);
    }

    public static LineEnding DetectLineEnding(string text)
    {
        int r = text.IndexOf('\r');
        if (r < 0) return LineEnding.LF;
        return r + 1 < text.Length && text[r + 1] == '\n' ? LineEnding.CRLF : LineEnding.CR;
    }

    public static string Normalize(string text) => text.Replace("\r\n", "\n").Replace('\r', '\n');

    /// 원래 인코딩으로 못 쓰는 글자가 있으면 null
    public static byte[]? Encode(string text, int cp, bool bom, LineEnding le)
    {
        var t = le switch { LineEnding.CRLF => text.Replace("\n", "\r\n"), LineEnding.CR => text.Replace('\n', '\r'), _ => text };
        byte[] body;
        try { body = Strict(cp).GetBytes(t); }
        catch (EncoderFallbackException) { return null; }
        if (!bom) return body;
        byte[] pre = cp switch { Utf8 => new byte[] { 0xEF, 0xBB, 0xBF }, Utf16LE => new byte[] { 0xFF, 0xFE }, Utf16BE => new byte[] { 0xFE, 0xFF }, _ => Array.Empty<byte>() };
        var r = new byte[pre.Length + body.Length];
        pre.CopyTo(r, 0);
        body.CopyTo(r, pre.Length);
        return r;
    }
}
