#!/system/bin/sh
# Magisk 安装脚本
SKIPUNZIP=0

ui_print "*******************************"
ui_print " LGV60 HiFi Mixer v3.4"
ui_print " 插耳机才启用 / 采样率跟随曲目 / 准确优先"
ui_print "*******************************"

if [ ! -f /data/adb/hifi.conf ]; then
  cp -f "$MODPATH/default.conf" /data/adb/hifi.conf
  ui_print "- 已生成 /data/adb/hifi.conf (RATE=auto SWITCH=fast)"
else
  ui_print "- 保留已有 /data/adb/hifi.conf"
fi

ui_print "- 采样率配置: $(ls "$MODPATH/files/profiles" 2>/dev/null | wc -l) 个文件"

# audioserver 需要以 vendor_configs_file 上下文读取策略文件
chcon -R u:object_r:vendor_configs_file:s0 "$MODPATH/files/profiles" 2>/dev/null

set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/hifi.sh" 0 0 0755
set_perm "$MODPATH/uninstall.sh" 0 0 0755

ui_print "- 重启后守护进程自动接管"
ui_print "- 手动查看: sh /data/adb/modules/lgv60_hifi_mixer/hifi.sh status"
