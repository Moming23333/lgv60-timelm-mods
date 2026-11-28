#!/system/bin/sh
# v0.10 late_start: 打 SELinux 策略 → 起 SOI passthrough registrar → 重启 LG IMS。
#
# 与 v0.9 的功能完全一致（同样在 boot_completed 之后拉起、同样重启一次 IMS、同样有看门狗），
# 变的只是「怎么判断」和「多久判断一次」：
#
#   a) 看门狗从 120 秒改成 180 秒，且存活判定用 pidfile + /proc/<pid>/cmdline（O(1) 文件读），
#      不再每轮 `ps -A` 全表扫描。
#   b) 去掉周期性 `lshal`。lshal 会挨个向所有已注册 HAL 要接口列表，是开机后最重的一串
#      binder 往返；v0.9 在探测循环里最多连打 26 次，待机看门狗里也没有，这是好事，保持。
#   c) 短信队列卡死改用 `logcat -s ImsWms:*` 走 logd 服务端过滤，并只认「最近 5 分钟内还在
#      出现」的记录。v0.9 是 dump 500 行、数到 3 条就每 15 分钟 `am force-stop` 一次 IMS，
#      而旧日志不会消失，等于无论修没修好都会定时强杀一次。
#   d) 重启 IMS 有预算（每次开机最多 3 次）且通话中一律跳过。
#   e) 开机看门狗从 post-fs-data 搬到这里（post-fs-data 的阻塞阶段在新版 Magisk 有超时）。

MODDIR=${0%/*}
S=/data/soi
LOG=/data/local/tmp/soi_service.log
RLOG=/data/local/tmp/soi_registrar.log
PIDF=$S/registrar.pid
mkdir -p $S
exec >> $LOG 2>&1
echo "=== service $(date) ==="

TO=""
command -v timeout >/dev/null 2>&1 && TO="timeout -s KILL 8"

# ---------------------------------------------------------------------------
# 等 boot_completed；600 秒还没到就重启，并由 post-fs-data 的 boot_ok 标记记账
# ---------------------------------------------------------------------------
i=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ $i -lt 600 ]; do
  sleep 2
  i=$((i + 2))
done
if [ "$(getprop sys.boot_completed)" != "1" ]; then
  echo "WATCHDOG: boot not completed after ${i}s, rebooting"
  sync
  /system/bin/reboot
  exit 0
fi
touch $S/boot_ok
echo 0 > $S/fails
echo 0 > $S/ims_restarts
echo "boot_completed after ${i}s"

# ---------------------------------------------------------------------------
# 1. live policy
# ---------------------------------------------------------------------------
MP=""
for c in magiskpolicy /data/adb/magisk/magiskpolicy /data/adb/ksu/bin/magiskpolicy /data/adb/ap/bin/magiskpolicy; do
  if command -v "$c" >/dev/null 2>&1; then MP="$c"; break; fi
done
if [ -n "$MP" ] && [ -f "$MODDIR/soipolicy.txt" ]; then
  "$MP" --live --apply "$MODDIR/soipolicy.txt"
  echo "policy rc=$? via $MP"
fi

SV=/vendor/bin/hw/vendor.lge.hardware.soi@1.0-service
[ -x "$SV" ] || SV="$MODDIR/system/vendor/bin/hw/vendor.lge.hardware.soi@1.0-service"
echo "service: $(ls -Z $SV 2>&1)"
echo "libs: $(ls -Z /vendor/lib64/hw/vendor.lge.hardware.soi@1.0-impl.so 2>&1)"

# ---------------------------------------------------------------------------
# 2. registrar
# ---------------------------------------------------------------------------
alive() {
  p=$(cat "$PIDF" 2>/dev/null)
  case "$p" in ''|*[!0-9]*) return 1 ;; esac
  [ -r "/proc/$p/cmdline" ] || return 1
  grep -qa 'soi@1.0-service' "/proc/$p/cmdline" 2>/dev/null
}

start_registrar() {
  if alive; then echo "registrar already alive"; return 0; fi
  echo "starting $SV"
  : > $RLOG
  LD_LIBRARY_PATH=/vendor/lib64:/system/lib64:/system_ext/lib64 setsid "$SV" >> $RLOG 2>&1 &
  p=$!
  sleep 3
  # setsid 在需要新建会话时会 fork 一次然后自己退出，$! 可能是已经死掉的父进程；
  # 这时改从 /proc 里认真正的那个（只在启动/重启时扫一次，不是每轮都扫）
  if ! grep -qa 'soi@1.0-service' "/proc/$p/cmdline" 2>/dev/null; then
    q=$(pgrep -f 'vendor.lge.hardware.soi@1.0-service' 2>/dev/null | head -n 1)
    [ -n "$q" ] && p=$q
  fi
  echo "$p" > "$PIDF"
}

in_call() {
  st=$($TO dumpsys telephony.registry 2>/dev/null | sed -n 's/.*mCallState=\([0-9]\).*/\1/p' | head -n 1)
  case "$st" in ''|0) ;; *) return 0 ;; esac
  return 1
}

