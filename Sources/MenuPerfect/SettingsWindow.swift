import AppKit
import ServiceManagement
import SwiftUI

final class SettingsModel: ObservableObject {
  @Published var hidden: [BarItem] = []
  @Published var visible: [BarItem] = []
  @Published var system: [BarItem] = []
  @Published var trusted = AX.trusted
  @Published var busy = false
  @Published var lastScanMs: Double = 0

  @Published var hover = Prefs.hoverToExpand { didSet { Prefs.hoverToExpand = hover } }
  @Published var arrowStyle = Prefs.arrowStyle { didSet { Prefs.arrowStyle = arrowStyle; bar.applyPrefs() } }
  @Published var expandSpeed = Prefs.expandSpeed { didSet { Prefs.expandSpeed = expandSpeed } }
  @Published var arrowAutoHide = Prefs.arrowAutoHideSeconds { didSet { Prefs.arrowAutoHideSeconds = arrowAutoHide; bar.applyPrefs() } }
  @Published var autoCollapse = Prefs.autoCollapseSeconds { didSet { Prefs.autoCollapseSeconds = autoCollapse } }
  @Published var hotkey = Prefs.hotkeyEnabled { didSet { Prefs.hotkeyEnabled = hotkey; onHotkeyChange?() } }
  @Published var launchAtLogin = SMAppService.mainApp.status == .enabled {
    didSet {
      do { launchAtLogin ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
      catch { loginError = error.localizedDescription }
    }
  }
  @Published var loginError: String?

  let bar: BarController
  let scanner: MenuBarScanner
  var onHotkeyChange: (() -> Void)?
  private var all: [BarItem] = []

  init(bar: BarController, scanner: MenuBarScanner) { self.bar = bar; self.scanner = scanner }

  func refresh() {
    trusted = AX.trusted
    guard trusted, let pusher = bar.hiddenBoundaryAX, let chevron = bar.chevronAX else { return }
    let t0 = CACurrentMediaTime()
    all = scanner.scan(expanded: bar.expanded)
    lastScanMs = (CACurrentMediaTime() - t0) * 1000
    hidden = all.filter { $0.frame.midX < pusher.minX && !$0.isSystem }
    visible = all.filter { $0.frame.midX > chevron.maxX && !$0.isSystem }
    system = all.filter(\.isSystem)
  }

  /// 拖拽结束：把 id 对应的图标放到 section 中 beforeID 之前（nil = 末尾）
  func drop(_ id: String, into section: Section, before beforeID: String?) {
    guard !busy, let item = all.first(where: { $0.id == id }), id != beforeID else { return }
    let target = beforeID.flatMap { b in all.first { $0.id == b } }
    busy = true
    let started = Arranger.move(item, to: section, before: target, items: all, bar: bar) {
      // 系统重新布局需要一点时间，稍等再读真实位置，界面以菜单栏实际结果为准
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
        self.refresh()
        self.busy = false
        // 长距离移动后系统偶尔要多一会儿才排定，再读一次兜底
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if !self.busy { self.refresh() } }
      }
    }
    if !started { busy = false }
  }
}

struct SettingsView: View {
  @ObservedObject var m: SettingsModel

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if !m.trusted {
        HStack {
          Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
          Text("排序需要「辅助功能」权限。收起与展开不受影响。")
          Spacer()
          Button("去授权") { AX.requestTrust() }
          Button("我已授权") { m.refresh() }
        }
        .padding(10).background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
      }

      Text("拖动图标调整顺序，或在两栏之间拖动改变归属。菜单栏会实时跟着变。")
        .font(.callout).foregroundStyle(.secondary)

      HStack(alignment: .top, spacing: 12) {
        column(.hidden, m.hidden, hint: "点菜单栏空白处才出现")
        column(.visible, m.visible, hint: "始终显示")
      }
      .frame(minHeight: 280)
      .disabled(m.busy || !m.trusted)

      if !m.system.isEmpty {
        Text("系统图标（时钟、控制中心等）由 macOS 管理，按住 ⌘ 可在菜单栏上直接拖动。")
          .font(.caption).foregroundStyle(.secondary)
      }

      Divider()

      VStack(alignment: .leading, spacing: 6) {
        Text("箭头样式").font(.headline)
        HStack(spacing: 6) {
          ForEach(ArrowStyle.allCases) { s in
            Button { m.arrowStyle = s } label: {
              VStack(spacing: 4) {
                HStack(spacing: 2) {
                  Image(systemName: s.symbols.collapsed)
                  if s.symbols.expanded != s.symbols.collapsed { Image(systemName: s.symbols.expanded).opacity(0.45) }
                }
                .font(.system(size: 13, weight: .semibold)).frame(height: 18)
                Text(s.name).font(.caption2)
              }
              .frame(width: 70, height: 46)
              .background(m.arrowStyle == s ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08),
                          in: RoundedRectangle(cornerRadius: 8))
              .overlay(RoundedRectangle(cornerRadius: 8).stroke(m.arrowStyle == s ? Color.accentColor : .clear, lineWidth: 1.5))
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }
        }
      }

