import AppKit
import ApplicationServices

/// 辅助功能 API 的薄封装。坐标系统一用 AX/CGEvent 的「左上角原点」全局坐标。
enum AX {
  static var trusted: Bool { AXIsProcessTrusted() }

  static func requestTrust() {
    _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
  }

  static func attr<T>(_ e: AXUIElement, _ a: String) -> T? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success else { return nil }
    return v as? T
  }

  static func frame(_ e: AXUIElement) -> CGRect? {
    guard let pv: AXValue = attr(e, kAXPositionAttribute), let sv: AXValue = attr(e, kAXSizeAttribute) else { return nil }
    var p = CGPoint.zero, s = CGSize.zero
    AXValueGetValue(pv, .cgPoint, &p); AXValueGetValue(sv, .cgSize, &s)
    return CGRect(origin: p, size: s)
  }

  /// 前台应用菜单（苹果、文件、编辑…）在主屏上的右边界，拿不到返回 nil。可能阻塞几十毫秒，只在后台线程调用
  static func frontAppMenuRightEdge() -> CGFloat? {
    guard trusted, let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
    // 前台是自己（设置窗口）：MenuPerfect 没有应用菜单，菜单栏左侧只有苹果菜单
    if pid == ProcessInfo.processInfo.processIdentifier { return 120 }  // 主屏原点恒为 (0,0)；本函数在后台线程调用，不碰 NSScreen
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.05)
    guard let bar: AXUIElement = attr(app, kAXMenuBarAttribute),
          let kids: [AXUIElement] = attr(bar, kAXChildrenAttribute),
          let last = kids.last, let f = frame(last) else { return nil }
    return f.maxX
  }
}

extension NSScreen {
  /// 主屏（含菜单栏）
  static var menuBarScreen: NSScreen? { NSScreen.screens.first }

  /// 该屏菜单栏高度；菜单栏自动隐藏时退回 NSStatusBar 的厚度
  var menuBarHeight: CGFloat {
    let h = frame.maxY - visibleFrame.maxY
    return h > 0 ? h : NSStatusBar.system.thickness
  }
}

/// Cocoa 坐标（左下原点）转 AX 坐标（主屏左上原点）
func toAX(_ r: CGRect) -> CGRect {
  let h = NSScreen.menuBarScreen?.frame.height ?? 0
  return CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
}
