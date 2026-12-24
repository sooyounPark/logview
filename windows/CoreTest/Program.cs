using System.Linq;
using System;
using System.IO;
using System.Text;
using LogView.Core;

// 오피스 미리 보기 HTML 만들기: dotnet run -- office <파일> <out.html>
if (args.Length >= 3 && args[0] == "office")
{
    var sw0 = System.Diagnostics.Stopwatch.StartNew();
    var res = OfficeHtml.Convert(args[1]);
    File.WriteAllText(args[2], res.Html);
    Console.WriteLine($"{res.Kind} · {res.Summary} · {res.Html.Length / 1024}KB · {sw0.ElapsedMilliseconds}ms");
    return 0;
}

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

// 4. 오피스 미리 보기: 엑셀 숫자 서식
var NF = (Func<double, string, string>)((v, f) => OfficeHtml.NumberFormat.Format(v, f));
Check(NF(1234.5, "#,##0") == "1,235", "천 단위 쉼표 " + NF(1234.5, "#,##0"));
Check(NF(0.1234, "0.00%") == "12.34%", "백분율 " + NF(0.1234, "0.00%"));
Check(NF(1500, "#,##0\"원\"") == "1,500원", "뒤 글자 " + NF(1500, "#,##0\"원\""));
Check(NF(45000, "yyyy-mm-dd") == "2023-03-15", "날짜 " + NF(45000, "yyyy-mm-dd"));
Check(NF(45000, "yyyy\"년\" m\"월\" d\"일\"") == "2023년 3월 15일", "한글 날짜 " + NF(45000, "yyyy\"년\" m\"월\" d\"일\""));
Check(NF(0.5, "h:mm") == "12:00", "시각 " + NF(0.5, "h:mm"));
Check(NF(-5, "#,##0;(#,##0)") == "(5)", "음수 구역 " + NF(-5, "#,##0;(#,##0)"));
Check(NF(0.1 + 0.2, "General") == "0.3", "일반 " + NF(0.1 + 0.2, "General"));
Check(NF(45000.75, "yyyy-mm-dd hh:mm") == "2023-03-15 18:00", "날짜·시각 " + NF(45000.75, "yyyy-mm-dd hh:mm"));

// 5. 오피스 미리 보기: 작은 문서를 만들어 HTML 로 (글자는 꼭 이스케이프)
string MakeZip(string name, params (string Path, string Xml)[] parts)
{
    var zp = Path.Combine(dir, name);
    using var z = new System.IO.Compression.ZipArchive(File.Create(zp), System.IO.Compression.ZipArchiveMode.Create);
    foreach (var (pp, x) in parts) using (var w2 = new StreamWriter(z.CreateEntry(pp).Open())) w2.Write(x);
    return zp;
}
const string RelNs = "http://schemas.openxmlformats.org/package/2006/relationships";
const string OD = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";
string Rels(params (string Id, string Type, string Target)[] rs) =>
    $"<Relationships xmlns=\"{RelNs}\">" + string.Concat(rs.Select(r => $"<Relationship Id=\"{r.Id}\" Type=\"{OD}/{r.Type}\" Target=\"{r.Target}\"/>")) + "</Relationships>";
var docx = MakeZip("t.docx",
    ("_rels/.rels", Rels(("r1", "officeDocument", "word/document.xml"))),
    ("word/document.xml", "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body>" +
        "<w:p><w:r><w:rPr><w:b/></w:rPr><w:t>굵은 &lt;script&gt;alert(1)&lt;/script&gt;</w:t></w:r></w:p>" +
        "<w:tbl><w:tr><w:tc><w:p><w:r><w:t>칸1</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>칸2</w:t></w:r></w:p></w:tc></w:tr></w:tbl></w:body></w:document>"));
var dh = OfficeHtml.Convert(docx).Html;
Check(dh.Contains("font-weight:bold") && dh.Contains("&lt;script&gt;") && !dh.Contains("<script") && dh.Contains("<td>") && dh.Contains("칸2"), "docx 글·굵게·표, 글자 속 태그 이스케이프");
Check(dh.Contains("Content-Security-Policy") && dh.Contains("default-src 'none'"), "미리 보기 HTML 에 CSP");
var xlsx = MakeZip("t.xlsx",
    ("_rels/.rels", Rels(("r1", "officeDocument", "xl/workbook.xml"))),
    ("xl/_rels/workbook.xml.rels", Rels(("s1", "worksheet", "worksheets/sheet1.xml"), ("s2", "sharedStrings", "sharedStrings.xml"), ("s3", "styles", "styles.xml"))),
    ("xl/workbook.xml", "<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" xmlns:r=\"" + OD + "\"><sheets><sheet name=\"첫 시트\" sheetId=\"1\" r:id=\"s1\"/></sheets></workbook>"),
    ("xl/sharedStrings.xml", "<sst xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><si><t>이름</t></si></sst>"),
    ("xl/styles.xml", "<styleSheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><numFmts><numFmt numFmtId=\"164\" formatCode=\"#,##0&quot;원&quot;\"/></numFmts><cellXfs><xf numFmtId=\"0\"/><xf numFmtId=\"164\"/><xf numFmtId=\"14\"/></cellXfs></styleSheet>"),
    ("xl/worksheets/sheet1.xml", "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>" +
        "<row r=\"1\"><c r=\"A1\" t=\"s\"><v>0</v></c><c r=\"B1\" s=\"1\"><v>12000</v></c><c r=\"C1\" s=\"2\"><v>45000</v></c></row>" +
        "<row r=\"3\"><c r=\"B3\" t=\"inlineStr\"><is><t>&lt;b&gt;</t></is></c></row></sheetData>" +
        "<mergeCells><mergeCell ref=\"A1:A2\"/></mergeCells></worksheet>"));
