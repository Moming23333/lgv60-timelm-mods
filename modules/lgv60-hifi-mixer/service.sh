#!/system/bin/sh
# LGV60 HiFi Mixer 守护进程 v3.5
#
# 功能与 v3.4 完全一致：
#   1. 只在插上有线耳机时启用，拔掉立刻恢复系统默认 48kHz（外放不额外耗电）
#   2. RATE=auto 时，采样率跟随当前播放曲目，不再固定一档
#   3. 低于 MINRATE 的曲目一律抬到 MINRATE（默认 48000）
#   4. SWITCH=fast 采样率一变就切；SWITCH=nice 等播放停下再切
#
# v3.5 只改“什么时候去看”，不改“看到之后怎么做”：
#   a) 耳机插拔改读 /sys/class/switch/h2w/state（一次 read，微秒级），
#      不再每 2 秒跑 dumpsys media.audio_policy（~130ms 且要拿 AudioPolicy 全局锁）。
#      开机做一次 sysfs/dumpsys 交叉校验；之后每 90 秒抽查一次，任一次不一致就永久回到
#      dumpsys 模式 —— 保证任何机型的检测行为都不比 v3.4 差。
#   b) 只有“确实在播放”（pcm0p state: RUNNING）才探测音轨采样率。
#      没在播放时 dumpsys media.audio_flinger 本来就问不出东西，跳过它等于白赚。
#   c) 轮询间隔按状态分档：播放中 POLL(2s) / 插着耳机没播放 POLL_HP(6s) /
#      没插耳机 POLL_IDLE(15s)。待机时每 15 秒只有一个 sysfs read。
#   d) 重启 audioserver 之前先判通话（mCallState / audio mode），通话中一律不重启。
#   e) 重启后 6 秒内不做“拔耳机”判定 —— 音频服务刚起来设备列表还没枚举，
#      误判成拔出会连着再重启一次，这是 v3.4 最容易连锁卡顿的地方。
#   f) 单实例保护不再按 PID 文件盲杀，改为校验 cmdline；卸载走完整 umount。

MODDIR=${0%/*}
CONF=/data/adb/hifi.conf
STATE=/data/adb/hifi.state
TARGET=/vendor/etc/audio_policy_configuration.xml
LOG=/data/adb/hifi.log
LOCK=/data/adb/hifi.pid
STATUS=/proc/asound/card0/pcm0p/sub0/status

TO=""
command -v timeout >/dev/null 2>&1 && TO="timeout -s KILL 6"

log() { echo "[$(date '+%m-%d %H:%M:%S')] $*" >>"$LOG"; }

rotate_log() {
  [ -f "$LOG" ] || return 0
  if [ "$(wc -c <"$LOG" 2>/dev/null || echo 0)" -gt 65536 ]; then
    tail -c 32768 "$LOG" >"$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG"
  fi
}

# ---------------------------------------------------------------------------
# 耳机检测
#   hs_sysfs 返回 0=有 / 1=无 / 2=节点不可用
#   headset_on 按 HS_SRC 走 sysfs 或 dumpsys
# ---------------------------------------------------------------------------
HS_NODE=""
HS_SRC="dumpsys"

hs_sysfs() {
  [ -n "$HS_NODE" ] || return 2
  v=$(cat "$HS_NODE" 2>/dev/null) || return 2
  case "$v" in ''|*[!0-9]*) return 2 ;; esac
  # bit0 = 耳机输出存在（1=耳机 2=仅麦克风 3=带麦耳麦）
  [ $((v & 1)) -ne 0 ]
}

hs_dumpsys() {
  dumpsys media.audio_policy 2>/dev/null \
    | sed -n '/Available output devices/,/Available input devices/p' \
    | grep -qE 'AUDIO_DEVICE_OUT_WIRED_(HEADSET|HEADPHONE)'
}

headset_on() {
  if [ "$HS_SRC" = "sysfs" ]; then hs_sysfs; else hs_dumpsys; fi
}

# 探测当前媒体音轨，输出 "<采样率> <所在线程>"
track_probe() {
  dumpsys media.audio_flinger 2>/dev/null | awk '
    BEGIN { deep = ""; prim = ""; unk = "" }
    /^Output thread/ { cls = "" }
    /^  AudioStreamOut:/ {
      if ($0 ~ /DEEP_BUFFER/) cls = "deep"
      else if ($0 ~ /PRIMARY/) cls = "primary"
      else cls = ""
    }
    /^ +[0-9]+ +(yes|no) +[0-9]+\// {
      r = ""
      for (i = 1; i <= NF; i++) {
        if ($i ~ /^(8000|16000|22050|24000|32000|44100|48000|64000|88200|96000|128000|176400|192000|352800|384000)$/) { r = $i; break }
      }
      if (r != "") {
        if (cls == "deep" && deep == "") deep = r
        else if (cls == "primary" && prim == "") prim = r
        else if (cls == "" && unk == "") unk = r
      }
    }
    END {
      if (deep != "") print deep, "deep"
      else if (prim != "") print prim, "primary"
      else if (unk != "") print unk, "unknown"
    }'
}

map_rate() {
  case "$1" in
    48000|88200|96000|176400|192000|352800|384000) echo "$1" ;;
    64000) echo 96000 ;;
    128000) echo 192000 ;;
    44100) echo "$minr" ;;
    *) echo "$minr" ;;
  esac
}

busy() { grep -q '^state: RUNNING' "$STATUS" 2>/dev/null; }
mounted() { mount 2>/dev/null | grep -q " on $TARGET "; }

# 可能叠加过多层 bind，逐层卸干净
umount_target() {
  n=0
  while mount 2>/dev/null | grep -q " on $TARGET "; do
    umount "$TARGET" 2>/dev/null || break
    n=$((n + 1))
    [ "$n" -ge 4 ] && break
  done
}

apply_profile() {
  src="$MODDIR/files/profiles/$1_$FORMAT.xml"
  [ -f "$src" ] || { log "missing profile $1/$FORMAT"; return 1; }
  chcon u:object_r:vendor_configs_file:s0 "$src" 2>/dev/null
  umount_target
  mount --bind "$src" "$TARGET" || { log "mount failed"; return 1; }
  basename "$src" >"$STATE"
  log "apply $(basename "$src")"
}

clear_profile() {
  umount_target
  echo stock >"$STATE"
  log "revert to stock"
}

in_call() {
  st=$($TO dumpsys telephony.registry 2>/dev/null | sed -n 's/.*mCallState=\([0-9]\).*/\1/p' | head -n 1)
  case "$st" in ''|0) ;; *) return 0 ;; esac
  m=$($TO dumpsys audio 2>/dev/null | grep -m1 'mode:' | grep -oE 'MODE_[A-Z_]+')
  case "$m" in MODE_IN_CALL|MODE_IN_COMMUNICATION) return 0 ;; esac
  return 1
}

