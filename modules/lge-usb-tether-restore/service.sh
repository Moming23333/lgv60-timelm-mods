#!/system/bin/sh
# ============================================================
# late_start service 阶段
#
# 关键机制（真机实测确认）：
# LG V60/timelm 的 vendor overlay (NcmTetheringOverlay.apk) 把
# config_tether_usb_functions 设为 1 (NCM)，导致框架 USB tethering
# 只走 NCM（usb0），用户反馈"用不了"。
# Android 的 TetheringConfiguration 支持用 Settings key
#   tether_force_usb_functions = 0 -> RNDIS, 1 -> NCM
# 运行时覆盖该值。设为 0 后框架原生走 RNDIS 流程：
#   - setCurrentFunctions(UsbManager.FUNCTION_RNDIS)
#   - tethering 服务识别 rndis0，自动配 IP / DHCP(dnsmasq) / NAT / IPA
# 实测：rndis0 拿到 10.77.x.x，dnsmasq 由系统自动启动，
#       电脑 DHCP 拿到地址、ping 8.8.8.8 与 HTTP 全部正常。
# ============================================================
MODDIR=${0%/*}
LOGDIR=/data/adb/lge_usb_tether_restore
mkdir -p "$LOGDIR" 2>/dev/null
log() { echo "$(date '+%F %T') $*" >> "$LOGDIR/boot.log" 2>/dev/null; }

# 读取配置（默认 RNDIS）
USB_TETHER_FUNC=0
[ -f "$MODDIR/config.sh" ] && . "$MODDIR/config.sh"

log "service: started (USB_TETHER_FUNC=$USB_TETHER_FUNC)"

# 等待系统启动完成（最多约 3 分钟）
i=0
while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ] && [ "$i" -lt 90 ]; do
  sleep 2
  i=$((i + 1))
done

# === 核心：强制框架 USB tethering 使用原生 RNDIS function ===
settings put global tether_force_usb_functions "$USB_TETHER_FUNC" 2>/dev/null
log "tether_force_usb_functions=$USB_TETHER_FUNC (0=RNDIS 1=NCM)"

# 兜底属性（解除运营商 provisioning 限制）
resetprop net.tethering.noprovisioning true 2>/dev/null
resetprop ro.tether.denied false 2>/dev/null

# === 守护：状态监控 + 保证设置不被 ROM 重置 ===
ENABLE_MONITOR=1
if [ "$ENABLE_MONITOR" = "1" ]; then
  nohup sh "$MODDIR/scripts/tether.sh" >> "$LOGDIR/tether.log" 2>&1 &
  log "monitor daemon launched"
fi

exit 0
