#!/system/bin/sh
# ============================================================
# 安装时执行的脚本（Magisk customize.sh）
# ============================================================
ui_print() { echo "$1"; }

ui_print "- [LG USB 网络共享恢复] 正在设置权限..."

# 确保所有脚本可执行（0755），配置文件可读
set_perm_recursive "$MODPATH" 0 0 0755 0644 2>/dev/null || {
  chmod -R 0755 "$MODPATH/scripts" 2>/dev/null
  chmod 0644 "$MODPATH/config.sh" 2>/dev/null
  chmod 0644 "$MODPATH/system.prop" 2>/dev/null
}

for f in "$MODPATH/post-fs-data.sh" "$MODPATH/service.sh" \
         "$MODPATH/uninstall.sh" "$MODPATH/scripts/tether.sh" \
         "$MODPATH/scripts/diagnose.sh"; do
  [ -f "$f" ] && chmod 0755 "$f" 2>/dev/null
done

# 日志目录（存放运行状态与诊断输出）
LOGDIR=/data/adb/lge_usb_tether_restore
mkdir -p "$LOGDIR" 2>/dev/null
chmod 0700 "$LOGDIR" 2>/dev/null

ui_print "- 完成。重启后生效。"
ui_print "- 如需诊断，重启后执行："
ui_print "-   sh /data/adb/modules/lge_usb_tether_restore/scripts/diagnose.sh"