restart_audio() {
  stop audioserver
  sleep 1
  start audioserver
  sleep 3
}

LAST_RESTART=0
SETTLE=ok
PENDING=0

restart_audio_guarded() {
  if in_call; then
    # 通话中不动音频服务：拆 audioserver 会把语音通路一起带下去。
    # 记下待办，通话结束后下一轮补做，避免"策略已挂载但没生效"的半成品状态。
    log "in call, defer audio restart"
    PENDING=1
    return 1
  fi
  restart_audio
  LAST_RESTART=$(date +%s)
  SETTLE=no
  PENDING=0
  return 0
}

audio_ready() {
  [ "$(getprop init.svc.audioserver 2>/dev/null)" = "running" ]
}

# ---------------------------------------------------------------------------
# 启动
# ---------------------------------------------------------------------------
sleep 10
[ -f "$CONF" ] || cp -f "$MODDIR/default.conf" "$CONF" 2>/dev/null

# 单实例：按 cmdline 校验，不再按 PID 文件盲杀（PID 跨重启复用会杀错进程）
me=$$
for p in $(pgrep -f "lgv60_hifi_mixer/service.sh" 2>/dev/null); do
  [ "$p" = "$me" ] && continue
  if grep -qa "lgv60_hifi_mixer/service.sh" "/proc/$p/cmdline" 2>/dev/null; then
    kill "$p" 2>/dev/null && log "killed stale instance $p"
  fi
done
echo "$me" >"$LOCK"

# sysfs 节点探测 + 一次性交叉校验
for n in /sys/class/switch/h2w/state /sys/devices/virtual/switch/h2w/state \
         /sys/class/switch/headset/state /sys/class/switch/hs/state; do
  [ -r "$n" ] && { HS_NODE="$n"; break; }
done
if [ -n "$HS_NODE" ]; then
  hs_sysfs
  a=$?
  if [ $a -ne 2 ]; then
    if hs_dumpsys; then b=0; else b=1; fi
    if [ "$a" = "$b" ]; then HS_SRC=sysfs; else HS_SRC=dumpsys; fi
  fi
fi
log "daemon start (headset src=$HS_SRC node=${HS_NODE:-none})"

idle=0
last_hp=0
hp_cnt=0
want_prev=""
want_cnt=0
deg=0
cc=0
iv=2

