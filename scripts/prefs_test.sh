#!/bin/zsh
# 用法: scripts/prefs_test.sh —— 设置项验收：箭头样式、箭头淡出、悬停展开、自动收起、全局快捷键
# 每项先跑「功能关闭」的对照（必须看不到效果，证明断言能报红），再跑「功能打开」（必须看到效果）。
# 副作用：会移动光标到菜单栏箭头处若干次、菜单栏展开收起，约 40 秒；结束时恢复原偏好并收起。
# 前置：MenuPerfect 正在运行（/Applications 版或 build 版均可）、已授权辅助功能；build/mpctl 已编译。
set -u
cd "${0:a:h}/.."
D=local.menuperfect
C=build/mpctl
[[ -x $C ]] || swiftc -O scripts/mpctl.swift -o $C
defaults write $D debugTrigger -bool true

# 保存原偏好，退出时恢复
KEYS=(arrowStyle arrowAutoHideSeconds hoverToExpand autoCollapseSeconds hotkeyEnabled expandSpeed)
typeset -A SAVED
for k in $KEYS; do SAVED[$k]=$(defaults read $D $k 2>/dev/null || echo "__none__"); done
cleanup() {
  for k in $KEYS; do
    v=${SAVED[$k]}
    if [[ $v == __none__ ]]; then defaults delete $D $k 2>/dev/null
    elif [[ $k == arrowStyle || $k == expandSpeed ]]; then defaults write $D $k -string "$v"
    elif [[ $k == hoverToExpand || $k == hotkeyEnabled ]]; then defaults write $D $k -bool $([[ $v == 1 ]] && echo true || echo false)  # read 出来是 0/1，-bool 只认 true/false
    else defaults write $D $k -int $v; fi
  done
  $C prefs >/dev/null; $C collapse >/dev/null
  defaults delete $D debugTrigger
}
trap cleanup EXIT

FAILS=0
ok()  { echo "PASS $1"; }
bad() { echo "FAIL $1"; FAILS=$((FAILS+1)); }
field() { print -r -- "$1" | grep -oE "$2=[^ ]+" | head -1 | cut -d= -f2; }
state() { $C state; }
setp() { defaults write $D $1 $2 $3; $C prefs >/dev/null; }

# 箭头区中心（AX 坐标）和远离菜单栏的一点
chev() { state | sed -E 's/.*chevron=\(([0-9.]+), ([0-9.]+), ([0-9.]+), ([0-9.]+)\).*/\1 \3/'; }
away() { $C "move|1200|700" >/dev/null; }
# 对准箭头图形中心：状态栏项窗口左右各有约 8 点边距不属于按钮，落在边距上收不到进入事件（实测右边界内 8 点处 0/10）
onArrow() { local r=($(chev)); $C "move|$(( ${r[1]%.*} + ${r[2]%.*} - 20 ))|12" >/dev/null; }

# 统一起点：全部关闭
setp hoverToExpand -bool false; setp autoCollapseSeconds -int 0; setp arrowAutoHideSeconds -int 0; setp hotkeyEnabled -bool true
away

# 1. 箭头样式：每种样式的符号都能加载（img=0 表示 SF Symbol 名字写错）
for s in chevron bold triangle dot bar eye sparkle; do
  setp arrowStyle -string $s
  for c in collapse expand; do
    st=$($C $c >/dev/null; state)
    [[ $(field "$st" style) == $s && $(field "$st" img) == 1 ]] || bad "样式 $s/$c 符号未加载: $st"
  done
done
setp arrowStyle -string bogus; st=$(state)
[[ $(field "$st" style) == chevron ]] && ok "箭头样式 7 种均可加载，非法值回落默认" || bad "非法样式未回落: $st"
setp arrowStyle -string chevron

