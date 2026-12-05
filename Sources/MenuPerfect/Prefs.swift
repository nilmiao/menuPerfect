import Foundation

/// 用户偏好，全部存在 UserDefaults，读取是内存级开销
enum Prefs {
  private static let d = UserDefaults.standard

  /// 鼠标悬停在菜单栏空白处即展开
  static var hoverToExpand: Bool {
    get { d.bool(forKey: "hoverToExpand") }
    set { d.set(newValue, forKey: "hoverToExpand") }
  }

  /// 展开后多少秒无菜单栏操作自动收起，0 表示关闭
  static var autoCollapseSeconds: Int {
    get { d.object(forKey: "autoCollapseSeconds") as? Int ?? 0 }
    set { d.set(newValue, forKey: "autoCollapseSeconds") }
  }

  /// 全局快捷键 ⌃⌥⌘B 切换展开/收起
  static var hotkeyEnabled: Bool {
    get { d.object(forKey: "hotkeyEnabled") as? Bool ?? true }
    set { d.set(newValue, forKey: "hotkeyEnabled") }
  }

  /// 展开速度（展开时图标滑回的节奏）
  static var expandSpeed: ExpandSpeed {
    get { ExpandSpeed(rawValue: d.string(forKey: "expandSpeed") ?? "") ?? .medium }
    set { d.set(newValue.rawValue, forKey: "expandSpeed") }
  }

  /// 分隔箭头的符号样式
  static var arrowStyle: ArrowStyle {
    get { ArrowStyle(rawValue: d.string(forKey: "arrowStyle") ?? "") ?? .chevron }
    set { d.set(newValue.rawValue, forKey: "arrowStyle") }
  }

  /// 鼠标离开后多少秒箭头图形淡出（点击区仍在），0 表示一直显示
  static var arrowAutoHideSeconds: Int {
    get { d.object(forKey: "arrowAutoHideSeconds") as? Int ?? 0 }
    set { d.set(newValue, forKey: "arrowAutoHideSeconds") }
  }
}

/// 箭头样式：收起态 / 展开态各用一个 SF Symbol
enum ArrowStyle: String, CaseIterable, Identifiable {
  case chevron, bold, triangle, dot, bar, eye, sparkle
  var id: String { rawValue }

  var name: String {
    switch self {
    case .chevron: "细箭头"
    case .bold: "粗箭头"
    case .triangle: "三角"
    case .dot: "圆点"
    case .bar: "竖线"
    case .eye: "眼睛"
    case .sparkle: "星芒"
    }
  }

  /// (收起时, 展开时)
  var symbols: (collapsed: String, expanded: String) {
    switch self {
    case .chevron: ("chevron.compact.left", "chevron.compact.right")
    case .bold: ("chevron.left", "chevron.right")
    case .triangle: ("arrowtriangle.left.fill", "arrowtriangle.right.fill")
    case .dot: ("circle.fill", "circle")
    case .bar: ("poweron", "poweron")
    case .eye: ("eye.slash", "eye")
    case .sparkle: ("sparkles", "sparkle")
    }
  }
}

/// 展开速度三档：快 = 系统原生，适中/慢 = 额外加一段先缓后快的放出动画
enum ExpandSpeed: String, CaseIterable, Identifiable {
  case fast, medium, slow
  var id: String { rawValue }
  var name: String { switch self { case .fast: "快"; case .medium: "适中"; case .slow: "慢" } }
  var ms: Int { switch self { case .fast: 0; case .medium: 250; case .slow: 400 } }
}
