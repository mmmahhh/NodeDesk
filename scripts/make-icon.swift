// 生成 App 图标：swift scripts/make-icon.swift <输出.png>
// 原创图形（渐变圆角方形 + 对话气泡 + 三个相连节点），不使用 NodeSeek 官方 logo。
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// 用左上角为原点，和设计稿坐标一致
ctx.translateBy(x: 0, y: size)
ctx.scaleBy(x: 1, y: -1)

// 1. 底板：macOS 图标网格 824×824，圆角 185，带投影
let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
let platePath = CGPath(roundedRect: plate, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 28, color: color(0x000000, 0.35))
ctx.addPath(platePath)
ctx.setFillColor(color(0x3A3F9E))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(platePath)
ctx.clip()
let bg = CGGradient(colorsSpace: space, colors: [color(0x7C86F7), color(0x5B5BD6), color(0x33287A)] as CFArray,
                    locations: [0, 0.5, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 140, y: 100), end: CGPoint(x: 884, y: 924), options: [])
// 顶部高光
let shine = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, 0.22), color(0xFFFFFF, 0)] as CFArray,
                       locations: [0, 1])!
ctx.drawLinearGradient(shine, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 520), options: [])
ctx.restoreGState()

// 2. 对话气泡（尾巴在左下）。主体和尾巴分开填充，避免叠加处被挖空
let body = CGPath(roundedRect: CGRect(x: 236, y: 268, width: 552, height: 416), cornerWidth: 120, cornerHeight: 120, transform: nil)
let tail = CGMutablePath()
tail.move(to: CGPoint(x: 312, y: 620))
tail.addQuadCurve(to: CGPoint(x: 262, y: 792), control: CGPoint(x: 316, y: 740))
tail.addQuadCurve(to: CGPoint(x: 452, y: 676), control: CGPoint(x: 372, y: 770))
tail.closeSubpath()
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 10), blur: 24, color: color(0x1A1450, 0.35))
ctx.beginTransparencyLayer(auxiliaryInfo: nil)
ctx.setFillColor(color(0xFFFFFF))
ctx.addPath(body); ctx.fillPath()
ctx.addPath(tail); ctx.fillPath()
ctx.endTransparencyLayer()
ctx.restoreGState()

// 3. 三个相连的节点
let nodes = [CGPoint(x: 372, y: 528), CGPoint(x: 512, y: 404), CGPoint(x: 652, y: 528)]
ctx.setLineCap(.round)
ctx.setLineWidth(30)
ctx.setStrokeColor(color(0xC9CCF8))
ctx.move(to: nodes[0]); ctx.addLine(to: nodes[1]); ctx.addLine(to: nodes[2])
ctx.strokePath()
let accents: [UInt32] = [0x5B5BD6, 0x7C86F7, 0x33287A]
for (i, p) in nodes.enumerated() {
    let r: CGFloat = i == 1 ? 58 : 50
    ctx.setFillColor(color(accents[i]))
    ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
}

let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
