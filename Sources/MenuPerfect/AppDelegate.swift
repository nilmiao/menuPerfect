import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
  private var bar: BarController!
  private var scanner: MenuBarScanner!
  private var settings: SettingsWindowController!
  private var hotkey: Hotkey!
  /// 从进程创建到启动完成的毫秒数（内核记录的进程启动时间为起点）
  private var launchMs: Double = 0

  func applicationDidFinishLaunching(_ notification: Notification) {
    // 单实例：已有更早启动的同 bundle 实例就自己退出。两个实例各建一套分隔项会互相抢菜单栏空间
    // （实测：安装时与开机启动项同时拉起了两份，导致常显区图标也被系统收走）
    let me = ProcessInfo.processInfo.processIdentifier
    if NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "local.menuperfect")
        .contains(where: { $0.processIdentifier != me && $0.processIdentifier < me }) {
      NSApp.terminate(nil); return
    }
    bar = BarController()
    scanner = MenuBarScanner()
    let model = SettingsModel(bar: bar, scanner: scanner)
    settings = SettingsWindowController(model: model)
    bar.onOpenSettings = { [weak self] in self?.settings.show() }

    hotkey = Hotkey { [weak self] in self?.bar.toggle() }
    model.onHotkeyChange = { [weak self] in self?.applyHotkey() }
    applyHotkey()
    installDebugChannel()

    launchMs = Self.msSinceProcessStart()

    // 首次运行：直接打开设置，引导授权和排序
    if !UserDefaults.standard.bool(forKey: "didOnboard") {
      UserDefaults.standard.set(true, forKey: "didOnboard")
      settings.show()
    }
  }

  /// 再次双击 app 图标时打开设置
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    settings.show()
    return false
  }

  /// 本机调试/测量入口（默认关闭，见下方 debugTrigger）：build/mpctl <expand|collapse|toggle|state|scan|pin|move…>
  /// 结果写到 /tmp/menuperfect.out，供验收脚本读取
  private func installDebugChannel() {
    DistributedNotificationCenter.default().addObserver(forName: .init("local.menuperfect.cmd"), object: nil, queue: .main) { [weak self] n in
      // 默认关闭：只有 `defaults write local.menuperfect debugTrigger -bool true` 后才响应，
      // 否则本机任何进程都能发通知挪动用户的菜单栏图标。每次现读（其它进程写入后需同步）
      CFPreferencesAppSynchronize("local.menuperfect" as CFString)
      guard let self, UserDefaults.standard.bool(forKey: "debugTrigger"), let cmd = n.object as? String else { return }
      let t0 = CACurrentMediaTime()
      var extra = ""
      switch cmd {
      case "expand": self.bar.expand()
      case "collapse": self.bar.collapse()
      case "toggle": self.bar.toggle()
      case "pin": break
      case "login":
        // 开启开机启动并回报 SMAppService 状态（0 未注册 1 已启用 2 需用户批准 3 未找到）
        do { try SMAppService.mainApp.register() } catch { extra = " err=\(error.localizedDescription)" }
        extra += " login=\(SMAppService.mainApp.status.rawValue)"
      case "loginstatus": extra = " login=\(SMAppService.mainApp.status.rawValue)"
      case "state": extra = String(format: " launchMs=%.1f menuRight=%@", self.launchMs, self.bar.menuRightDebug) + " pusher=\(self.bar.hiddenBoundaryAX ?? .zero) chevron=\(self.bar.chevronAX ?? .zero) " + self.bar.arrowDebug
      case "prefs":
        // 外部 defaults write 改了偏好后，让运行中的实例重新读取并生效
        CFPreferencesAppSynchronize("local.menuperfect" as CFString)
        self.bar.applyPrefs(); self.applyHotkey()
      case "closesettings": self.settings.close()
      case "menu":
        // 弹出右键菜单 1.5 秒后自动关闭；先回报再弹，否则菜单循环期间写不出结果
        DispatchQueue.main.async { self.bar.showMenuForTest(closeAfter: 1.5) }
      case "rows":
        // 设置窗口里每行文字的屏幕位置（AX 坐标）。对自己进程发 AX 请求必须在后台线程，主线程要空出来应答
        DispatchQueue.global().async {
          let app = AXUIElementCreateApplication(getpid())
          var lines: [String] = []
          func walk(_ e: AXUIElement, _ depth: Int) {
            guard depth < 40 else { return }
            let role: String = AX.attr(e, kAXRoleAttribute) ?? ""
            if role == kAXStaticTextRole, let v: String = AX.attr(e, kAXValueAttribute), let f = AX.frame(e) {
              lines.append(String(format: "%@\t%.0f\t%.0f", v, f.midX, f.midY))
            }
            for k: AXUIElement in AX.attr(e, kAXChildrenAttribute) ?? [] { walk(k, depth + 1) }
          }
          for w: AXUIElement in AX.attr(app, kAXWindowsAttribute) ?? [] { walk(w, 0) }
          try? ("cmd=rows n=\(lines.count)\n" + lines.joined(separator: "\n") + "\n").write(toFile: "/tmp/menuperfect.out", atomically: true, encoding: .utf8)
        }
        return
      case "trust": AX.requestTrust()
      case "settings": self.settings.show()
      case "scan":
        let items = self.scanner.scan(expanded: self.bar.expanded)
        extra = " items=\(items.count)\n" + items.map { "\($0.id)\t\($0.appName)\t\($0.frame.minX)\t\($0.title)\t\($0.frame.width)" }.joined(separator: "\n")
      default:
        // move|<id>|hidden|visible|<beforeId 或 ->
        let parts = cmd.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 3, parts[0] == "len", let p = Double(parts[1]), let c = Double(parts[2]) {
          // len|推杆|箭头区：收起态下直接设宽度，扫描 « 显隐规律用；下次收起/布局变化会恢复自动计算
          self.bar.debugSetLengths(pusher: p, chevron: c)
        } else if parts.count == 4, parts[0] == "cmddrag", let x1 = Double(parts[1]), let x2 = Double(parts[2]), let y = Double(parts[3]) {
          // cmddrag|x1|x2|y：按坐标 ⌘ 拖动菜单栏图标（夹缝修正验收：把图标放进推杆和箭头之间）
          self.bar.suppressMonitors = true
          DispatchQueue.global().async {
            Arranger.cmdDrag(from: CGPoint(x: x1, y: y), to: CGPoint(x: x2, y: y))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
              self.bar.suppressMonitors = false
              try? "cmd=\(cmd) done\n".write(toFile: "/tmp/menuperfect.out", atomically: true, encoding: .utf8)
            }
          }
          return
        } else if parts.count == 5, parts[0] == "drag" {
          // drag|x1|y1|x2|y2：普通拖动（设置窗口拖放验收），等拖完和刷新后回报
          let args = Array(parts)
          DispatchQueue.global().async {
            Arranger.runHelper(args)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
              try? "cmd=\(cmd) done\n".write(toFile: "/tmp/menuperfect.out", atomically: true, encoding: .utf8)
            }
          }
          return
        } else if parts.count == 3, parts[0] == "move" || parts[0] == "key" {
          // move|x|y：真实移动光标（悬停验收）；key|keycode|flags：发按键（快捷键验收）。都经 mp-drag 子进程发出，完成后回报
          let args = Array(parts)
          DispatchQueue.global().async {
            Arranger.runHelper(args)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
              let out = String(format: "cmd=%@ expanded=%d ", cmd, self.bar.expanded ? 1 : 0) + self.bar.arrowDebug + "\n"
              try? out.write(toFile: "/tmp/menuperfect.out", atomically: true, encoding: .utf8)
            }
          }
          return
        } else if parts.count == 2, parts[0] == "pin" {
          // pin|1 锁定展开（测试期间防止用户点击把它收起），pin|0 解锁
          self.bar.pinnedOpen = parts[1] == "1"
          if self.bar.pinnedOpen { self.bar.expand() }
        } else if parts.count == 4, parts[0] == "move", let sec = Section(key: parts[2]) {
          let items = self.scanner.scan(expanded: self.bar.expanded)
          if let it = items.first(where: { $0.id == parts[1] }) {
            let ok = Arranger.move(it, to: sec, before: items.first { $0.id == parts[3] }, items: items, bar: self.bar) {
              // 拖拽在后台跑完后才回报，调用方据此再读真实位置
              let out = String(format: "cmd=%@ ms=%.1f moved\n", cmd, (CACurrentMediaTime() - t0) * 1000)
              try? out.write(toFile: "/tmp/menuperfect.out", atomically: true, encoding: .utf8)
            }
            if ok { return }
            extra = " refused"
          } else { extra = " notfound" }
        }
      }
      let ms = (CACurrentMediaTime() - t0) * 1000
      let out = String(format: "cmd=%@ ms=%.3f expanded=%d ax=%d post=%d", cmd, ms, self.bar.expanded ? 1 : 0, AX.trusted ? 1 : 0, CGPreflightPostEventAccess() ? 1 : 0) + extra + "\n"
      try? out.write(toFile: "/tmp/menuperfect.out", atomically: true, encoding: .utf8)
    }
  }

  private static func msSinceProcessStart() -> Double {
    var kp = kinfo_proc(); var size = MemoryLayout<kinfo_proc>.size
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0 else { return -1 }
    let st = kp.kp_proc.p_starttime
    let start = Double(st.tv_sec) + Double(st.tv_usec) / 1e6
    return (Date().timeIntervalSince1970 - start) * 1000
  }

  private func applyHotkey() {
    Prefs.hotkeyEnabled ? hotkey.register() : hotkey.unregister()
  }
}
