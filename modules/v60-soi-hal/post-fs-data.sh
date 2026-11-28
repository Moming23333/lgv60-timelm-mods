#!/system/bin/sh
# v0.10: post-fs-data 只做两件事 —— 判定上一次启动是否走完（决定要不要自禁用）、relabel。
#
# 为什么把看门狗搬走：v0.9 在这里挂了一个 "( sleep 200; 没 boot_completed 就 reboot ) &"。
# 新版 Magisk（alpha 31100 起）对 post-fs-data 的阻塞阶段有超时，这个后台子进程会被
# 连带回收，等于「既不管用、又可能在它侥幸活着时误触发一次重启」。
# 现在改由 service.sh 在 late_start 阶段等 boot_completed（那里没有该超时），
# 并只用 boot_ok 标记来计数失败次数 —— 不再靠「200 秒还没开机完」猜。

MODDIR=${0%/*}
S=/data/soi
LOG=/data/local/tmp/soi_boot.log
mkdir -p $S
exec >> $LOG 2>&1
echo "=== post-fs-data $(date) ==="

F=$(cat $S/fails 2>/dev/null)
case "$F" in ''|*[!0-9]*) F=0 ;; esac

if [ ! -f $S/fails ]; then
  # 首次安装：没有历史可判，从 0 开始
  F=0
  rm -f $S/boot_ok
  echo "first run"
elif [ -f $S/boot_ok ]; then
  rm -f $S/boot_ok
  F=0
  echo "previous boot reached boot_completed"
else
  F=$((F + 1))
  echo "previous boot did not reach boot_completed (fails=$F)"
fi
echo $F > $S/fails

if [ "$F" -ge 3 ]; then
  echo 0 > $S/fails
  touch $MODDIR/disable
  echo "bootloop guard: 3 failed boots, module disabled for next boot"
  exit 0
fi

chcon -R u:object_r:vendor_file:s0 "$MODDIR/system/vendor/lib64" "$MODDIR/system/vendor/bin" 2>/dev/null
chcon u:object_r:vendor_configs_file:s0 "$MODDIR/system/vendor/etc/vintf/manifest/vendor.lge.hardware.soi.xml" 2>/dev/null
echo "relabel done"
exit 0
