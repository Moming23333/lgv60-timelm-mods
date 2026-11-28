#!/system/bin/sh
# ============================================================
# 模块卸载时执行：清理日志目录（不触碰系统设置）
# ============================================================
rm -rf /data/adb/lge_usb_tether_restore 2>/dev/null
rm -f /sdcard/lge_usb_tether_diag.txt 2>/dev/null
exit 0
