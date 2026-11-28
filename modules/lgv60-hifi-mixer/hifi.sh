#!/system/bin/sh
# LGV60 HiFi Mixer 控制脚本（需 root）
#
#   sh hifi.sh                 查看状态
#   sh hifi.sh auto            采样率跟随当前曲目（默认）
#   sh hifi.sh fixed 192000    固定某一档
#   sh hifi.sh off             关闭，恢复系统默认
#   sh hifi.sh on              重新开启
#   sh hifi.sh fmt float|824|p32
#   sh hifi.sh mode fast|nice  切档策略（fast=准确优先，nice=静默优先）
#   sh hifi.sh min 48000|44100 最低采样率档（48000=44.1k 按 48k 出不切档）
#   sh hifi.sh apply           立刻按当前配置生效（不等守护进程）
#   sh hifi.sh list            列出所有可用采样率

MODDIR=${0%/*}
CONF=/data/adb/hifi.conf
STATE=/data/adb/hifi.state
TARGET=/vendor/etc/audio_policy_configuration.xml
LOG=/data/adb/hifi.log

[ -f "$CONF" ] && . "$CONF" 2>/dev/null
ENABLED=${ENABLED:-1}
RATE=${RATE:-auto}
FORMAT=${FORMAT:-float}
SWITCH=${SWITCH:-fast}
POLL=${POLL:-2}
MINRATE=${MINRATE:-48000}

log() { echo "[$(date '+%m-%d %H:%M:%S')] $*" >>"$LOG"; }
save() { printf 'ENABLED=%s\nRATE=%s\nFORMAT=%s\nAPPLY_ON_PLUG=%s\nSWITCH=%s\nPOLL=%s\nMINRATE=%s\nPOLL_HP=%s\nPOLL_IDLE=%s\n' \
         "$ENABLED" "$RATE" "$FORMAT" "${APPLY_ON_PLUG:-now}" "$SWITCH" "${POLL:-2}" "$MINRATE" "${POLL_HP:-6}" "${POLL_IDLE:-15}" >"$CONF"; }

mounted() { mount 2>/dev/null | grep -q " on $TARGET "; }
busy() { grep -q '^state: RUNNING' /proc/asound/card0/pcm0p/sub0/status 2>/dev/null; }

umount_target() {
  _n=0
  while mount 2>/dev/null | grep -q " on $TARGET "; do
    umount "$TARGET" 2>/dev/null || break
    _n=$((_n + 1))
    [ "$_n" -ge 4 ] && break
  done
}

headset_on() {
  dumpsys media.audio_policy 2>/dev/null \
    | sed -n '/Available output devices/,/Available input devices/p' \
    | grep -qE 'AUDIO_DEVICE_OUT_WIRED_(HEADSET|HEADPHONE)'
}

# 当前媒体音轨的采样率。必须同时看 deep_buffer 和 primary 两种线程：
# 音轨被挤到 primary（采样率开不出来时的降级态）时，只认 deep_buffer 会读到空。
track_rate() {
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
      if (deep != "") print deep
      else if (prim != "") print prim
      else if (unk != "") print unk
    }'
}

apply_profile() {
  src="$MODDIR/files/profiles/$1_$FORMAT.xml"
  [ -f "$src" ] || { echo "没有 $1/$FORMAT 这档配置"; return 1; }
  chcon u:object_r:vendor_configs_file:s0 "$src" 2>/dev/null
  umount_target
  mount --bind "$src" "$TARGET" || { echo "挂载失败"; return 1; }
  basename "$src" >"$STATE"
  log "manual apply $(basename "$src")"
}

restart_audio() { stop audioserver; sleep 1; start audioserver; sleep 2; }

live() {
  hw=$(grep -E '^(format|rate)' /proc/asound/card0/pcm0p/sub0/hw_params 2>/dev/null | tr '\n' ' ')
  th=$(dumpsys media.audio_flinger 2>/dev/null | awk '
        /^Output thread/    {nm=$5; sr=""; hf=""; st=""}
        /^  Standby:/        {st=$2}
        /^  Sample rate:/    {sr=$3}
        /^  HAL format:/     {hf=$3}
        /^  Output devices:/ {if ($3=="0x8" && st=="no") print nm"  "sr" Hz  "hf}')
  dac=$(tinymix 2>/dev/null | grep -E 'Es9018 State|Es9018 Chip State' | tr -s ' ' | tr '\n' ' ')
  echo "硬件    : ${hw:-未打开（当前没有播放）}"
  echo "混音线程: ${th:-无活动耳机线程}"
  echo "DAC     : ${dac:-未读到}"
}

case "$1" in
  status|"")
    if headset_on; then hp="已插入"; else hp="未插入（保持系统默认，不启用）"; fi
    echo "开关    : ENABLED=$ENABLED"
    echo "模式    : RATE=$RATE  FORMAT=$FORMAT  最低档=${MINRATE}Hz"
    if [ "$SWITCH" = "nice" ]; then
      echo "切档    : nice（静默优先，换采样率时不打断播放）"
    else
      echo "切档    : fast（准确优先，换采样率约 5 秒静音）"
    fi
    echo "耳机    : $hp"
    echo "生效配置: $(cat "$STATE" 2>/dev/null || echo 未知)"
    echo "曲目采样率: $(t=$(track_rate); echo "${t:-读不到}")"
    if ps -A -o ARGS 2>/dev/null | grep -q "lgv60_hifi_mixer/service.sh"; then
      echo "守护进程: 运行中"
    else
      echo "守护进程: 未运行"
    fi
    echo "--- 实时链路"
    live
    ;;
  list)
    echo "可用采样率: 48000 88200 96000 176400 192000 352800 384000"
    echo "可用格式  : float 824 p32"
    echo "44100 已从档位里去掉：低于 ${MINRATE}Hz 的曲目统一抬到 ${MINRATE}Hz，避免 44.1k/48k 频繁切档"
    ;;
  min)
    case "$2" in
      44100|48000) MINRATE=$2; save; echo "最低档已设为 ${MINRATE}Hz（44100=严格原采样率，48000=44.1k 按 48k 出）" ;;
      *) echo "用法: sh $0 min 48000|44100" ;;
    esac
    ;;
  auto)
    RATE=auto; ENABLED=1; save
    echo "已切换为跟随曲目采样率"
    ;;
  fixed)
    case "$2" in
      ""|*[!0-9]*) echo "用法: sh $0 fixed 192000"; exit 1 ;;
    esac
    if [ -f "$MODDIR/files/profiles/$2_$FORMAT.xml" ]; then
      RATE=$2; ENABLED=1; save
      echo "已固定为 $2 Hz"
    else
      echo "不支持 $2，可选: sh $0 list"
    fi
    ;;
  fmt)
    if [ -f "$MODDIR/files/profiles/176400_$2.xml" ]; then
      FORMAT=$2; save; echo "格式已设为 $2"
    else
      echo "不支持 $2，可选 float 824 p32"
    fi
    ;;
  mode)
    case "$2" in
      fast|nice) SWITCH=$2; save; echo "切档策略已设为 $2";;
      *) echo "用法: sh $0 mode fast|nice";;
    esac
    ;;
  on)
    ENABLED=1; save
    echo "已开启（插入耳机后生效）"
    ;;
  off)
    ENABLED=0; save
    umount_target
    echo stock >"$STATE"
    restart_audio
    echo "已关闭，恢复系统默认 48kHz"
    live
    ;;
  apply)
    if ! headset_on; then
      echo "当前没插耳机，按设计不启用（拔耳机时保持系统默认更省电）"
      exit 0
    fi
    if busy; then
      echo "注意：正在播放，重启音频服务会中断当前音乐"
    fi
    r="$RATE"
    [ "$r" = "auto" ] && r=$(track_rate)
    [ -n "$r" ] || r=176400
    if apply_profile "$r"; then
      restart_audio
      live
    fi
    ;;
  *)
    sed -n '2,12p' "$0"
    ;;
esac
