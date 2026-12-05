#!/bin/zsh
# 用法: scripts/sort_test.sh —— 排序验收：区内换位、跨区移动，每步核对真实位置，最后恢复原状
# 需要 MenuPerfect 在运行且已授权辅助功能；会让菜单栏图标跳动若干次。任一步失败：先把被测图标挪回原位并核对，再退出
set -u
cd "${0:a:h}/.."
# 打开调试入口，退出时（含出错）关闭
defaults write local.menuperfect debugTrigger -bool true
C=build/mpctl
order() { $C scan | tail -n +2 | cut -f1 | tr '\n' ' '; }   # 当前从左到右的 id 序列
pos() { $C scan | tail -n +2 | awk -F'\t' -v id="$1" '$1==id{print $3}'; }
chevmax() { $C state | sed -E 's/.*chevron=\(([0-9.]+), [0-9.]+, ([0-9.]+).*/\1 \2/' | awk '{print int($1+$2)}'; }

# 锁定展开，防止测试期间用户正常点击把它收起；无论成功失败退出时都解锁
$C "pin|1" >/dev/null; trap '$C "pin|0" >/dev/null; defaults delete local.menuperfect debugTrigger' EXIT; sleep 0.4
ORIG=$(order); echo "原始: $ORIG"
# 隐藏区里相邻、各自只有一个图标的应用，A 在 B 前；布局变了可用环境变量换：SORT_A=… SORT_B=… scripts/sort_test.sh
A=${SORT_A:-com.tencent.xinWeChat#r0}; B=${SORT_B:-com.google.antigravity#r0}
[[ "$ORIG" == *"$A $B"* ]] || { echo "SKIP: 前置条件不满足（$A 不在 $B 紧前方），不动菜单栏"; exit 2; }

restore() {
  echo "恢复中…"
  $C "move|$A|hidden|$B" >/dev/null; sleep 0.3
  [[ "$(order)" == "$ORIG" ]] && echo "已恢复原状" || echo "!! 未能自动恢复，当前: $(order)"
}
fail() {
  echo "FAIL $1"
  # 打印与原始顺序的差异，便于区分「真没挪对」与「读早了」
  diff <(print -l ${=ORIG}) <(print -l ${=$(order)}) | sed 's/^/    /'
  restore; exit 1
}

# 1. 区内换位：B 移到 A 之前
$C "move|$B|hidden|$A" >/dev/null; sleep 0.3
[[ "$(order)" == *"$B $A"* ]] && echo "PASS 区内换位" || fail "区内换位"

# 2. 恢复：A 移到 B 之前
$C "move|$A|hidden|$B" >/dev/null; sleep 0.3
[[ "$(order)" == "$ORIG" ]] && echo "PASS 区内换位后恢复" || fail "区内换位后恢复"

# 3. 跨区：A 移到常显区末尾，必须越过箭头右边界
$C "move|$A|visible|-" >/dev/null; sleep 0.3
xa=$(pos $A); cm=$(chevmax)
[[ -n $xa ]] && (( ${xa%.*} > cm )) && echo "PASS 跨区到常显区 (A.x=$xa > 箭头右界 $cm)" || fail "跨区: A.x=$xa 箭头右界 $cm"
$C "pin|0" >/dev/null; $C collapse >/dev/null; sleep 0.5
xa2=$(pos $A); bx=$(pos $B)
$C "pin|1" >/dev/null; sleep 0.5
[[ -n $xa2 && -z $bx ]] && echo "PASS 收起后 A 可见、B 隐藏" || fail "收起后 A=$xa2 B=$bx"

# 4. 恢复：A 移回隐藏区、B 之前。长距离移动后系统偶尔晚一点排定，最多等 1 秒并报告实际等待
$C "move|$A|hidden|$B" >/dev/null; waited=0
until [[ "$(order)" == "$ORIG" ]] || (( waited >= 10 )); do sleep 0.1; waited=$((waited+1)); done
[[ "$(order)" == "$ORIG" ]] && echo "PASS 跨区后恢复原状（额外等待 $((waited*100))ms）" || fail "跨区后恢复原状"
echo "ALL PASS"
