import AppKit
import ApplicationServices

/// 菜单栏上一个图标
struct BarItem: Identifiable, Hashable {
  /// 跨次扫描稳定的标识：bundleID#同应用内序号
  let id: String
  let pid: pid_t
  let appName: String
  let title: String
  /// AX 坐标（主屏左上原点）
  let frame: CGRect
  let isSystem: Bool

  var displayName: String {
    if title.isEmpty || title == appName { return appName }
    return "\(appName) · \(title)"
  }

  var icon: NSImage? { NSRunningApplication(processIdentifier: pid)?.icon }
}

/// 用辅助功能 API 枚举菜单栏图标。
///
/// 挨个问所有进程要 0.6~1.5 秒（个别进程不响应会卡到超时），这里做两件事提速：
/// 1. 记住「哪些进程有菜单栏图标」，后续只问它们，有新应用启动时才做一次全量；
/// 2. 并发查询，每个进程的 AX 超时压到 80 ms。
final class MenuBarScanner {
  private var knownPids: Set<pid_t> = []
  private var needFull = true
  /// 是否已在展开状态下做过全量扫描。收起时被收进 « 的应用 AX 读不到，
  /// 若首次全量扫描发生在收起状态，名单会缺这些应用（实测：重启后只剩 7 个图标）
  private var hadExpandedFull = false

  /// observe=false：不订阅应用启动/退出通知，每次都全量扫描（给后台自检用，避免跨线程改状态）
  private let alwaysFull: Bool
  init(observe: Bool = true) {
    alwaysFull = !observe
    guard observe else { return }
    let nc = NSWorkspace.shared.notificationCenter
    nc.addObserver(self, selector: #selector(appLaunched), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
    nc.addObserver(self, selector: #selector(appTerminated(_:)), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
  }

  @objc private func appLaunched() { needFull = true; hadExpandedFull = false }
  @objc private func appTerminated(_ n: Notification) {
    if let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { knownPids.remove(a.processIdentifier) }
  }

  /// 返回按从左到右排好的图标列表（不含 MenuPerfect 自己）
  func scan(expanded: Bool) -> [BarItem] {
    let me = ProcessInfo.processInfo.processIdentifier
    let full = alwaysFull || needFull || (expanded && !hadExpandedFull)
    if full && expanded { hadExpandedFull = true }
    let apps = NSWorkspace.shared.runningApplications.filter { a in
      a.processIdentifier != me && (full || knownPids.contains(a.processIdentifier))
    }
    var results = [[BarItem]](repeating: [], count: apps.count)
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: apps.count) { i in
      let items = Self.items(of: apps[i])
      lock.lock(); results[i] = items; lock.unlock()
    }
    let all = results.flatMap { $0 }
    // 只增不减：收起状态下被收进 « 的图标 AX 读不到，不能因此把进程从名单里删掉
    knownPids.formUnion(all.map(\.pid))
    needFull = false
    return all.sorted { $0.frame.minX < $1.frame.minX }
  }

  private static func items(of a: NSRunningApplication) -> [BarItem] {
    let ax = AXUIElementCreateApplication(a.processIdentifier)
    AXUIElementSetMessagingTimeout(ax, 0.08)
    guard let bar: AXUIElement = AX.attr(ax, "AXExtrasMenuBar"),
          let kids: [AXUIElement] = AX.attr(bar, kAXChildrenAttribute) else { return [] }
    let bid = a.bundleIdentifier ?? "pid\(a.processIdentifier)"
    let name = a.localizedName ?? bid
    var found: [(AXUIElement, CGRect)] = []
    for k in kids { if let f = AX.frame(k), f.width > 0 { found.append((k, f)) } }
    // 从右往左编号：系统只会把最左边的图标收进 «，所以收起/展开前后留在菜单栏上的图标编号不变
    found.sort { $0.1.minX > $1.1.minX }
    var out: [BarItem] = []
    for (n, (k, f)) in found.enumerated() {
      let t: String = AX.attr(k, kAXTitleAttribute) ?? ""
      let desc: String = AX.attr(k, kAXDescriptionAttribute) ?? ""
      let axid: String = AX.attr(k, "AXIdentifier") ?? ""
      // 标题和描述会变（角标数字、CPU 占用率、输入法名），不能进 id；应用自己设了 AXIdentifier 就用它
      let key = axid.isEmpty ? "r\(n)" : axid
      out.append(BarItem(id: "\(bid)#\(key)", pid: a.processIdentifier, appName: name,
                         title: t.isEmpty ? (desc.count <= 24 ? desc : "") : t, frame: f,
                         isSystem: bid.hasPrefix("com.apple.")))  // 苹果自带的（时钟、控制中心、聚焦、输入法等）一律视为系统图标
    }
    return out
  }
}
