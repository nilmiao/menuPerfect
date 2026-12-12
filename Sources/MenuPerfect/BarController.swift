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
  /// 锚点按屏幕尺寸分别保存，存的是「距该屏右边缘的点数」，屏幕排列变了也不失效
  private var anchorKey: String {
    let f = barScreen?.frame ?? .zero
    return "anchorInset.\(Int(f.width))x\(Int(f.height))"
  }
  /// 上次计算布局时用的屏幕，用来判断状态栏项是否换了屏
  private var lastScreenID: String?
  private let arrow = NSImageView()
  private var hoverOwner: HoverOwner?

  private(set) var expanded = true
  /// 每次展开/收起加一；延迟任务据此判断状态是否已经变过，变过就作废
  private var gen = 0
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
    // 屏幕增减、分辨率或主屏变化；开启「显示器具有单独空间」时状态栏项还会跟着活跃屏换窗口所在屏
    NotificationCenter.default.addObserver(self, selector: #selector(screenParamsChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    if let w = chevron.button?.window {
      NotificationCenter.default.addObserver(self, selector: #selector(screenMaybeChanged), name: NSWindow.didChangeScreenNotification, object: w)
    }
    wsnc.addObserver(self, selector: #selector(screenMaybeChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)

    installMonitors()
    installTracking()
    applyPrefs()
    // 先用上次保存的箭头右边界（按屏幕尺寸区分），再等展开态布局完成后重新记录，然后收起。
    // 启动瞬间窗口尚未布局，立刻读会读不到（实测 anchor=nil，首次收起只有 160 点宽）
    barScreenID = resolveBarScreenID()
    loadAnchor()
    loadNotchTrim()
    lastScreenID = screenID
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
    gen += 1
    let g = gen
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
      guard let self, self.gen == g else { return }
      // 等系统那层位置动画基本落定（从展开开始约 0.5 秒）再让箭头淡入、记录锚点
      DispatchQueue.main.asyncAfter(deadline: .now() + max(0.15, 0.5 - self.animationDuration)) {
        guard self.gen == g else { return }
        self.holdArrow = false
        self.revealArrow()
        self.recordAnchor()
        // 再等系统追随动画完全停稳（约 0.6 秒）再扫夹缝，免得读到过渡位置
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
          // 期间又收起/展开过就作废：连续快速切换时不能把扫描堆起来（实测 1000 次切换后空闲期 CPU 涨到 10 秒/分钟）
          guard self.gen == g else { return }
          self.repairGap {
            guard self.collapseAfterRepair else { return }
            self.collapseAfterRepair = false
            if self.expanded { self.collapse() }
          }
        }
      }
    }
  }

  func collapse() {
    guard !pinnedOpen else { return }
    pendingCollapse = false
    autoCollapse?.cancel()
    animTimer?.invalidate(); animTimer = nil; animating = false
    expanded = false
    gen += 1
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
    scheduleNotchFit()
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
    guard let anchor = anchorRight, let left = itemsLeftBound() else { return maxItemLength() }
    return max(0, anchor - left - expandedChevronLength)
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
    guard let w = chevron.button?.window, let s = barAX else { return }
    let r = toAX(w.frame).maxX
    guard r > s.midX && r <= s.maxX else { return }    // 只接受落在所在屏右半边的合理值
    let d = UserDefaults.standard
    if r != anchorRight || d.object(forKey: anchorKey) == nil {
      anchorRight = r
      d.set(Double(s.maxX - r), forKey: anchorKey)
      d.removeObject(forKey: "anchorRight.\(Int(s.width))")   // 旧格式，迁移后删掉
    }
  }

  private func loadAnchor() {
    guard let s = barAX else { anchorRight = nil; return }
    let d = UserDefaults.standard
    if let inset = d.object(forKey: anchorKey) as? Double {
      anchorRight = s.maxX - inset
    } else if barScreen?.isPrimary == true, let old = d.object(forKey: "anchorRight.\(Int(s.width))") as? Double {
      anchorRight = old                                 // 旧版本按屏宽存的绝对值（只在主屏原点为 0 时成立）
    } else {
      anchorRight = nil
    }
  }

  // MARK: 多屏
  //
  // 「显示器具有单独空间」关闭时只有主屏有菜单栏；开启时每块屏都有，状态栏项窗口跟着活跃的那块屏走。
  // 宽度上限、锚点、点击空白展开的范围都按状态栏项当前所在的屏计算

  /// 状态栏项所在屏的显示器编号。只在启动和换屏通知落定后解析（resolveBarScreenID），切换过程中一律用存下的值：
  /// 收起瞬间箭头区先按旧左边界原地变宽，窗口会越出到右侧那块屏，这时读 window.screen 会拿到别的屏
  /// （实测在右侧 1920 宽副屏上把推杆算成 920，推杆没被挤走而是被系统压窄，隐藏区末尾两个图标露出来）
  private var barScreenID = 0
  /// 状态栏项所在的屏
  var barScreen: NSScreen? { NSScreen.screens.first { $0.displayID == barScreenID } ?? NSScreen.primary }
  /// barScreen 的 AX 坐标范围
  private var barAX: CGRect? { barScreen.map { toAX($0.frame) } }
  private var screenID: String {
    guard let s = barScreen else { return "-" }
    return "\(s.displayID)|\(s.frame)"
  }

  /// 按箭头区窗口的左边界判断所在屏：变宽、变窄都以旧左边界为基准，过渡期间左边界始终留在正确的屏上
  private func resolveBarScreenID() -> Int {
    guard NSScreen.screensHaveSeparateSpaces, let f = chevron.button?.window?.frame, f.width > 0 else {
      return NSScreen.primary?.displayID ?? 0
    }
    let p = NSPoint(x: f.minX + 1, y: f.midY)
    return (NSScreen.screens.first { $0.frame.contains(p) } ?? NSScreen.primary)?.displayID ?? 0
  }

  /// 屏幕增减、分辨率、主屏变化：一定重算布局
  @objc private func screenParamsChanged() { checkScreen(forceLayout: true) }

  /// 状态栏项可能换了屏（只在开启单独空间时有意义）。收起瞬间箭头区窗口会短暂越出屏幕右边、被判到右侧那块屏，
  /// 也会发这个通知；所以屏幕编号没变就什么都不做。不能顺手重算布局：重设宽度又让窗口挪动、再发通知，
  /// 形成自激（实测切换 20 次收到 40 次通知，停手后还在增加，300 次切换后空闲期 CPU 持续约 60 秒）
  @objc private func screenMaybeChanged() {
    guard NSScreen.screensHaveSeparateSpaces else { return }
    checkScreen(forceLayout: false)
  }

  private var screenCheckPending = false
  private func checkScreen(forceLayout: Bool) {
    screenEvents += 1
    if forceLayout { screenForceLayout = true }
    guard !screenCheckPending else { return }        // 合并 0.8 秒内的多次通知
    screenCheckPending = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
      self.screenCheckPending = false
      let force = self.screenForceLayout
      self.screenForceLayout = false
      self.barScreenID = self.resolveBarScreenID()
      let id = self.screenID
      guard id != self.lastScreenID else { if force { self.layoutChanged() }; return }
      NSLog("MenuPerfect: 状态栏所在屏变化 %@ -> %@", self.lastScreenID ?? "-", id)
      self.lastScreenID = id
      self.loadAnchor()
      self.loadNotchTrim()
      self.extraChevron = 0
      self.refreshMenuRight()
      if self.anchorRight == nil {
        // 这块屏第一次用：箭头右边界在收起后也是稳定的（只是过渡期间不可信），落定后直接读
        self.recordAnchor()
      }
      self.layoutChanged()
    }
  }

  /// 收起后自检：后台扫一遍，箭头左侧若还残留第三方图标：
  /// - 箭头区还能再宽，就加宽相应距离（最多两轮）；
  /// - 已到单项上限仍有残留，多半是图标夹在推杆和箭头之间（见 repairGap），展开一次把它们挪到推杆左侧再收起。
  /// 每次收起都查：用户随时可能 ⌘ 拖动或新开应用，把图标放进夹缝（实测同一布局只验一次会漏掉这种情况）。
  /// 收起后 0.25 秒内又展开就作废，连续快速切换不会堆积扫描
  private func scheduleVerify(round: Int = 0) {
    guard AX.trusted, round < 3, let anchor = anchorRight, let s = barAX else { return }
    let key = "\(screenID)|\(saneMenuRight() ?? -1)|\(anchor)"
    let chevronLeft = anchor - chevron.length - 16
    let g = gen
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
      guard self.gen == g else { return }
      self.axQueue.async {
      let left = self.checkScanner.scan(expanded: false).filter {
        !$0.isSystem && $0.frame.minX >= s.minX && $0.frame.maxX <= chevronLeft + 1
      }
      DispatchQueue.main.async {
        guard self.gen == g else { return }
        if left.isEmpty { self.repairTriedKey = nil; return }
        let span = (left.map(\.frame.maxX).max() ?? 0) - (left.map(\.frame.minX).min() ?? 0)
        let before = self.chevron.length
        self.extraChevron += span + 12
        let after = self.collapsedChevronLength()
        if after > before + 1 && round < 2 {
          NSLog("MenuPerfect: 收起后残留 %d 个图标，箭头区加宽 %.0f", left.count, after - before)
          self.chevron.length = after
          self.scheduleVerify(round: round + 1)
        } else if self.repairTriedKey != key, self.canRearrange {
          NSLog("MenuPerfect: 收起后残留 %d 个图标且箭头区已到上限，展开修正夹缝", left.count)
          self.repairTriedKey = key; self.repairRuns += 1
          self.collapseAfterRepair = true
          self.expand()
        }
      }
      }
    }
  }
  /// 同一布局连续漏出时只自动修正一次，修不好也不反复展开收起；某次收起检查干净后清空，下次漏出再给一次机会
  private var repairTriedKey: String?
  private var collapseAfterRepair = false

  // MARK: 夹缝修正
  //
  // 推杆展开时宽度为 0、看不见，用户 ⌘ 拖动或新启动的应用可能把图标放进推杆和箭头之间。
  // 收起时系统只把推杆及其左侧的图标收进 «，夹缝里的图标会留在箭头左边；箭头区又受单项宽度上限约束，
  // 宽屏上挡不住剩余空白（3840 点屏实测：推杆从 0 扫到 1880 都无效，把夹缝图标挪到推杆左侧后漏出数 2 → 0）。
  // 修正方式和排序一样：合成 ⌘ 拖拽把它们挪到推杆左侧（即隐藏区末尾），需要辅助功能和发送事件权限

  private var canRearrange: Bool { AX.trusted && CGPreflightPostEventAccess() }
  private var repairing = false
  /// 调试用：收起自检触发的修正次数、实际挪走的图标数
  private var repairRuns = 0, repairMoves = 0
  private var screenEvents = 0
  private var screenForceLayout = false

  /// 展开落定后调用：夹缝里有图标就逐个挪走，全部处理完调用 completion
  private func repairGap(round: Int = 0, completion: @escaping () -> Void) {
    if round == 0 && repairing { completion(); return }   // 上一轮还在挪，交给它
    guard expanded, !animating, !pinnedOpen, round < 6, canRearrange,
          NSEvent.pressedMouseButtons == 0 else { repairing = false; completion(); return }
    repairing = true
    let g = gen
    axQueue.async {
      let items = self.checkScanner.scan(expanded: true)
      DispatchQueue.main.async {
        guard self.gen == g, self.expanded, let p = self.hiddenBoundaryAX, let c = self.chevronAX else {
          self.repairing = false; completion(); return
        }
        // 推杆、箭头窗口两侧各有约 8 点边距；以推杆中线和箭头按钮左边为界。
        // 系统图标也要挪：夹缝里的系统图标收起时放不下会被收进 «，系统随即亮出 « 按钮
        // （MacBook Pro 刘海屏对照实测：夹缝里有一个控制中心图标时收起 5/5 出现 «，挪走后 0/5）
        let gap = items.filter { $0.frame.midX > p.midX && $0.frame.midX < c.minX + 8 }
          .sorted { $0.frame.minX < $1.frame.minX }
        guard let first = gap.first else { self.repairing = false; completion(); return }
        NSLog("MenuPerfect: 推杆和箭头之间夹着 %d 个图标（%@），挪到隐藏区末尾", gap.count, first.appName)
        self.repairMoves += 1
        let started = Arranger.move(first, to: .hidden, before: nil, items: items, bar: self, allowSystem: true) {
          // 等系统重排落定再扫下一个
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.repairGap(round: round + 1, completion: completion) }
        }
        if !started { self.repairing = false; completion() }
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

  @objc private func refreshMenuRight() { refreshMenuRightAttempt(0) }

  private func refreshMenuRightAttempt(_ attempt: Int) {
    // 前台是自己（设置窗口）：MenuPerfect 没有应用菜单，菜单栏左侧只有苹果菜单
    let selfFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
    let selfRight = (barAX?.minX ?? 0) + 120
    axQueue.async {
      let v = selfFront ? selfRight : AX.frontAppMenuRightEdge()
      DispatchQueue.main.async {
        // 读不到（前台应用忙，AX 超时）时不覆盖旧值，稍后重读：实测覆盖成空值后箭头区退回 160 点兜底宽度，
        // 隐藏区挤不干净，系统还会冒出 « 按钮
        if v == nil && AX.trusted {
          if attempt < 3 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.refreshMenuRightAttempt(attempt + 1) }
          }
          return
        }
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
    guard let anchor = anchorRight, let left = itemsLeftBound() else { return min(cap, 160 + extraChevron) }
    let avail = anchor - left - 48             // 留出系统 « 按钮和间距
    // 应用菜单宽度会随前台应用变化，留 10% 余量；刘海位置固定，以刘海为界时直接铺满，
    // 否则刘海和箭头之间剩的空隙（MacBook Pro 实测约 80 点）还能露出一个隐藏图标
    let byNotch = notchRightAX().map { $0 >= left - 0.5 } ?? false
    let want = byNotch ? avail - notchTrim : avail * 0.9 + extraChevron
    return max(expandedChevronLength, min(want, avail, cap))
  }

  /// 状态栏项能摆放的区域的左边界（AX x）：应用菜单右边，和刘海右边（有刘海的屏），取更靠右的那个。
  /// 有刘海时状态栏项只能放在刘海右侧，箭头区若按「应用菜单 → 箭头」整段算宽度，会宽过刘海右侧的空间，
  /// 系统放不下就把它整个藏起来，箭头消失、隐藏区再也展开不了（MacBook Pro 16 寸实测：刘海 918~1138，
  /// 箭头右边界 1676，刘海右侧只有约 538 点，按旧算法箭头区要 900 多点）
  private func itemsLeftBound() -> CGFloat? {
    [saneMenuRight(), notchRightAX()].compactMap { $0 }.max()
  }
  /// 刘海右边界（AX x），没有刘海返回 nil
  private func notchRightAX() -> CGFloat? { barScreen?.auxiliaryTopRightArea.map { toAX($0).minX } }

  /// 以刘海为界时箭头区要让出的额外宽度：刘海右侧除了箭头区还要容纳系统 « 按钮，所需余地因机型而异，
  /// 实测铺满时箭头区会被系统挪到刘海左边（MacBook Pro 16 寸：留 32 点不够、留 81 点够但可能多露一个图标）。
  /// 所以先按铺满设，收起落定后看箭头区窗口有没有被挤到刘海左边，被挤就缩 12 点再查，结果按屏幕尺寸记住。
  /// 只读自己窗口的位置，不需要辅助功能授权
  private var notchTrim: CGFloat = 0
  private var notchTrimKey: String {
    let f = barScreen?.frame ?? .zero
    return "notchTrim.\(Int(f.width))x\(Int(f.height))"
  }
  private func loadNotchTrim() { notchTrim = CGFloat(UserDefaults.standard.double(forKey: notchTrimKey)) }

  private func scheduleNotchFit(round: Int = 0) {
    guard round < 12, let notch = notchRightAX(), let left = itemsLeftBound(), notch >= left - 0.5 else { return }
    let g = gen
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {   // 等系统位置动画落定
      guard self.gen == g, !self.expanded, let c = self.chevronAX else { return }
      guard c.minX < notch - 1 else { return }                  // 箭头区在刘海右侧，合适
      self.notchTrim += 12
      UserDefaults.standard.set(Double(self.notchTrim), forKey: self.notchTrimKey)
      NSLog("MenuPerfect: 箭头区被挤到刘海左侧，让出 %.0f 点重试", self.notchTrim)
      self.chevron.length = self.collapsedChevronLength()
      self.scheduleNotchFit(round: round + 1)
    }
  }

  /// 应用菜单右边界的合理性检查：缓存可能来自启动瞬间的异常读数（实测出现过把箭头区压到最小的值），
  /// 不在状态栏所在屏的左半边就当作没读到（开启单独空间时，前台应用的菜单也可能在别的屏上）
  private func saneMenuRight() -> CGFloat? {
    guard let m = menuRight, let s = barAX, m > s.minX, m < s.midX else { return nil }
    return m
  }

  /// 调试用
  var menuRightDebug: String {
    (menuRight.map { String(format: "%.0f", $0) } ?? "nil")
      + String(format: " anchor=%@ chevLen=%.0f pushLen=%.0f extra=%.0f repairRuns=%d repairMoves=%d screenEvents=%d", anchorRight.map { String(format: "%.0f", $0) } ?? "nil",
               chevron.length, pusher.length, extraChevron, repairRuns, repairMoves, screenEvents)
      + String(format: " notchTrim=%.0f", notchTrim) + " left=\(itemsLeftBound().map { String(format: "%.0f", $0) } ?? "nil") notch=\(barScreen?.auxiliaryTopRightArea.map { String(format: "%.0f", toAX($0).minX) } ?? "none")"
      + " separate=\(NSScreen.screensHaveSeparateSpaces) barScreen=\(barScreen?.frame ?? .zero) winScreen=\(chevron.button?.window?.screen?.frame ?? .zero)"
  }

  private func pusherLength() -> CGFloat { maxItemLength() }

  /// 临时调试：收起态下直接设定推杆和箭头区宽度（« 显隐扫描用）
  func debugSetLengths(pusher p: CGFloat, chevron c: CGFloat) { gen += 1; pusher.length = p; chevron.length = c }

  /// 单个状态栏项的安全最大宽度（实测上限约为所在屏宽的一半）
  private func maxItemLength() -> CGFloat {
    let w = barScreen?.frame.width ?? 1440
    return floor(w / 2 - 40)
  }

  @objc private func layoutChanged() {
    guard !expanded, !animating else { return }   // 动画中由动画结束时统一落定
    applyCollapsedLengths()
    scheduleVerify()
    scheduleNotchFit()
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
    } else if inBar, let screen = barScreen, screen.frame.contains(NSPoint(x: p.x, y: p.y - 1)) {
      // 收起状态下点到应用菜单和箭头区之间的空白也展开
      guard let w = chevron.button?.window, let menuRight = saneMenuRight() else { return }
      // 系统 « 按钮紧贴在箭头区左侧，留给它自己的溢出面板，不抢
      if p.x > menuRight + 8 && p.x < w.frame.minX - 32 { expand() }
    }
  }

  static func isInMenuBar(_ p: NSPoint) -> Bool {
    // 没有菜单栏的副屏（单独空间关闭时）顶部不算菜单栏，点那里照常收起
    for s in NSScreen.screens where s.hasMenuBar && p.x >= s.frame.minX && p.x <= s.frame.maxX {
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
