import AppKit

/// 菜单栏收起/展开的核心。
///
/// 菜单栏布局（从左到右）：[隐藏区图标…] [推杆 pusher] [箭头 chevron] [常显区图标…] [系统图标]
///
/// macOS 27 上单个状态栏项最宽约为屏宽一半，超出会被系统直接移除；空间不足时系统从最左边开始
/// 把图标收进自带的 « 溢出按钮。所以收起时把推杆拉宽，它和左边的隐藏区一起被系统收走；
/// 箭头本身也拉宽，成为一大块「点一下就展开」的空白区域。展开时两者缩回，图标原地回来。
/// 全程只改两个 length 值，没有截图、没有轮询、没有定时器。
final class BarController: NSObject {
  static let chevronName = "mp_chevron"
  static let pusherName = "mp_pusher"

  private let chevron: NSStatusItem
  private let pusher: NSStatusItem
  /// 箭头右边界（AX 坐标）的稳定值：展开状态下记录。收起过程中窗口位置会处在过渡态，
  /// 直接读会把箭头区算成最小宽度（实测 22 点，导致 3840 宽屏上隐藏区收不起来）
  private var anchorRight: CGFloat?
  /// 收起后自检用的扫描器，只在 axQueue 上使用
  private let checkScanner = MenuBarScanner(observe: false)
  private var verifiedKey: String?
  private var anchorKey: String { "anchorRight.\(Int(NSScreen.menuBarScreen?.frame.width ?? 0))" }
  private let arrow = NSImageView()
  private var hoverOwner: HoverOwner?

  private(set) var expanded = true
  /// 排序等操作期间强制保持展开
  var pinnedOpen = false
  /// 自己合成鼠标事件（排序拖拽）期间忽略全局监听，避免把自己的拖拽当成用户点击
  var suppressMonitors = false
  var onOpenSettings: (() -> Void)?

  private var downMonitor: Any?
  private var upMonitor: Any?
  private var pendingCollapse = false
  private var autoCollapse: DispatchWorkItem?

  private let expandedChevronLength: CGFloat = 22

  override init() {
    let d = UserDefaults.standard
    // 首次运行时给系统一个摆放位置提示（距屏幕右侧的点数），之后系统按用户拖动后的位置自动保存
    for (name, pos) in [(Self.chevronName, 340.0), (Self.pusherName, 341.0)] {
      let key = "NSStatusItem Preferred Position \(name)"
      if d.object(forKey: key) == nil { d.set(pos, forKey: key) }
    }
    chevron = NSStatusBar.system.statusItem(withLength: expandedChevronLength)
    chevron.autosaveName = Self.chevronName
    pusher = NSStatusBar.system.statusItem(withLength: 0)
    pusher.autosaveName = Self.pusherName
    super.init()

    if let b = chevron.button {
      b.target = self
      b.action = #selector(chevronClicked)
      b.sendAction(on: [.leftMouseUp, .rightMouseUp])
      arrow.imageScaling = .scaleProportionallyDown
      arrow.translatesAutoresizingMaskIntoConstraints = false
      b.addSubview(arrow)
      NSLayoutConstraint.activate([
        arrow.trailingAnchor.constraint(equalTo: b.trailingAnchor, constant: -4),
        arrow.centerYAnchor.constraint(equalTo: b.centerYAnchor),
        arrow.widthAnchor.constraint(equalToConstant: 14),
        arrow.heightAnchor.constraint(equalToConstant: 16),
      ])
      b.toolTip = "MenuPerfect：点击展开/收起，右键打开菜单"
    }
    pusher.button?.toolTip = "MenuPerfect 隐藏区边界（⌘ 拖动可调整）"

    let wsnc = NSWorkspace.shared.notificationCenter
    wsnc.addObserver(self, selector: #selector(refreshMenuRight), name: NSWorkspace.didActivateApplicationNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(layoutChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)

    installMonitors()
    installTracking()
    applyPrefs()
    // 先用上次保存的箭头右边界（按屏宽区分），再等展开态布局完成后重新记录，然后收起。
    // 启动瞬间窗口尚未布局，立刻读会读不到（实测 anchor=nil，首次收起只有 160 点宽）
    anchorRight = UserDefaults.standard.object(forKey: anchorKey) as? CGFloat
    refreshMenuRight()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
      self.recordAnchor()
      self.collapse()
    }
  }

