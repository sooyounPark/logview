// 로그뷰 아이콘 만들기: swift tools/make-icon.swift <출력 폴더.iconset>
// 짙은 종이 + 왼쪽 옅은 줄 번호 + 길이가 다른 로그 줄 + 한 단어만 노란 찾기 강조
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func rgb(_ r: Int, _ g: Int, _ b: Int, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: a)
}

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: s / 1024, y: s / 1024)
    // macOS 아이콘 격자: 1024 캔버스에 824 본체, 모서리 반경 185
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let path = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: rgb(0, 0, 0, 0.35))
    ctx.addPath(path); ctx.setFillColor(rgb(30, 32, 35)); ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(path); ctx.setStrokeColor(rgb(255, 255, 255, 0.08)); ctx.setLineWidth(3); ctx.strokePath()

    let small = px <= 32
    // 줄 길이(본문 폭 대비). 한 줄은 노란 강조 단어를 품는다.
    let rows: [(CGFloat, Bool)] = small
        ? [(0.80, false), (0.55, true), (0.70, false)]
        : [(0.78, false), (0.62, false), (0.86, true), (0.48, false), (0.72, false), (0.58, false)]
    let top: CGFloat = 790, bottom: CGFloat = 230
    let step = (top - bottom) / CGFloat(rows.count - 1)
    let barH: CGFloat = small ? 64 : 34
    let numX: CGFloat = 196, textX: CGFloat = small ? 250 : 300, textW: CGFloat = 560
    // 줄 번호 칸 구분선
    if !small {
        ctx.setFillColor(rgb(255, 255, 255, 0.10))
        ctx.fill(CGRect(x: 268, y: 190, width: 4, height: 644))
    }
    for (i, (len, hit)) in rows.enumerated() {
        let y = top - CGFloat(i) * step - barH / 2
        if !small {
            ctx.setFillColor(rgb(255, 255, 255, 0.22))
            ctx.fill(CGRect(x: numX, y: y + 6, width: 44, height: barH - 12))
        }
        let w = textW * len
        ctx.setFillColor(rgb(200, 204, 210, hit ? 0.9 : 0.62))
        let r = CGRect(x: textX, y: y, width: w, height: barH)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: barH / 2.6, cornerHeight: barH / 2.6, transform: nil)); ctx.fillPath()
        if hit {
            // 찾은 단어: 노란 강조
            let hx = textX + w * 0.30, hw = w * 0.34
            let hr = CGRect(x: hx - 10, y: y - 14, width: hw + 20, height: barH + 28)
            ctx.setFillColor(rgb(255, 214, 10))
            ctx.addPath(CGPath(roundedRect: hr, cornerWidth: 10, cornerHeight: 10, transform: nil)); ctx.fillPath()
            ctx.setFillColor(rgb(30, 32, 35, 0.85))
            let ir = CGRect(x: hx + 4, y: y + 2, width: hw - 8, height: barH - 4)
            ctx.addPath(CGPath(roundedRect: ir, cornerWidth: barH / 2.6, cornerHeight: barH / 2.6, transform: nil)); ctx.fillPath()
        }
    }
    let img = ctx.makeImage()!
    return NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! render(px).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
print("ok")
