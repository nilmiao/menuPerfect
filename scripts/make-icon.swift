// 生成 App 图标：swift scripts/make-icon.swift <输出.png>（1024×1024），再由 scripts/make-icon.sh 转成 icns
// 画面：深色圆角底，顶部一条菜单栏，右侧几颗常显图标；左侧图标被一道发光的箭头「收」走，越往左越淡
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let S: CGFloat = 1024
let img = NSImage(size: NSSize(width: S, height: S))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

// 圆角底（macOS 图标网格：824 内容区，四周留 100）
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 36, color: NSColor.black.withAlphaComponent(0.45).cgColor)
ctx.addPath(squircle); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(squircle); ctx.clip()
let bg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
  NSColor(srgbRed: 0.16, green: 0.13, blue: 0.36, alpha: 1).cgColor,
  NSColor(srgbRed: 0.05, green: 0.05, blue: 0.12, alpha: 1).cgColor,
] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])
// 右上角一团暖色光，增加层次
let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
  NSColor(srgbRed: 1.0, green: 0.55, blue: 0.35, alpha: 0.35).cgColor,
  NSColor(srgbRed: 1.0, green: 0.55, blue: 0.35, alpha: 0).cgColor,
] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 820, y: 860), startRadius: 0, endCenter: CGPoint(x: 820, y: 860), endRadius: 520, options: [])

// 菜单栏条
let barRect = CGRect(x: 100, y: 690, width: 824, height: 120)
ctx.setFillColor(NSColor.white.withAlphaComponent(0.10).cgColor); ctx.fill(barRect)
ctx.setFillColor(NSColor.white.withAlphaComponent(0.22).cgColor); ctx.fill(CGRect(x: 100, y: 690, width: 824, height: 3))

// 常显区：右侧三颗实心图标
let cy: CGFloat = 750
for (i, x) in [660.0, 740.0, 820.0].enumerated() {
  let r: CGFloat = 26
  ctx.setFillColor(NSColor.white.withAlphaComponent(i == 2 ? 0.95 : 0.85).cgColor)
  ctx.addPath(CGPath(roundedRect: CGRect(x: x - r, y: cy - r, width: r * 2, height: r * 2), cornerWidth: 12, cornerHeight: 12, transform: nil))
  ctx.fillPath()
}
// 隐藏区：左侧图标越往左越小越淡，像被吸进箭头
for (i, x) in [470.0, 380.0, 300.0, 230.0].enumerated() {
  let r: CGFloat = 24 - CGFloat(i) * 4
  ctx.setFillColor(NSColor.white.withAlphaComponent(0.55 - CGFloat(i) * 0.12).cgColor)
  ctx.addPath(CGPath(roundedRect: CGRect(x: x - r, y: cy - r, width: r * 2, height: r * 2), cornerWidth: r * 0.45, cornerHeight: r * 0.45, transform: nil))
  ctx.fillPath()
}

// 主体：一枚大号发光箭头「‹」，压在画面中下部
let chev = CGMutablePath()
chev.move(to: CGPoint(x: 610, y: 600))
chev.addLine(to: CGPoint(x: 400, y: 420))
chev.addLine(to: CGPoint(x: 610, y: 240))
ctx.saveGState()
ctx.setLineCap(.round); ctx.setLineJoin(.round)
ctx.setShadow(offset: .zero, blur: 60, color: NSColor(srgbRed: 1.0, green: 0.6, blue: 0.4, alpha: 0.9).cgColor)
ctx.addPath(chev); ctx.setLineWidth(96)
ctx.setStrokeColor(NSColor(srgbRed: 1.0, green: 0.66, blue: 0.45, alpha: 1).cgColor); ctx.strokePath()
ctx.restoreGState()
// 箭头内芯渐亮
ctx.saveGState()
ctx.addPath(chev); ctx.setLineWidth(96); ctx.setLineCap(.round); ctx.setLineJoin(.round)
ctx.replacePathWithStrokedPath(); ctx.clip()
let core = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
  NSColor(srgbRed: 1.0, green: 0.93, blue: 0.82, alpha: 1).cgColor,
  NSColor(srgbRed: 1.0, green: 0.55, blue: 0.38, alpha: 1).cgColor,
] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(core, start: CGPoint(x: 0, y: 660), end: CGPoint(x: 0, y: 180), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
ctx.restoreGState()
ctx.restoreGState()

// 细高光描边
ctx.addPath(squircle); ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.12).cgColor); ctx.setLineWidth(3); ctx.strokePath()
img.unlockFocus()

let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
