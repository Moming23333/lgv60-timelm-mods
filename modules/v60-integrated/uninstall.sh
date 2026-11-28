#!/system/bin/sh
# 卸载模块时把被停用的 LineageOS 应用恢复回来
MODDIR=${0%/*}
PATH=/system/bin:/system/xbin:$PATH

if [ -f "$MODDIR/stock-disabled.list" ]; then
  while read -r pkg; do
    [ -n "$pkg" ] || continue
    pm enable --user 0 "$pkg" >/dev/null 2>&1
  done < "$MODDIR/stock-disabled.list"
fi

exit 0
