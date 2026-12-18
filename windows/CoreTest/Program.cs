using System.Linq;
using System;
using System.IO;
using System.Text;
using LogView.Core;

int fails = 0;
void Check(bool ok, string what) { Console.WriteLine((ok ? "ok   " : "FAIL ") + what); if (!ok) fails++; }

var dir = Path.Combine(Path.GetTempPath(), "logview-coretest");
Directory.CreateDirectory(dir);

// 1. 인코딩 판별·왕복
var kor = "가나다 한글 테스트\r\n둘째 줄\r\n";
var cp949 = TextCodec.Get(TextCodec.Cp949).GetBytes(kor);
var d1 = TextCodec.Decode(cp949, null);
Check(d1.CodePage == TextCodec.Cp949 && d1.LineEnding == LineEnding.CRLF && d1.Text == "가나다 한글 테스트\n둘째 줄\n", "EUC-KR+CRLF 판별");
var back = TextCodec.Encode(d1.Text, d1.CodePage, d1.Bom, d1.LineEnding)!;
Check(back.AsSpan().SequenceEqual(cp949), "EUC-KR+CRLF 왕복이 원본과 같음");
var bomUtf8 = new byte[] { 0xEF, 0xBB, 0xBF }.Concat(Encoding.UTF8.GetBytes("abc\n")).ToArray();
var d2 = TextCodec.Decode(bomUtf8, null);
Check(d2.Bom && d2.Text == "abc\n" && TextCodec.Encode(d2.Text, d2.CodePage, d2.Bom, d2.LineEnding)!.AsSpan().SequenceEqual(bomUtf8), "UTF-8 BOM 유지");
Check(TextCodec.Encode("이모지 😀", TextCodec.Cp949, false, LineEnding.LF) == null, "EUC-KR로 못 쓰는 글자는 null");
var u16 = Encoding.Unicode.GetBytes("hello 세계\n");
Check(TextCodec.Detect(u16, false).CodePage == TextCodec.Utf16LE && !TextCodec.LooksBinary(u16), "BOM 없는 UTF-16 LE");
Check(TextCodec.LooksBinary(new byte[] { 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0x0D, 0x49, 0x48, 0x44, 0x52, 0, 0, 1, 0 }), "바이너리 판별(PNG 머리)");
var trunc = Encoding.UTF8.GetBytes("abc 한").AsSpan(0, 5).ToArray();
Check(TextCodec.Detect(trunc, true).CodePage == TextCodec.Utf8, "잘린 UTF-8 꼬리 허용");

// 2. 대용량 색인·찾기 (블록 경계를 여러 번 넘게)
var path = Path.Combine(dir, "big.log");
int lines = 300_000;
using (var w = new StreamWriter(path, false, new UTF8Encoding(false)))
    for (int i = 0; i < lines; i++)
        w.Write($"2026-12-17 09:00:00.{i % 1000:000} {(i % 97 == 0 ? "ERROR" : "INFO ")} 요청 처리 id={i}\n");

using var r = FileReader.Open(path)!;
var idx = new LineIndex(r);
var sw = System.Diagnostics.Stopwatch.StartNew();
idx.Scan(() => { }, () => false);
Console.WriteLine($"     색인 {sw.ElapsedMilliseconds}ms, {r.Size / 1048576.0:F1}MB");
Check(idx.LineCount == lines && idx.IsDone, $"줄 수 {idx.LineCount:N0}");
foreach (var n in new[] { 0, 1023, 1024, 1025, 2047, 2048, 150_000, lines - 1 })
    Check(idx.LineText(n, TextCodec.Utf8).EndsWith($"id={n}"), $"줄 {n} 내용");
var hit = idx.Search(Encoding.UTF8.GetBytes("id=250000\n"), 0, null, false, () => false);
Check(hit is { } h && idx.LineForOffset(h.Offset) == 250_000, "앞으로 찾기 → 줄 250000");
var hit2 = idx.Search(Encoding.UTF8.GetBytes("ERROR"), null, idx.LineRange(1000)!.Value.Start, false, () => false);
Check(hit2 is { } h2 && idx.LineForOffset(h2.Offset) == 970, "뒤로 찾기 → 970");
var hit3 = idx.Search(Encoding.UTF8.GetBytes("error"), idx.LineRange(lines - 1)!.Value.End, null, true, () => false);
Check(hit3 is { } h3 && h3.Wrapped && idx.LineForOffset(h3.Offset) == 0, "대소문자 무시 + 처음부터 다시");
Check(idx.Search(Encoding.UTF8.GetBytes("error"), 0, null, false, () => false) == null, "대소문자 구분이면 없음");

// 3. 파일이 커지면 이어서 색인
File.AppendAllText(path, "추가 줄 1\n추가 줄 2");
r.RefreshSize(); idx.InvalidateCache(); idx.Scan(() => { }, () => false);
Check(idx.LineCount == lines + 2 && idx.LineText(lines + 1, TextCodec.Utf8) == "추가 줄 2", "늘어난 줄 이어서 색인");

Directory.Delete(dir, true);
Console.WriteLine(fails == 0 ? "모두 통과" : $"{fails}개 실패");
return fails == 0 ? 0 : 1;
