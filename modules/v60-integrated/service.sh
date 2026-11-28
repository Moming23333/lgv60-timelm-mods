#!/system/bin/sh
# late_start service: freeze stock apps, grant permissions, install bundled APKs
MODDIR=${0%/*}
PATH=/system/bin:/system/xbin:$PATH

# ---------------------------------------------------------------------------
# 0) Bootloop guard (FIXED: flag is removed only AFTER boot is confirmed).
#    post-fs-data.sh creates .boot_flag early on every boot. If we delete it
#    here before boot_completed==1, a boot that hangs at the boot animation
#    would leave no flag, so the next boot could not detect the failure.
#    Keep the flag until we are sure this boot completed successfully.
# ---------------------------------------------------------------------------
i=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ $i -lt 120 ]; do
  sleep 5
  i=$((i+1))
done
sleep 12

# Only clear the flag when boot genuinely completed; otherwise preserve it so
# the guard in post-fs-data.sh can disable this module on the next boot.
if [ "$(getprop sys.boot_completed)" = "1" ]; then
  rm -f "$MODDIR/.boot_flag" 2>/dev/null
else
  log -t v60_integrated "boot not completed after timeout, keep .boot_flag for guard"
fi

log -t v60_integrated "service.sh start"

# ---------------------------------------------------------------------------
# 0.5) 拨号器离线号码库版本强制生效 (FIXED)
#      Magisk 的 magic mount 在本机不会为 /product/priv-app 建立 tmpfs 覆盖
#      （实测只有 /system/app、/system/priv-app 等被覆盖，/product 下仍为原版），
#      模块里的 product/priv-app/Dialer/Dialer.apk 不会被系统看到。
#      这里在 late_start 就地覆盖。注意两点（均实测）：
#      (1) post-fs-data 阶段 /product 仍受 dm-verity 保护，remount 失败；
#      (2) Magisk 脚本自身 SELinux 域 remount /product 会 Permission denied，
#          必须显式 su -c 才能成功（交互式 su 可正常 remount rw）。
# ---------------------------------------------------------------------------
DIALER_TARGET=/product/priv-app/Dialer/Dialer.apk
DIALER_SOURCE="$MODDIR/product/priv-app/Dialer/Dialer.apk"

if [ -f "$DIALER_SOURCE" ] && [ -f "$DIALER_TARGET" ]; then
  want_md5=$(md5sum "$DIALER_SOURCE" 2>/dev/null | awk '{print $1}')
  have_md5=$(md5sum "$DIALER_TARGET" 2>/dev/null | awk '{print $1}')
  if [ -n "$want_md5" ] && [ "$have_md5" != "$want_md5" ]; then
    # 保留一份原厂 APK，便于异常时手工恢复
    if [ ! -f "$MODDIR/Dialer.stock.apk" ]; then
      cp "$DIALER_TARGET" "$MODDIR/Dialer.stock.apk" 2>/dev/null
    fi
    su -c "mount -o remount,rw /product && cat '$DIALER_SOURCE' > '$DIALER_TARGET' && chmod 0644 '$DIALER_TARGET' && chown root:root '$DIALER_TARGET' && chcon u:object_r:system_file:s0 '$DIALER_TARGET'" >/dev/null 2>&1
    su -c "mount -o remount,ro /product" >/dev/null 2>&1
    new_md5=$(md5sum "$DIALER_TARGET" 2>/dev/null | awk '{print $1}')
    if [ "$new_md5" = "$want_md5" ]; then
      log -t v60_integrated "Dialer: in-place update OK md5=$new_md5"
    else
      # 兜底：就地覆盖失败时，以更新已装系统应用的方式安装到 /data/app
      log -t v60_integrated "Dialer: in-place failed, fallback pm install -r"
      pm install -r -g "$DIALER_SOURCE" >/dev/null 2>&1
    fi
    am force-stop com.android.dialer >/dev/null 2>&1
  else
    log -t v60_integrated "Dialer: already final6 (md5=$have_md5), skip"
  fi
fi

# ---------------------------------------------------------------------------
# 1) 停用 LineageOS 自带对应应用（可逆，卸载模块会恢复）
# ---------------------------------------------------------------------------
: > "$MODDIR/stock-disabled.list"
for pkg in org.lineageos.etar org.lineageos.glimpse com.android.calculator2 org.lineageos.recorder; do
  if pm list packages -e | grep -qx "package:$pkg"; then
    if pm disable-user --user 0 "$pkg" >/dev/null 2>&1; then
      echo "$pkg" >> "$MODDIR/stock-disabled.list"
      log -t v60_integrated "disabled $pkg"
    fi
  else
    # 已经处于停用状态（例如被上一个模块停用过）也要记下来，卸载时才能恢复
    echo "$pkg" >> "$MODDIR/stock-disabled.list"
  fi
done

# ---------------------------------------------------------------------------
# 2) 运行时权限 / AppOps（挂载为系统应用不会自动授予运行时权限）
# ---------------------------------------------------------------------------
# LG 录音机：录音 + 通话录音需要的特权由 privapp XML 给，运行时权限这里补
for p in android.permission.RECORD_AUDIO android.permission.POST_NOTIFICATIONS \
         android.permission.READ_EXTERNAL_STORAGE android.permission.WRITE_EXTERNAL_STORAGE; do
  pm grant org.lineageos.recorder.dev "$p" >/dev/null 2>&1
done
# LG 日历
for p in android.permission.READ_CALENDAR android.permission.WRITE_CALENDAR \
         android.permission.POST_NOTIFICATIONS android.permission.READ_CONTACTS; do
  pm grant ws.xsoh.etar.debug "$p" >/dev/null 2>&1
done
appops set ws.xsoh.etar.debug SCHEDULE_EXACT_ALARM allow >/dev/null 2>&1
# LG 图库
for p in android.permission.READ_MEDIA_IMAGES android.permission.READ_MEDIA_VIDEO \
         android.permission.ACCESS_MEDIA_LOCATION android.permission.POST_NOTIFICATIONS; do
  pm grant org.lineageos.glimpse.dev "$p" >/dev/null 2>&1
done
# 小米计算器
pm grant com.android.calculator android.permission.POST_NOTIFICATIONS >/dev/null 2>&1

# ---------------------------------------------------------------------------
# 3) 按版本比对安装 payload APK（FIXED: /apk 升级后能装上）
#    仅当已装版本 != payload 版本（或解析失败/未安装）时才 pm install -r -g。
#    -r 保留应用数据；版本一致时完全不重装，避免 100MB 相机包每次开机重写。
#    期望版本记录在 payload/<apk>.version（构建期由 aapt2 提取 versionCode）。
# ---------------------------------------------------------------------------
ensure_apk() {
  _pkg="$1"
  _apk="$2"
  _label="$3"
  _want=$(cat "$MODDIR/payload/$_apk.version" 2>/dev/null)
  _have=$(dumpsys package "$_pkg" 2>/dev/null | grep -m1 'versionCode=' | sed 's/.*versionCode=//' | awk '{print $1}')
  if [ -z "$_want" ]; then
    # 没有版本记录时保守处理：直接重装，保证 payload 生效
    log -t v60_integrated "$_label: .version missing, force install"
    _have=""
  fi
  if [ -z "$_have" ] || [ "$_have" != "$_want" ]; then
    log -t v60_integrated "$_label: installed=$_have payload=$_want -> installing"
    pm install -r -g "$MODDIR/payload/$_apk" >/dev/null 2>&1
    _rc=$?
    log -t v60_integrated "$_label: pm install rc=$_rc"
  else
    log -t v60_integrated "$_label: version $_have up-to-date, skip"
  fi
}

# 小米计算器：必须用 pm install（APK 带 native 库 libUrlManager.so，
# 直接挂到 /system/app 会因为缺少 lib/arm64 目录而 dlopen 失败）
ensure_apk com.android.calculator XiaomiCalculator.apk XiaomiCalculator

# LG 相机：装成普通应用（保留数据目录，避免系统应用身份带来的权限变化）
ensure_apk com.lge.camera LGCameraApp-compat.apk LGCameraApp

# ToF 工程软件（可选，装不上不影响其它）
ensure_apk com.lge.alphadepth TimeDepthViewer-4.0.2.apk TimeDepthViewer

# ---------------------------------------------------------------------------
# 4) 如果旧 GKUI-Pack 模块还在，提示重复挂载
# ---------------------------------------------------------------------------
if [ -d /data/adb/modules/gkui-pack ] && [ ! -f /data/adb/modules/gkui-pack/disable ]; then
  log -t v60_integrated "WARNING: gkui-pack still enabled, duplicate system apps mounted"
fi

log -t v60_integrated "service.sh done"
exit 0
