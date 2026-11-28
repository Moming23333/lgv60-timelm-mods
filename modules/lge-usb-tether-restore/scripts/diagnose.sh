#!/system/bin/sh
# ============================================================
# 诊断脚本：把设备与 USB 网络共享相关信息导出到 /sdcard
# 用于精确适配具体机型 / 排查失败原因。
#
# 执行： sh /data/adb/modules/lge_usb_tether_restore/scripts/diagnose.sh
# 输出： /sdcard/lge_usb_tether_diag.txt
# ============================================================
OUT=/sdcard/lge_usb_tether_diag.txt
: > "$OUT" 2>/dev/null || { echo "无法写入 $OUT"; exit 1; }

p() { echo "$1" >> "$OUT" 2>/dev/null; }
section() { echo "" >> "$OUT"; echo "===== $1 =====" >> "$OUT"; }
run() { echo "--- \$ $1" >> "$OUT"; eval "$1" >> "$OUT" 2>&1; }

p "LG USB Tethering 诊断报告"
p "生成时间: $(date '+%F %T')"

section "设备信息"
run "getprop ro.product.model"
run "getprop ro.product.device"
run "getprop ro.product.brand"
run "getprop ro.build.version.release"
run "getprop ro.build.version.sdk"
run "getprop ro.build.display.id"
run "getprop ro.build.fingerprint"

section "Magisk / Root"
run "magisk -V"
run "getprop magisk.version"
run "id"

section "Tethering 相关属性"
run "getprop | grep -iE 'tether|usb.config|usb.function|net.dns|rmnet'"
run "getprop sys.usb.config"
run "getprop persist.sys.usb.config"

section "USB Gadget / ConfigFS"
run "ls -l /config/usb_gadget/ 2>/dev/null"
run "cat /config/usb_gadget/g1/UDC 2>/dev/null"
run "ls -l /config/usb_gadget/g1/configs/ 2>/dev/null"
run "ls -l /config/usb_gadget/g1/functions/ 2>/dev/null"
run "cat /config/usb_gadget/g1/configs/b.1/functions 2>/dev/null"
run "ls /sys/class/android_usb/android0/ 2>/dev/null"
run "cat /sys/class/android_usb/android0/functions 2>/dev/null"
run "cat /sys/class/android_usb/android0/state 2>/dev/null"

section "网络接口"
run "ip link show"
run "ip -4 addr show"
run "ip route"

section "内核 RNDIS / Gadget 支持"
run "zcat /proc/config.gz 2>/dev/null | grep -iE 'RNDIS|USB_GADGET|USB_CONFIGFS|USB_F_'"
run "grep -iE 'rndis|gadget' /proc/kallsyms 2>/dev/null | head -40"

section "Tethering 服务状态"
run "dumpsys connectivity tethering 2>/dev/null | head -80"
run "logcat -d -t 300 2>/dev/null | grep -iE 'tether|rndis|usb.*gadget|ndc' | tail -60"

section "模块日志"
run "cat /data/adb/lge_usb_tether_restore/boot.log 2>/dev/null"
run "tail -120 /data/adb/lge_usb_tether_restore/tether.log 2>/dev/null"

echo "" >> "$OUT"
p "===== 完成 ====="
p "请把本文件内容发给开发者以进行精确适配。"
echo "诊断报告已生成: $OUT"
