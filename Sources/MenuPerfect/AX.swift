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

  /// 前台应用菜单（苹果、文件、编辑…）的右边界（全局 AX 坐标），拿不到返回 nil。可能阻塞几十毫秒，只在后台线程调用。
  /// 前台是自己时也返回 nil，由调用方按所在屏幕换算
  static func frontAppMenuRightEdge() -> CGFloat? {
    guard trusted, let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
          pid != ProcessInfo.processInfo.processIdentifier else { return nil }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.05)
    guard let bar: AXUIElement = attr(app, kAXMenuBarAttribute),
          let kids: [AXUIElement] = attr(bar, kAXChildrenAttribute),
          let last = kids.last, let f = frame(last) else { return nil }
    return f.maxX
  }
}

extension NSScreen {
  /// 主屏：全局坐标原点所在的屏，AX 坐标换算以它为准。注意它不一定是当前显示状态栏项的屏，
  /// 后者用 BarController.barScreen
  static var primary: NSScreen? { NSScreen.screens.first }

  /// 这块屏是否有菜单栏：「显示器具有单独空间」关闭时只有主屏有
  var hasMenuBar: Bool { NSScreen.screensHaveSeparateSpaces || isPrimary }
  /// 主屏判断按显示器编号比，不比对象（NSScreen 实例在屏幕变化后会重建）
  var isPrimary: Bool { displayID == NSScreen.primary?.displayID }
  var displayID: Int { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.intValue ?? 0 }

  /// 该屏菜单栏高度；菜单栏自动隐藏时退回 NSStatusBar 的厚度
  var menuBarHeight: CGFloat {
    let h = frame.maxY - visibleFrame.maxY
    return h > 0 ? h : NSStatusBar.system.thickness
  }
}

/// Cocoa 坐标（左下原点）转 AX 坐标（主屏左上原点）
func toAX(_ r: CGRect) -> CGRect {
  let h = NSScreen.primary?.frame.height ?? 0
  return CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
}
