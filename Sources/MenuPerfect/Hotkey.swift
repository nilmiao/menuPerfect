import Carbon.HIToolbox

/// 系统级全局快捷键（Carbon RegisterEventHotKey），不需要辅助功能权限，不监听键盘
final class Hotkey {
  private var ref: EventHotKeyRef?
  private var handler: EventHandlerRef?
  private let action: () -> Void

  init(action: @escaping () -> Void) { self.action = action }

  /// 默认 ⌃⌥⌘B
  func register(keyCode: UInt32 = UInt32(kVK_ANSI_B), modifiers: UInt32 = UInt32(controlKey | optionKey | cmdKey)) {
    unregister()
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let me = Unmanaged.passUnretained(self).toOpaque()
    InstallEventHandler(GetApplicationEventTarget(), { _, _, ctx in
      guard let ctx else { return noErr }
      let hk = Unmanaged<Hotkey>.fromOpaque(ctx).takeUnretainedValue()
      DispatchQueue.main.async { hk.action() }
      return noErr
    }, 1, &spec, me, &handler)
    let id = EventHotKeyID(signature: OSType(0x4D504654), id: 1) // 'MPFT'
    RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &ref)
  }

  func unregister() {
    if let r = ref { UnregisterEventHotKey(r); ref = nil }
    if let h = handler { RemoveEventHandler(h); handler = nil }
  }
}
