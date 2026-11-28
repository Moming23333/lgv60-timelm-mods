#!/system/bin/sh
# ============================================================
# post-fs-data 阶段：尽早注入关键属性
# system.prop 已由 Magisk 注入，这里做一次兜底，避免部分 ROM
# 在系统服务启动后把属性改回去。
# ============================================================
MODDIR=${0%/*}

LOGDIR=/data/adb/lge_usb_tether_restore
mkdir -p "$LOGDIR" 2>/dev/null

# 兜底注入（resetprop 可修改 ro. 只读属性）
resetprop net.tethering.noprovisioning true 2>/dev/null
resetprop ro.tether.denied false 2>/dev/null

echo "$(date '+%F %T') post-fs-data: props applied" >> "$LOGDIR/boot.log" 2>/dev/null
exit 0
