#!/system/bin/sh
# post-fs-data: camera properties + bootloop guard
MODDIR=${0%/*}

# --- bootloop guard (same idea as GKUI-Pack) -------------------------------
if [ -f "$MODDIR/.boot_flag" ]; then
  touch "$MODDIR/disable"
  echo "$(date '+%F %T') boot did not finish last time -> module disabled" >> "$MODDIR/last_boot.log" 2>/dev/null
  exit 0
fi
touch "$MODDIR/.boot_flag"

# --- LG auxiliary camera whitelist (92 byte property limit!) ----------------
AUX_LIST="com.lge.camera,com.lge.alphadepth,org.lineageos.aperture"
resetprop -n vendor.camera.aux.packagelist "$AUX_LIST" 2>/dev/null
[ "$(getprop vendor.camera.aux.packagelist)" = "$AUX_LIST" ] || \
  setprop vendor.camera.aux.packagelist "$AUX_LIST" 2>/dev/null

# --- vendor flags present on the EA40g stock vendor, missing on LineageOS ---
resetprop -n ro.vendor.lge.expose_tof_sensor 1
resetprop -n ro.vendor.lge.logical.camera 2
resetprop -n ro.vendor.lge.aux.camera 2
resetprop -n ro.vendor.lge.physical.camera 5

# --- ToF working directory -------------------------------------------------
mkdir -p /mnt/vendor/persist-lg/tof 2>/dev/null
chown cameraserver:audio /mnt/vendor/persist-lg/tof 2>/dev/null
chmod 0775 /mnt/vendor/persist-lg/tof 2>/dev/null

# NOTE: The Dialer in-place update lives in service.sh (late_start).
# In post-fs-data, /product is still dm-verity protected and remount rw fails
# with "Permission denied" (verified on device); by late_start it succeeds.

exit 0