      Form {
        Picker("展开速度", selection: $m.expandSpeed) {
          ForEach(ExpandSpeed.allCases) { Text($0.name).tag($0) }
        }
        .pickerStyle(.segmented)
        .frame(width: 220)
        Picker("箭头自动淡出", selection: $m.arrowAutoHide) {
          Text("一直显示").tag(0)
          ForEach([2, 5, 10], id: \.self) { Text("鼠标离开 \($0) 秒后").tag($0) }
        }
        Toggle("鼠标悬停在菜单栏空白处即展开", isOn: $m.hover)
        Picker("展开后无操作自动收起", selection: $m.autoCollapse) {
          Text("不自动收起").tag(0)
          ForEach([5, 10, 20, 60], id: \.self) { Text("\($0) 秒").tag($0) }
        }
        Toggle("全局快捷键 ⌃⌥⌘B 切换展开/收起", isOn: $m.hotkey)
        Toggle("开机自动启动", isOn: $m.launchAtLogin)
        if let e = m.loginError { Text(e).font(.caption).foregroundStyle(.red) }
      }
      .formStyle(.columns)

      HStack {
        Button("刷新") { m.refresh() }
        Spacer()
        if m.lastScanMs > 0 {
          Text(String(format: "扫描 %d 个图标，用时 %.1f ms", m.hidden.count + m.visible.count + m.system.count, m.lastScanMs))
            .font(.caption).foregroundStyle(.tertiary)
        }
      }
    }
    .padding(18)
    .frame(width: 620)
  }

  private func column(_ s: Section, _ items: [BarItem], hint: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(s.rawValue).font(.headline)
        Text(hint).font(.caption).foregroundStyle(.secondary)
        Spacer()
        Text("\(items.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
      }
      ScrollView {
        VStack(spacing: 4) {
          ForEach(items) { it in
            row(it)
              .draggable(it.id)
              .dropDestination(for: String.self) { ids, _ in
                ids.first.map { m.drop($0, into: s, before: it.id) }; return true
              }
          }
          // 列尾空白：放到该区最右
          Color.clear.frame(maxWidth: .infinity, minHeight: 60)
            .contentShape(Rectangle())
            .dropDestination(for: String.self) { ids, _ in
              ids.first.map { m.drop($0, into: s, before: nil) }; return true
            }
        }
        .padding(6)
      }
      .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
    .frame(maxWidth: .infinity)
  }

  private func row(_ it: BarItem) -> some View {
    HStack(spacing: 8) {
      if let i = it.icon { Image(nsImage: i).resizable().frame(width: 20, height: 20) }
      else { Image(systemName: "app").frame(width: 20, height: 20) }
      Text(it.displayName).lineLimit(1).truncationMode(.middle)
      Spacer()
      Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
    }
    .padding(.horizontal, 8).padding(.vertical, 6)
    .background(.background, in: RoundedRectangle(cornerRadius: 6))
  }
}

/// 窗口不在前台时，第一下按下默认只用来激活窗口，SwiftUI 收不到，拖放就拖不起来
/// （实测：设置窗口非活动时拖动 0/2 生效）。接受首次点击后，非活动状态也能直接拖
private final class FirstMouseHostingView<V: View>: NSHostingView<V> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class SettingsWindowController: NSObject, NSWindowDelegate {
  private var window: NSWindow?
  let model: SettingsModel

  init(model: SettingsModel) { self.model = model }

  func show() {
    model.bar.pinnedOpen = true
    model.bar.expand()
    if window == nil {
      let view = FirstMouseHostingView(rootView: SettingsView(m: model))
      let w = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize), styleMask: [.titled, .closable], backing: .buffered, defer: false)
      w.contentView = view
      w.title = "MenuPerfect"
      w.styleMask = [.titled, .closable]
      w.isReleasedWhenClosed = false
      w.delegate = self
      w.center()
      window = w
    }
    // 展开动画走完、图标回到菜单栏后再扫描
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.model.refresh() }   // 等展开动画（约 0.24 秒）走完
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
    // macOS 14+ 后台应用的 activate 常被拒绝，窗口会留在别的窗口下面（实测被前台应用完全挡住）；
    // orderFrontRegardless 不依赖激活，保证窗口至少显示在最上层
    window?.orderFrontRegardless()
  }

  func close() { window?.close() }

  func windowWillClose(_ notification: Notification) {
    model.bar.pinnedOpen = false
  }
}