  // MARK: 状态切换

  func toggle() { expanded ? collapse() : expand() }

  func expand() {
    pendingCollapse = false
    expanded = true
    arrow.image = rightArrow
    // 箭头区从上千点宽缩回 22 点时，系统先按旧左边界缩放窗口、再用自带动画把它挪回右侧，
    // 箭头会从屏幕左边「飞」过来（连拍实测）。动画期间先藏起箭头，落定后再淡入
    holdArrow = true
    NSAnimationContext.runAnimationGroup { $0.duration = 0; arrow.animator().alphaValue = 0 }
    scheduleAutoCollapse()
    // 箭头区立刻定到最终宽度，只让左侧的推杆逐帧变窄：隐藏图标随推杆左边界向右滑到位。
    // 不能同时动画箭头区：系统改宽度时先就地缩放窗口、下一拍才重新排位，箭头会跟着漂（实测右边界偏离最多约 250 点）
    chevron.length = expandedChevronLength
    let start = min(pusher.length, fullCover(), maxItemLength())
    animatePusher(from: start, to: 0) { [weak self] in
      guard let self, self.expanded else { return }
      // 等系统那层位置动画基本落定（从展开开始约 0.5 秒）再让箭头淡入、记录锚点
      DispatchQueue.main.asyncAfter(deadline: .now() + max(0.15, 0.5 - self.animationDuration)) {
        guard self.expanded else { return }
        self.holdArrow = false
        self.revealArrow()
        self.recordAnchor()
      }
    }
  }

