import AppKit

enum Section: String, CaseIterable {
  case hidden = "隐藏区", visible = "常显区"
  init?(key: String) {
    switch key { case "hidden": self = .hidden; case "visible": self = .visible; default: return nil }
  }
}

/// 通过合成 ⌘+拖拽 改变菜单栏图标的真实位置（和用户手动按住 ⌘ 拖动完全等价）。
/// 规则（实测）：把图标松手在目标图标左半边 → 落在它左侧；右半边 → 落在它右侧。
enum Arranger {
  /// 把 item 移到 section 中 target 之前；target 为 nil 表示放到该区末尾（最右）。返回是否执行了拖拽
  @discardableResult
  static func move(_ item: BarItem, to section: Section, before target: BarItem?,
                   items: [BarItem], bar: BarController, allowSystem: Bool = false,
                   completion: (() -> Void)? = nil) -> Bool {
    // 护栏：收起时隐藏区图标不在菜单栏上，按坐标拖会拖到别的图标；系统图标默认不动，
    // 只有夹缝修正（allowSystem）会把夹在推杆和箭头之间的系统图标挪到推杆左侧
    guard bar.expanded, !bar.animating, allowSystem || !item.isSystem, target?.isSystem != true,
          let pusher = bar.hiddenBoundaryAX, let chevron = bar.chevronAX else { return false }
    let y = item.frame.midY
    let dropX: CGFloat
    if let t = target, t.id != item.id {
      dropX = t.frame.minX + min(4, t.frame.width / 4)
    } else {
      switch section {
      case .hidden:
        // 末尾 = 推杆左侧
        dropX = pusher.minX + 2
      case .visible:
        let movable = items.filter { $0.frame.minX >= chevron.maxX - 1 && !$0.isSystem && $0.id != item.id }
        if let last = movable.last { dropX = last.frame.maxX - min(4, last.frame.width / 4) }
        else { dropX = chevron.maxX - 3 }
      }
    }
    bar.suppressMonitors = true
    let from = CGPoint(x: item.frame.midX, y: y), to = CGPoint(x: dropX, y: y)
    // 必须在后台线程拖：MenuPerfect 自己也有状态栏项，系统重排菜单栏时要它的主线程响应，
    // 主线程被 usleep 占住会让这次拖拽静默失效（实测）
    DispatchQueue.global(qos: .userInteractive).async {
      cmdDrag(from: from, to: to)
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
        bar.suppressMonitors = false
        completion?()
      }
    }
    return true
  }

  /// 交给包内的 mp-drag 子进程执行（原因见 Sources/mp-drag/main.swift）。会阻塞调用线程约 0.2 秒，勿在主线程调用
  static func cmdDrag(from: CGPoint, to: CGPoint) {
    runHelper([from.x, to.x, from.y].map { String(format: "%.1f", $0) })
  }

  /// 运行内置的 mp-drag 子进程并等它结束（同步，调用方负责放到后台线程）
  static func runHelper(_ args: [String]) {
    let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/mp-drag")
    let p = Process()
    p.executableURL = helper
    p.arguments = args
    do { try p.run(); p.waitUntilExit() } catch { NSLog("MenuPerfect: mp-drag 启动失败 \(error)") }
  }
}
