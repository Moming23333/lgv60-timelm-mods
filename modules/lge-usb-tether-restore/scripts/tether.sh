#!/system/bin/sh
# ============================================================
# 守护脚本（针对 LG V60 / timelm / LineageOS 23.2 真机实测）
#
# 两条机制：
# 1) 维持 Settings[tether_force_usb_functions]=0，让框架 USB tethering
#    原生走 RNDIS（这是实测真正起作用、能让网络连通的关键）。
#    这样 tethering 服务会自动识别 rndis0、下发 IP、启动 dnsmasq、
#    配好 NAT/IPA 数据通道。
# 2) 兜底：若底层仍被设成 ncm,adb，则改写为 rndis,adb（LG 原厂
#    vid/pid 0x1004/0x61d9，ADB 不掉线）。
#
# 由 service.sh 后台拉起，也可手动执行：
#   sh /data/adb/modules/lge_usb_tether_restore/scripts/tether.sh
# ============================================================
SCRIPT_DIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
MODDIR=${SCRIPT_DIR%/scripts}
LOGDIR=/data/adb/lge_usb_tether_restore
LOG="$LOGDIR/tether.log"
mkdir -p "$LOGDIR" 2>/dev/null

USB_TETHER_FUNC=0
FORCE_RNDIS=1
RNDIS_CONFIG="rndis,adb"
POLL_INTERVAL=1
ENABLE_MONITOR=1
ENABLE_NAT_FALLBACK=0
RNDIS_IP="192.168.42.129/24"
UPSTREAM_IFACE=""
[ -f "$MODDIR/config.sh" ] && . "$MODDIR/config.sh"

log() { echo "$(date '+%F %T') $*" >> "$LOG" 2>/dev/null; }

# 探测 RNDIS 网卡名
find_rndis_iface() {
  for n in rndis0 usb0 usbnet0; do
    [ -d "/sys/class/net/$n" ] && { echo "$n"; return 0; }
  done
  return 1
}

# 检测默认出口网卡（移动数据 / Wi-Fi）
find_upstream() {
  [ -n "$UPSTREAM_IFACE" ] && { echo "$UPSTREAM_IFACE"; return 0; }
  u=$(ip route 2>/dev/null | awk '$1=="default" && $0 ~ /dev / {for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
  [ -n "$u" ] && { echo "$u"; return 0; }
  # 这台设备没有 default 路由，按 fwmark 策略路由查
  u=$(ip route get 1.1.1.1 2>/dev/null | awk '/dev /{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
  [ -n "$u" ] && { echo "$u"; return 0; }
  for n in rmnet_data0 wwan0 wlan0 rmnet0; do
    [ -d "/sys/class/net/$n" ] && { echo "$n"; return 0; }
  done
  return 1
}

iface_has_ip() { ip -4 addr show dev "$1" 2>/dev/null | grep -q 'inet '; }

# 手动补 IP + NAT（仅在系统开关已开、网卡出现但无 IP 时）
apply_nat_fallback() {
  IFACE=$1
  UP=$(find_upstream)
  log "nat_fallback: iface=$IFACE upstream=${UP:-<none>} ip=$RNDIS_IP"
  ip -4 addr flush dev "$IFACE" 2>/dev/null
  ip -4 addr add "$RNDIS_IP" dev "$IFACE" 2>/dev/null || { log "nat_fallback: 地址分配失败"; return 1; }
  ip link set "$IFACE" up 2>/dev/null
  echo 1 > /proc/sys/net/ipv4/ip_forward 2>/dev/null
  if command -v iptables >/dev/null 2>&1 && [ -n "$UP" ]; then
    iptables -t nat -C POSTROUTING -o "$UP" -j MASQUERADE 2>/dev/null || \
      iptables -t nat -A POSTROUTING -o "$UP" -j MASQUERADE 2>/dev/null
    iptables -C FORWARD -i "$IFACE" -o "$UP" -j ACCEPT 2>/dev/null || \
      iptables -I FORWARD -i "$IFACE" -o "$UP" -j ACCEPT 2>/dev/null
    iptables -C FORWARD -o "$IFACE" -i "$UP" -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || \
      iptables -I FORWARD -o "$IFACE" -i "$UP" -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null
    log "nat_fallback: iptables 规则已应用 (upstream=$UP)"
  else
    log "nat_fallback: 未找到 iptables 或出口网卡，跳过 NAT"
  fi
  log "nat_fallback: 完成"
}

log "===== tether.sh 启动 (USB_TETHER_FUNC=$USB_TETHER_FUNC FORCE_RNDIS=$FORCE_RNDIS) ====="

# 首次立即确保设置正确
cur=$(settings get global tether_force_usb_functions 2>/dev/null)
if [ "$cur" != "$USB_TETHER_FUNC" ]; then
  settings put global tether_force_usb_functions "$USB_TETHER_FUNC" 2>/dev/null
  log "设置 tether_force_usb_functions=$USB_TETHER_FUNC (原值=$cur)"
fi

LAST_STATE=""
TICK=0
while :; do
  USB=$(getprop sys.usb.config 2>/dev/null)

  # ---- 兜底拦截：ncm -> rndis ----
  if [ "$FORCE_RNDIS" = "1" ]; then
    case "$USB" in
      ncm|ncm,adb|*,ncm|*,ncm,adb)
        log "检测到 NCM ($USB)，改写为 $RNDIS_CONFIG"
        setprop sys.usb.config "$RNDIS_CONFIG" 2>/dev/null
        sleep 2
        USB=$(getprop sys.usb.config 2>/dev/null)
        ;;
    esac
  fi

  IFACE=$(find_rndis_iface)
  STATE="usb=$USB iface=${IFACE:-none}"
  if [ "$STATE" != "$LAST_STATE" ]; then
    log "状态变化: $STATE"
    LAST_STATE="$STATE"
  fi

  # ---- 每分钟复核一次设置，防止 ROM 重置 ----
  TICK=$((TICK + 1))
  if [ "$TICK" -ge 60 ]; then
    TICK=0
    cur=$(settings get global tether_force_usb_functions 2>/dev/null)
    if [ "$cur" != "$USB_TETHER_FUNC" ]; then
      settings put global tether_force_usb_functions "$USB_TETHER_FUNC" 2>/dev/null
      log "复核：tether_force_usb_functions 恢复为 $USB_TETHER_FUNC (原值=$cur)"
    fi
  fi

  # ---- 可选：IP/NAT 兜底 ----
  if [ "$ENABLE_NAT_FALLBACK" = "1" ] && [ -n "$IFACE" ]; then
    case "$USB" in
      *rndis*)
        if iface_has_ip "$IFACE"; then
          IP=$(ip -4 addr show dev "$IFACE" 2>/dev/null | awk '/inet /{print $2; exit}')
          [ "$IP" != "$LAST_IP" ] && { log "$IFACE 已就绪 IP=$IP"; LAST_IP="$IP"; }
        else
          log "$IFACE 出现但无 IP，应用 NAT 兜底"
          apply_nat_fallback "$IFACE"
          sleep 15
        fi
        ;;
    esac
  fi

  sleep "$POLL_INTERVAL"
done