  func collapse() {
    guard !pinnedOpen else { return }
    pendingCollapse = false
    autoCollapse?.cancel()
    animTimer?.invalidate(); animTimer = nil; animating = false
    expanded = false
    // 收起保持瞬时：宽屏上单靠推杆盖不满空白，做收起动画会出现「先滑一段再突然消失」
    applyCollapsedLengths()
    arrow.image = leftArrow
    // 箭头区变宽时窗口先向右越出屏幕、再被系统拉回（连拍实测箭头消失约 0.4 秒），同样先藏后显
    holdArrow = true
    NSAnimationContext.runAnimationGroup { $0.duration = 0; arrow.animator().alphaValue = 0 }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
      guard !self.expanded else { return }
      self.holdArrow = false
      self.revealArrow()
    }
    scheduleVerify()
  }

  // MARK: 展开动画
  //
  // 推杆宽度从「刚好把隐藏区挤出去」逐帧降到 0，系统会把隐藏图标依次放回并随推杆左边界右移。

  /// 展开动画时长（秒），由设置里的「展开速度」决定。状态栏项位置变化本身带一层系统动画（实测约 0.6 秒才完全停稳，
  /// 前 0.2 秒移动最猛，容易误点）；本层在前段把遮挡逐步放开，让图标先缓慢露出再加速，整体停稳时间基本不变
  private var animationDuration: Double { Double(Prefs.expandSpeed.ms) / 1000 }
  private var animTimer: Timer?
  private(set) var animating = false

  /// 刚好让隐藏区全部被收走所需的遮挡宽度（再宽也没有视觉变化，只会造成动画空等）
  private func fullCover() -> CGFloat {
    guard let anchor = anchorRight, let menuRight = saneMenuRight() else { return maxItemLength() }
    return max(0, anchor - menuRight - expandedChevronLength)
  }

  /// easeOut（三次）：图标很快出现、接近落位时放缓停稳，给出缓冲，减少落位瞬间误点
  private func animatePusher(from: CGFloat, to: CGFloat, completion: @escaping () -> Void) {
    animTimer?.invalidate()
    let dur = animationDuration
    guard dur > 0, abs(to - from) > 1 else { pusher.length = to; animating = false; animFrames = 0; animMs = 0; completion(); return }
    animating = true
    let t0 = CACurrentMediaTime()
    pusher.length = from
    var frames = 1
    // 30 帧即可：系统会对每次位置变化再做一层追随动画，把帧间补平滑（连拍实测 20/30/60 帧观感无差别，60 帧 CPU 约多 50%）
    let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
      guard let self else { timer.invalidate(); return }
      let p = min(1, (CACurrentMediaTime() - t0) / dur)
      let e = 1 - pow(1 - p, 3)
      self.pusher.length = from + (to - from) * CGFloat(e)
      frames += 1
      if p >= 1 {
        timer.invalidate()
        self.animTimer = nil
        self.animating = false
        self.animFrames = frames
        self.animMs = (CACurrentMediaTime() - t0) * 1000
        completion()
      }
    }
    RunLoop.main.add(t, forMode: .common)
    animTimer = t
  }
  /// 调试用：上一次动画的帧数与实际耗时
  private(set) var animFrames = 0
  private(set) var animMs: Double = 0

  private func recordAnchor() {
    guard let w = chevron.button?.window, let sw = NSScreen.menuBarScreen?.frame.width else { return }
    let r = toAX(w.frame).maxX
    guard r > sw / 2 && r <= sw else { return }    // 只接受落在主屏右半边的合理值
    if r != anchorRight { anchorRight = r; UserDefaults.standard.set(Double(r), forKey: anchorKey) }
  }

  /// 收起后自检：后台扫一遍，箭头左侧若还残留第三方图标，就把箭头区加宽相应距离（最多两轮）。
  /// 同一布局（屏宽、应用菜单位置、箭头位置）验证通过后不再重复
  private func scheduleVerify(round: Int = 0) {
    guard AX.trusted, round < 2, let anchor = anchorRight else { return }
    let key = "\(NSScreen.menuBarScreen?.frame.width ?? 0)|\(saneMenuRight() ?? -1)|\(anchor)"
    if round == 0 && key == verifiedKey { return }
    let chevronLeft = anchor - chevron.length - 16
    axQueue.asyncAfter(deadline: .now() + 0.25) {
      let left = self.checkScanner.scan(expanded: false).filter { !$0.isSystem && $0.frame.maxX <= chevronLeft + 1 }
      DispatchQueue.main.async {
        guard !self.expanded else { return }
        if left.isEmpty { self.verifiedKey = key; return }
        let span = (left.map(\.frame.maxX).max() ?? 0) - (left.map(\.frame.minX).min() ?? 0)
        self.extraChevron += span + 12
        NSLog("MenuPerfect: 收起后残留 %d 个图标，箭头区加宽 %.0f", left.count, span + 12)
        self.chevron.length = self.collapsedChevronLength()
        self.scheduleVerify(round: round + 1)
      }
    }
  }
  /// 自检得出的额外宽度，布局变化（换前台应用、换屏）时清零重来
  private var extraChevron: CGFloat = 0

  /// 前台应用菜单右边界（AX 坐标）的缓存。跨进程 AX 调用可能要几十毫秒（前台应用忙时），
  /// 所以只在切换前台应用时到后台线程刷新，点击/收起路径上只读缓存（实测未缓存时收起偶发 43ms）
  private var menuRight: CGFloat?
  private let axQueue = DispatchQueue(label: "menuperfect.ax", qos: .userInitiated)
  private var leftArrow: NSImage?
  private var rightArrow: NSImage?

  @objc private func refreshMenuRight() {
    axQueue.async {
      let v = AX.frontAppMenuRightEdge()
      DispatchQueue.main.async {
        guard v != self.menuRight else { return }
        self.menuRight = v
        self.extraChevron = 0
        if !self.expanded { self.layoutChanged() }
      }
    }
  }

  /// 收起时箭头区的宽度：尽量铺满应用菜单和常显区之间的空白，又不能宽到被系统移除
  private func collapsedChevronLength() -> CGFloat {
    let cap = maxItemLength() - 20
    guard let anchor = anchorRight, let menuRight = saneMenuRight() else { return min(cap, 160 + extraChevron) }
    let avail = anchor - menuRight - 48        // 留出系统 « 按钮和间距
    return max(expandedChevronLength, min(avail * 0.9 + extraChevron, avail, cap))
  }

  /// 应用菜单右边界的合理性检查：缓存可能来自启动瞬间的异常读数（实测出现过把箭头区压到最小的值），
  /// 超出主屏左半边就当作没读到
  private func saneMenuRight() -> CGFloat? {
    guard let m = menuRight, let sw = NSScreen.menuBarScreen?.frame.width, m > 0, m < sw / 2 else { return nil }
    return m
  }

  /// 调试用
  var menuRightDebug: String {
    (menuRight.map { String(format: "%.0f", $0) } ?? "nil")
      + String(format: " anchor=%@ chevLen=%.0f pushLen=%.0f extra=%.0f", anchorRight.map { String(format: "%.0f", $0) } ?? "nil",
               chevron.length, pusher.length, extraChevron)
  }

  private func pusherLength() -> CGFloat { maxItemLength() }

  /// 单个状态栏项的安全最大宽度（实测上限约为屏宽一半）
  private func maxItemLength() -> CGFloat {
    let w = NSScreen.menuBarScreen?.frame.width ?? 1440
    return floor(w / 2 - 40)
  }

  @objc private func layoutChanged() {
    guard !expanded, !animating else { return }   // 动画中由动画结束时统一落定
    applyCollapsedLengths()
    scheduleVerify()
  }

  private func applyCollapsedLengths() {
    chevron.length = collapsedChevronLength()
    pusher.length = pusherLength()
  }

  // MARK: 点击

  @objc private func chevronClicked() {
    guard let e = NSApp.currentEvent else { return }
    if e.type == .rightMouseUp || e.modifierFlags.contains(.control) {
      showMenu()
    } else {
      toggle()
    }
  }

  private func showMenu() {
    let m = NSMenu()
    m.addItem(withTitle: expanded ? "收起" : "展开", action: #selector(menuToggle), keyEquivalent: "").target = self
    m.addItem(.separator())
    m.addItem(withTitle: "设置与排序…", action: #selector(menuSettings), keyEquivalent: ",").target = self
    m.addItem(.separator())
    m.addItem(withTitle: "退出 MenuPerfect", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    // 不能挂到 chevron.menu 再 performClick：系统会让菜单至少与状态栏项同宽，
    // 收起时箭头区被拉到上千点宽，菜单就横跨半个屏幕（实测）。改为在箭头图形下方按内容宽度弹出
    guard let w = chevron.button?.window else { return }
    let arrowOnScreen = w.convertToScreen(arrow.convert(arrow.bounds, to: nil))
    if let secs = menuAutoCloseForTest {
      // 验收用：菜单打开期间主线程在菜单循环里，用 common 模式的定时器到点关闭
      let t = Timer(timeInterval: secs, repeats: false) { _ in m.cancelTracking() }
      RunLoop.main.add(t, forMode: .common)
    }
    m.popUp(positioning: nil, at: NSPoint(x: arrowOnScreen.minX - 6, y: w.frame.minY - 2), in: nil)
  }

  /// 调试入口：直接弹出右键菜单并在若干秒后自动关闭
  var menuAutoCloseForTest: TimeInterval?
  func showMenuForTest(closeAfter secs: TimeInterval) {
    menuAutoCloseForTest = secs
    showMenu()
    menuAutoCloseForTest = nil
  }

  @objc private func menuToggle() { toggle() }
  @objc private func menuSettings() { onOpenSettings?() }

  /// 全局鼠标监听：只在按下/抬起时触发，空闲时零开销
  private func installMonitors() {
    // 全局监听收到的事件 window 为 nil，locationInWindow 即屏幕坐标；不能用 NSEvent.mouseLocation（那是此刻光标位置）
    downMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
      guard let self, !self.suppressMonitors else { return }
      self.globalDown(e.locationInWindow)
    }
    upMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .rightMouseUp]) { [weak self] _ in
      guard let self, !self.suppressMonitors, self.pendingCollapse else { return }
      // 等点击落定（菜单项选中发生在抬起时）再收起，避免图标在菜单还开着时跑位
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
        if self.pendingCollapse { self.collapse() }
      }
    }
  }

  private func globalDown(_ p: NSPoint) {
    let inBar = Self.isInMenuBar(p)
    if expanded {
      if inBar { scheduleAutoCollapse() } else if !pinnedOpen { pendingCollapse = true }
    } else if inBar, let screen = NSScreen.menuBarScreen, screen.frame.contains(NSPoint(x: p.x, y: p.y - 1)) {
      // 收起状态下点到应用菜单和箭头区之间的空白也展开
      guard let w = chevron.button?.window, let menuRight = saneMenuRight() else { return }
      // 系统 « 按钮紧贴在箭头区左侧，留给它自己的溢出面板，不抢
      if p.x > menuRight + 8 && p.x < w.frame.minX - 32 { expand() }
    }
  }

  static func isInMenuBar(_ p: NSPoint) -> Bool {
    for s in NSScreen.screens where p.x >= s.frame.minX && p.x <= s.frame.maxX {
      if p.y >= s.frame.maxY - s.menuBarHeight && p.y <= s.frame.maxY { return true }
    }
    return false
  }

  // MARK: 自动收起与悬停

  private func scheduleAutoCollapse() {
    autoCollapse?.cancel()
    let secs = Prefs.autoCollapseSeconds
    guard secs > 0 else { return }
    let w = DispatchWorkItem { [weak self] in self?.collapse() }
    autoCollapse = w
    DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(secs), execute: w)
  }

  /// 箭头区上挂一个系统级 tracking area（只收进入/离开两种事件，不监听全局鼠标移动）：
  /// 进入时让淡出的箭头重新出现，开了悬停展开就顺带展开；离开后重新计时淡出
  private func installTracking() {
    guard let b = chevron.button else { return }
    let h = HoverOwner(enter: { [weak self] in
      guard let self else { return }
      self.enterCount += 1
      self.mouseInside = true
      self.revealArrow()
      if Prefs.hoverToExpand && !self.expanded { self.expand() }
    }, exit: { [weak self] in
      self?.exitCount += 1
      self?.mouseInside = false
      self?.revealArrow()
    })
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: h, userInfo: nil)
    b.addTrackingArea(area)
    hoverOwner = h
  }

  /// 设置变化后调用：换箭头符号、按新秒数重新计时
  func applyPrefs() {
    let s = Prefs.arrowStyle.symbols
    leftArrow = symbol(s.collapsed)
    rightArrow = symbol(s.expanded)
    arrow.image = expanded ? rightArrow : leftArrow
    revealArrow()
  }

  // MARK: 箭头自动淡出

  private var mouseInside = false
  /// 展开动画期间暂不显示箭头
  private var holdArrow = false
  private var arrowHide: DispatchWorkItem?
  private var enterCount = 0, exitCount = 0

  /// 显示箭头，并在开启自动隐藏时安排淡出（鼠标停在箭头区内时不淡出）
  private func revealArrow() {
    arrowHide?.cancel()
    guard !holdArrow else { return }
    if arrow.alphaValue < 1 {
      NSAnimationContext.runAnimationGroup { $0.duration = 0.15; arrow.animator().alphaValue = 1 }
    }
    let secs = Prefs.arrowAutoHideSeconds
    guard secs > 0, !mouseInside else { return }
    let w = DispatchWorkItem { [weak self] in
      guard let self else { return }
      NSAnimationContext.runAnimationGroup { $0.duration = 0.5; self.arrow.animator().alphaValue = 0 }
    }
    arrowHide = w
    DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(secs), execute: w)
  }

  /// 调试用：箭头当前透明度与样式
  var arrowDebug: String {
    String(format: "anim=%d frames=%d animMs=%.0f ", animating ? 1 : 0, animFrames, animMs) + String(format: "arrowAlpha=%.2f style=%@ img=%d enter=%d exit=%d", arrow.alphaValue, Prefs.arrowStyle.rawValue, arrow.image == nil ? 0 : 1, enterCount, exitCount)
  }

  // MARK: 给排序模块用的边界信息（AX 坐标）

  /// 隐藏区右边界：推杆的左边
  var hiddenBoundaryAX: CGRect? { pusher.button?.window.map { toAX($0.frame) } }
  /// 常显区左边界：箭头的右边
  var chevronAX: CGRect? { chevron.button?.window.map { toAX($0.frame) } }

  private func symbol(_ name: String) -> NSImage? {
    let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)
    img?.isTemplate = true
    return img
  }
}

private final class HoverOwner: NSResponder {
  let onEnter: () -> Void
  let onExit: () -> Void
  init(enter: @escaping () -> Void, exit: @escaping () -> Void) { onEnter = enter; onExit = exit; super.init() }
  required init?(coder: NSCoder) { fatalError() }
  override func mouseEntered(with event: NSEvent) { onEnter() }
  override func mouseExited(with event: NSEvent) { onExit() }
}