# 2. 箭头淡出：对照（0 秒=一直显示）→ 开启 1 秒 → 光标移入重新出现
$C collapse >/dev/null; away; sleep 2
[[ $(field "$(state)" arrowAlpha) == 1.00 ]] && ok "对照：淡出关闭时箭头保持显示" || bad "淡出关闭时箭头却消失了"
setp arrowAutoHideSeconds -int 1; away; sleep 2.2
[[ $(field "$(state)" arrowAlpha) == 0.00 ]] && ok "开启 1 秒淡出后箭头消失" || bad "箭头未淡出: $(state)"
onArrow; sleep 0.3
[[ $(field "$(state)" arrowAlpha) == 1.00 ]] && ok "光标移到箭头处箭头重新出现" || bad "光标移入后箭头未出现: $(state)"
away; setp arrowAutoHideSeconds -int 0

# 3. 悬停展开：对照（关）→ 开
$C collapse >/dev/null; away; onArrow; sleep 0.3
[[ $(field "$(state)" expanded) == 0 ]] && ok "对照：悬停展开关闭时不展开" || bad "悬停展开关闭时却展开了"
$C collapse >/dev/null; away; setp hoverToExpand -bool true; onArrow; sleep 0.3
[[ $(field "$(state)" expanded) == 1 ]] && ok "开启悬停展开后移到箭头处即展开" || bad "悬停未展开: $(state)"
away; setp hoverToExpand -bool false

# 4. 无操作自动收起：对照（0）→ 2 秒
$C expand >/dev/null; sleep 3
[[ $(field "$(state)" expanded) == 1 ]] && ok "对照：自动收起关闭时保持展开" || bad "自动收起关闭时却收起了"
setp autoCollapseSeconds -int 2; $C expand >/dev/null; sleep 1
e1=$(field "$(state)" expanded); sleep 2
e2=$(field "$(state)" expanded)
[[ $e1 == 1 && $e2 == 0 ]] && ok "自动收起 2 秒：1 秒时仍展开，3 秒时已收起" || bad "自动收起不符: 1s=$e1 3s=$e2"
setp autoCollapseSeconds -int 0

# 5. 全局快捷键 ⌃⌥⌘B（keycode 11，flags = ctrl|alt|cmd = 0x1C0000）：对照（关）→ 开
$C collapse >/dev/null; setp hotkeyEnabled -bool false
$C "key|11|1835008" >/dev/null; sleep 0.2
[[ $(field "$(state)" expanded) == 0 ]] && ok "对照：快捷键关闭时按下无反应" || bad "快捷键关闭时却切换了"
setp hotkeyEnabled -bool true
$C "key|11|1835008" >/dev/null; sleep 0.2; e1=$(field "$(state)" expanded)
$C "key|11|1835008" >/dev/null; sleep 0.2; e2=$(field "$(state)" expanded)
[[ $e1 == 1 && $e2 == 0 ]] && ok "快捷键按一次展开、再按一次收起" || bad "快捷键不符: 第一次=$e1 第二次=$e2"

# 6. 展开速度三档：动画实际时长接近档位值（快档无动画），停稳后推杆归零、箭头区 22 点、箭头重新显示
for sp in ${=${SPEED_CASES:-fast:0 medium:250 slow:400}}; do  # SPEED_CASES 仅供自检时注入错误期望
  name=${sp%%:*}; ms=${sp##*:}
  setp expandSpeed -string $name
  $C collapse >/dev/null; sleep 0.6; $C expand >/dev/null; sleep 0.9
  st=$(state)
  a=$(field "$st" animMs); pl=$(field "$st" pushLen); cl=$(field "$st" chevLen); al=$(field "$st" arrowAlpha)
  okdur=1; if (( ms == 0 )); then (( a == 0 )) || okdur=0; else (( a >= ms - 20 && a <= ms + 60 )) || okdur=0; fi
  [[ $okdur == 1 && $pl == 0 && $cl == 22 && $al == 1.00 ]] && ok "展开速度 $name：动画 ${a}ms，停稳后推杆 0、箭头区 22、箭头显示" \
    || bad "展开速度 $name 不符: animMs=$a pushLen=$pl chevLen=$cl arrowAlpha=$al"
done

echo
(( FAILS == 0 )) && echo "ALL PASS" || { echo "$FAILS 项失败"; exit 1; }
