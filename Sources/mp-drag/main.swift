// mp-drag：MenuPerfect 内置的拖拽辅助程序
// 用法: mp-drag <x1> <x2> <y>  —— 在菜单栏上执行一次 ⌘+拖拽，从 (x1,y) 拖到 (x2,y)，坐标为左上原点全局坐标
// 为什么单独成进程：macOS 27 上，拥有状态栏项的进程（MenuPerfect 本身）合成的 ⌘+拖拽会被系统忽略，
// 换事件源、换投递通道都无效；同样的事件由子进程发出则正常生效（实测对照）。子进程沿用父进程的辅助功能授权。
import CoreGraphics
import Foundation

let a = CommandLine.arguments
// 验收用的两个附加模式（仅由 MenuPerfect 调试入口调用）：
//   mp-drag move <x> <y>          把光标移到 (x,y)，发真实的 mouseMoved（悬停检测靠它，CGWarp 不产生移动事件）
//   mp-drag key <keycode> <flags> 发一次按键（flags 为 CGEventFlags 原始值）
if a.count == 4, a[1] == "move", let x = Double(a[2]), let y = Double(a[3]) {
  let start = CGEvent(source: nil)?.location ?? CGPoint(x: x, y: y + 200)
  for s in 1...10 {
    let p = CGPoint(x: start.x + (x - start.x) * CGFloat(s) / 10, y: start.y + (y - start.y) * CGFloat(s) / 10)
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(20_000)
  }
  exit(0)
}
if a.count == 4, a[1] == "key", let code = UInt16(a[2]), let flags = UInt64(a[3]) {
  for down in [true, false] {
    let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
    e?.flags = CGEventFlags(rawValue: flags)
    e?.post(tap: .cghidEventTap); usleep(30_000)
  }
  exit(0)
}
//   mp-drag drag <x1> <y1> <x2> <y2>  普通（不带 ⌘）拖动，验收设置窗口里的拖放用
if a.count == 6, a[1] == "drag", let x1 = Double(a[2]), let y1 = Double(a[3]), let x2 = Double(a[4]), let y2 = Double(a[5]) {
  func p(_ t: CGEventType, _ x: Double, _ y: Double) {
    CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)?.post(tap: .cghidEventTap)
  }
  let saved = CGEvent(source: nil)?.location ?? CGPoint(x: x1, y: y1)
  p(.mouseMoved, x1, y1); usleep(100_000)
  p(.leftMouseDown, x1, y1); usleep(150_000)
  for s in 1...30 {
    let f = Double(s) / 30
    p(.leftMouseDragged, x1 + (x2 - x1) * f, y1 + (y2 - y1) * f); usleep(25_000)
  }
  usleep(200_000); p(.leftMouseUp, x2, y2); usleep(100_000)
  CGWarpMouseCursorPosition(saved)
  exit(0)
}
guard a.count == 4, let x1 = Double(a[1]), let x2 = Double(a[2]), let y = Double(a[3]) else {
  FileHandle.standardError.write("usage: mp-drag <x1> <x2> <y>\n".data(using: .utf8)!); exit(2)
}
let from = CGPoint(x: x1, y: y), to = CGPoint(x: x2, y: y)
let saved = CGEvent(source: nil)?.location ?? from
func post(_ t: CGEventType, _ p: CGPoint) {
  let e = CGEvent(mouseEventSource: CGEventSource(stateID: .combinedSessionState), mouseType: t, mouseCursorPosition: p, mouseButton: .left)
  e?.flags = .maskCommand
  e?.post(tap: .cghidEventTap)
}
post(.leftMouseDown, from); usleep(30_000)
// 关键是每步间隔：实测 8ms 0/6、15ms 5/6、30ms 6/6 成功；步长 10~40 点在 30ms 间隔下都可靠，取 20 点
// MPDRAG_STEP / MPDRAG_INTERVAL_US 仅供调参实验
let env = ProcessInfo.processInfo.environment
let stepPt = Double(env["MPDRAG_STEP"] ?? "") ?? 20
let interval = UInt32(env["MPDRAG_INTERVAL_US"] ?? "") ?? 30_000
let steps = max(8, Int(abs(to.x - from.x) / stepPt))
for s in 1...steps {
  post(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * CGFloat(s) / CGFloat(steps), y: from.y)); usleep(interval)
}
usleep(30_000)
post(.leftMouseUp, to); usleep(30_000)
CGWarpMouseCursorPosition(saved)
exit(0)