while true; do
  [ -f "$CONF" ] && . "$CONF" 2>/dev/null
  ENABLED=${ENABLED:-1}
  RATE=${RATE:-auto}
  FORMAT=${FORMAT:-float}
  APPLY_ON_PLUG=${APPLY_ON_PLUG:-now}
  SWITCH=${SWITCH:-fast}
  minr=${MINRATE:-48000}
  case "$minr" in
    44100|48000|88200|96000|176400|192000|352800|384000) ;;
    *) minr=48000 ;;
  esac
  poll=${POLL:-2}
  case "$poll" in ''|*[!0-9]*) poll=2 ;; esac
  [ "$poll" -lt 1 ] && poll=1
  poll_hp=${POLL_HP:-6}
  case "$poll_hp" in ''|*[!0-9]*) poll_hp=6 ;; esac
  [ "$poll_hp" -lt 1 ] && poll_hp=6
  poll_idle=${POLL_IDLE:-15}
  case "$poll_idle" in ''|*[!0-9]*) poll_idle=15 ;; esac
  [ "$poll_idle" -lt 1 ] && poll_idle=15

  sleep "$iv"

  now=$(date +%s)
  if [ "$SETTLE" = "no" ] && [ $((now - LAST_RESTART)) -ge 6 ]; then SETTLE=ok; fi

  if [ "$ENABLED" != "1" ]; then
    if mounted; then clear_profile; restart_audio_guarded; rotate_log; fi
    last_hp=0
    hp_cnt=0
    iv=$poll_idle
    continue
  fi

  # 刚重启完音频服务时设备列表可能还没枚举出来，等它就绪再判断
  audio_ready || { iv=3; continue; }

  if busy; then playing=1; idle=0; else playing=0; idle=$((idle + 1)); fi

  # 通话期间被推迟的音频重启，在这里补做（此时已不在通话）
  if [ "$PENDING" = "1" ] && ! in_call; then
    log "deferred audio restart"
    restart_audio
    LAST_RESTART=$(date +%s)
    SETTLE=no
    PENDING=0
  fi

  if headset_on; then hp=1; hp_cnt=0; else hp=0; hp_cnt=$((hp_cnt + 1)); fi

  # sysfs 抽查：只在不忙时做，每 90 秒一次；不一致就永久回到 dumpsys
  if [ "$HS_SRC" = "sysfs" ] && [ $((now - cc)) -ge 90 ] && [ "$playing" = "0" ]; then
    cc=$now
    if hs_dumpsys; then b=1; else b=0; fi
    if [ "$b" != "$hp" ]; then
      HS_SRC=dumpsys
      log "sysfs($hp) != dumpsys($b), fallback to dumpsys"
      if headset_on; then hp=1; hp_cnt=0; else hp=0; fi
    fi
  fi

  if [ "$hp" = "0" ]; then
    # 拔耳机要连续两次确认，单次读到空不能说明问题
    if [ "$hp_cnt" -lt 2 ]; then
      last_hp=1
      iv=2
      continue
    fi
    # 刚重启过 audioserver 的 6 秒内不下结论，避免误判-重启风暴
    if [ "$SETTLE" != "ok" ]; then
      iv=2
      continue
    fi
    if mounted; then
      clear_profile
      restart_audio_guarded
      rotate_log
    fi
    last_hp=0
    hp_cnt=0
    iv=$poll_idle
    continue
  fi

  cur=$(cat "$STATE" 2>/dev/null)
  mounted || cur=stock

  # 没在播放就不去碰 audio_flinger 的锁，沿用上一次读到的档位
  if [ "$playing" = "1" ]; then probe=$(track_probe); else probe=""; fi
  r=${probe%% *}
  where=""
  [ -n "$probe" ] && where=${probe##* }

  if [ "$RATE" = "auto" ]; then
    if [ -z "$r" ]; then
      if [ "$cur" = "stock" ] || [ -z "$cur" ]; then
        r=176400
      else
        r=${cur%%_*}
      fi
    fi
    want=$(map_rate "$r")
  else
    want=$RATE
  fi
  # 采样率要连续两次读到同一个值才认，避免切歌瞬间的抖动
  if [ "$want" != "$want_prev" ]; then
    want_cnt=0
    want_prev=$want
  fi
  want_cnt=$((want_cnt + 1))

  # 音轨在 primary 说明 deep_buffer 槽位没抢到，属待修复状态
  if [ "$where" = "primary" ]; then deg=$((deg + 1)); else deg=0; fi

  need=0
  if [ "$cur" != "${want}_${FORMAT}.xml" ]; then
    if [ "$last_hp" = "0" ]; then
      if [ "$APPLY_ON_PLUG" = "now" ]; then
        need=1
      else
        [ "$idle" -ge 1 ] && need=1
      fi
    else
      if [ "$SWITCH" = "nice" ]; then
        [ "$idle" -ge 2 ] && [ "$want_cnt" -ge 2 ] && need=1
      elif [ "$where" = "primary" ]; then
        [ "$want_cnt" -ge 1 ] && need=1
      else
        [ "$want_cnt" -ge 2 ] && need=1
      fi
    fi
  elif [ "$where" = "primary" ] && [ "$deg" -ge 2 ] && [ "$deg" -le 4 ]; then
    log "audio degraded to primary (deg=$deg), recycling"
    need=1
  fi

  if [ "$need" = "1" ]; then
    if apply_profile "$want"; then
      restart_audio_guarded
      rotate_log
      idle=0
    fi
  fi

  last_hp=$hp
  if [ "$playing" = "1" ]; then iv=$poll; else iv=$poll_hp; fi
done