var xh = OfficeHtml.Convert(xlsx).Html;
Check(xh.Contains("이름") && xh.Contains("12,000원") && xh.Contains("2023-03-15") && xh.Contains("&lt;b&gt;") && xh.Contains("rowspan=\"2\"") && xh.Contains("첫 시트"), "xlsx 공유 문자열·서식·날짜·병합");
var dtd = MakeZip("dtd.docx",
    ("_rels/.rels", Rels(("r1", "officeDocument", "word/document.xml"))),
    ("word/document.xml", "<?xml version=\"1.0\"?><!DOCTYPE x [<!ENTITY e SYSTEM \"file:///etc/passwd\">]><w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body><w:p><w:r><w:t>&e;</w:t></w:r></w:p></w:body></w:document>"));
bool rejected = false;
try { OfficeHtml.Convert(dtd); } catch (System.Xml.XmlException) { rejected = true; }
Check(rejected, "DTD·외부 개체가 든 문서는 거절");
var deepXml = "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body>" + string.Concat(Enumerable.Repeat("<w:sdt><w:sdtContent>", 2000)) + string.Concat(Enumerable.Repeat("</w:sdtContent></w:sdt>", 2000)) + "</w:body></w:document>";
var deep = MakeZip("deep.docx", ("_rels/.rels", Rels(("r1", "officeDocument", "word/document.xml"))), ("word/document.xml", deepXml));
bool deepRejected = false;
try { OfficeHtml.Convert(deep); } catch (InvalidDataException) { deepRejected = true; }
Check(deepRejected, "아주 깊게 중첩된 문서는 거절(재귀 넘침 방지)");
var deepX = MakeZip("deep.xlsx",
    ("_rels/.rels", Rels(("r1", "officeDocument", "xl/workbook.xml"))),
    ("xl/_rels/workbook.xml.rels", Rels(("s1", "worksheet", "worksheets/sheet1.xml"))),
    ("xl/workbook.xml", "<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" xmlns:r=\"" + OD + "\"><sheets><sheet name=\"a\" sheetId=\"1\" r:id=\"s1\"/></sheets></workbook>"),
    ("xl/worksheets/sheet1.xml", "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData><row r=\"1\"><c r=\"A1\" t=\"inlineStr\"><is>" +
        string.Concat(Enumerable.Repeat("<r>", 50000)) + string.Concat(Enumerable.Repeat("</r>", 50000)) + "</is></c></row></sheetData></worksheet>"));
bool deepXRejected = false;
try { var dxh = OfficeHtml.Convert(deepX).Html; deepXRejected = dxh.Contains("중첩"); } catch (InvalidDataException) { deepXRejected = true; }
Check(deepXRejected, "엑셀 시트(흘려 읽기)도 깊은 중첩은 거절");
var bigMerge = MakeZip("merge.xlsx",
    ("_rels/.rels", Rels(("r1", "officeDocument", "xl/workbook.xml"))),
    ("xl/_rels/workbook.xml.rels", Rels(("s1", "worksheet", "worksheets/sheet1.xml"))),
    ("xl/workbook.xml", "<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" xmlns:r=\"" + OD + "\"><sheets><sheet name=\"s\" sheetId=\"1\" r:id=\"s1\"/></sheets></workbook>"),
    ("xl/worksheets/sheet1.xml", "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData><row r=\"300\"><c r=\"CV300\"><v>1</v></c></row></sheetData><mergeCells>" +
        string.Concat(Enumerable.Repeat("<mergeCell ref=\"A1:CV300\"/><mergeCell ref=\"A0:B-5\"/><mergeCell ref=\"ZZZZZ1:A99999999999\"/>", 20000)) + "</mergeCells></worksheet>"));
var swm = System.Diagnostics.Stopwatch.StartNew();
OfficeHtml.Convert(bigMerge);
Check(swm.ElapsedMilliseconds < 5000, $"겹친·잘못된 병합이 많아도 금방 끝남 ({swm.ElapsedMilliseconds}ms)");

Directory.Delete(dir, true);
Console.WriteLine(fails == 0 ? "모두 통과" : $"{fails}개 실패");
return fails == 0 ? 0 : 1;