# 每次开机最多重启 3 次 IMS：v0.9 无上限，一旦 registrar 起不来就是每 125 秒一轮
# am force-stop + am start-service（每次三个 app_process），等于持续给系统上强度。
restart_ims() {
  n=$(cat "$S/ims_restarts" 2>/dev/null)
  case "$n" in ''|*[!0-9]*) n=0 ;; esac
  if [ "$n" -ge 3 ]; then echo "restart_ims: budget exhausted ($n), skip"; return 1; fi
  if in_call; then echo "restart_ims: in call, skip"; return 1; fi
  echo $((n + 1)) > "$S/ims_restarts"
  am force-stop com.lge.ims
  sleep 2
  # start-service 而非 start-foreground-service：LG 服务不及时 startForeground，
  # FGS 版本会 ANR 并在 ~40 秒后被杀；phone 进程本来就会重新 bind。
  am start-service -n com.lge.ims/.server.ims.LGImsService
  sleep 3
  echo "IMS restarted at $(date) pid=$(pidof com.lge.ims)"
}

start_registrar
REG=0
for i in 1 2 3 4 5; do
  sleep 2
  if $TO lshal -i 2>/dev/null | grep -qi 'vendor.lge.hardware.soi'; then REG=$i; break; fi
done
echo "registered=${REG:+yes} (${REG:-no} x 2s)"
echo "--- registrar log ---"
cat $RLOG
echo "--- end ---"

IMS_OK=0
[ -f /system/system_ext/priv-app/Ims6/Ims6.apk ] && IMS_OK=1
if [ "$IMS_OK" = "1" ]; then
  restart_ims
else
  echo "com.lge.ims not found; skip restart"
fi

# ---------------------------------------------------------------------------
# 3. watchdog
#    180s 一轮；存活只看 pidfile（免费），短信卡死才读一小段 logcat。
#    不再周期性 lshal —— 那会挨个 poke 所有 HAL，正是待机时不该做的事。
# ---------------------------------------------------------------------------
(
  while true; do
    sleep 180
    if ! alive; then
      echo "watchdog: registrar dead at $(date)"
      start_registrar
      restart_ims
      continue
    fi
    buf=$($TO logcat -b main -v epoch -d -t 200 -s ImsWms:* 2>/dev/null \
          | grep "Prev SMS_DELIVER is not processed yet")
    n=$(printf '%s' "$buf" | grep -c .)
    [ "${n:-0}" -ge 3 ] || continue
    ts=$(printf '%s\n' "$buf" | tail -n 1 | awk '{print $1}')
    ts=${ts%%.*}
    case "$ts" in ''|*[!0-9]*) continue ;; esac
    now=$(date +%s)
    # 只认 5 分钟内还在刷的；历史记录不再触发
    [ $((now - ts)) -le 300 ] || continue
    echo "watchdog: wedged SMS queue (n=$n, $((now - ts))s ago) at $(date)"
    restart_ims
  done
) &
echo "watchdog started"
exit 0
