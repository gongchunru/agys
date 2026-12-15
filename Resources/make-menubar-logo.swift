import AppKit
// 在 1024 坐标（y 向下）里用花瓣形状扇形叠放，输出单色模板图
func smooth(_ p: [CGPoint]) -> CGPath {
  let path = CGMutablePath()
  let n = p.count
  path.move(to: p[0])
  for i in 0..<n {
    let p0 = p[(i-1+n)%n], p1 = p[i], p2 = p[(i+1)%n], p3 = p[(i+2)%n]
    let c1 = CGPoint(x: p1.x + (p2.x-p0.x)/6, y: p1.y + (p2.y-p0.y)/6)
    let c2 = CGPoint(x: p2.x - (p3.x-p1.x)/6, y: p2.y - (p3.y-p1.y)/6)
    path.addCurve(to: p2, control1: c1, control2: c2)
  }
  path.closeSubpath()
  return path
}
let petal: [CGPoint] = [
  (215,765),(188,728),(205,675),(262,540),(335,385),(400,296),(450,268),(505,280),
  (585,380),(670,520),(745,630),(790,700),(783,745),(735,758),(690,735),(630,670),
  (570,605),(500,570),(430,600),(350,690),(275,760)
].map { CGPoint(x: $0.0, y: $0.1) }
let outPath = CommandLine.arguments[1]
let H: CGFloat = 1024
let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.translateBy(x: 0, y: H); ctx.scaleBy(x: 1, y: -1)
let pivot = CGPoint(x: 770, y: 745)
let gap = CGFloat(Double(CommandLine.arguments[2]) ?? 26)
let steps: [(angle: CGFloat, scale: CGFloat, alpha: CGFloat)] = [(27, 0.86, 0.4), (18, 0.9, 0.58), (9, 0.95, 0.78), (0, 1.0, 1.0)]
for s in steps {
  var t = CGAffineTransform(translationX: pivot.x, y: pivot.y)
  t = t.rotated(by: s.angle * .pi/180).scaledBy(x: s.scale, y: s.scale).translatedBy(x: -pivot.x, y: -pivot.y)
  let path = smooth(petal).copy(using: &t)!
  ctx.saveGState()
  ctx.setBlendMode(.clear); ctx.setLineWidth(gap*2); ctx.setLineJoin(.round)
  ctx.addPath(path); ctx.strokePath()
  ctx.addPath(path); ctx.fillPath()
  ctx.restoreGState()
  ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: s.alpha))
  ctx.addPath(path); ctx.fillPath()
}
let img = ctx.makeImage()!
// tight crop
let rep = NSBitmapImageRep(cgImage: img)
var minX = 1024, minY = 1024, maxX = 0, maxY = 0
for y in 0..<1024 { for x in 0..<1024 where rep.colorAt(x: x, y: y)!.alphaComponent > 0.05 { minX = min(minX,x); maxX = max(maxX,x); minY = min(minY,y); maxY = max(maxY,y) } }
let crop = img.cropping(to: CGRect(x: minX, y: minY, width: maxX-minX+1, height: maxY-minY+1))!
try! NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: outPath))
print(maxX-minX+1, maxY-minY+1)
