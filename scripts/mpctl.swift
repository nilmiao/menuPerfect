// 用法: swift scripts/mpctl.swift <expand|collapse|toggle|scan>  —— 给运行中的 MenuPerfect 发命令并打印结果
import Foundation
let cmd = CommandLine.arguments.dropFirst().first ?? "toggle"
try? FileManager.default.removeItem(atPath: "/tmp/menuperfect.out")
DistributedNotificationCenter.default().postNotificationName(.init("local.menuperfect.cmd"), object: cmd, userInfo: nil, deliverImmediately: true)
for _ in 0..<100 {  // 最多等 5 秒（长距离排序拖拽约 1~2 秒）
  if let s = try? String(contentsOfFile: "/tmp/menuperfect.out", encoding: .utf8) { print(s, terminator: ""); exit(0) }
  usleep(50_000)
}
print("no response (MenuPerfect 未运行?)"); exit(1)
