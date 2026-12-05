import AppKit

// 入口：菜单栏常驻、无 Dock 图标（LSUIElement 由 Info.plist 指定）
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
