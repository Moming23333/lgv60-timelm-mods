#!/system/bin/sh
ui_print "- LG V60 整合包"
ui_print "- LG 相机 (LG Camera 9.91.3, 已打 LOS 兼容补丁)"
ui_print "- LG 录音机 (priv-app, CAPTURE_AUDIO_OUTPUT)")
ui_print "- LG 日历 / LG 图库 / 小米计算器"
ui_print "- 会停用 LineageOS 自带的 录音机/日历/图库/计算器（可逆）"

set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/post-fs-data.sh" 0 0 0755
set_perm "$MODPATH/service.sh" 0 0 0755
[ -f "$MODPATH/uninstall.sh" ] && set_perm "$MODPATH/uninstall.sh" 0 0 0755
