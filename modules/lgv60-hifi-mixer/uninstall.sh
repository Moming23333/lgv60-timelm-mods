#!/system/bin/sh
TARGET=/vendor/etc/audio_policy_configuration.xml

for _p in $(pgrep -f "lgv60_hifi_mixer/service.sh" 2>/dev/null); do
  grep -qa "lgv60_hifi_mixer/service.sh" "/proc/$_p/cmdline" 2>/dev/null && kill "$_p" 2>/dev/null
done

# 之前可能叠了多层 bind（umount 失败时 mount --bind 会叠加），逐层卸干净，
# 否则重启前系统还挂着一份魔改策略，拔耳机后表现为无声。
_n=0
while mount 2>/dev/null | grep -q " on $TARGET "; do
  umount "$TARGET" 2>/dev/null || break
  _n=$((_n + 1))
  [ "$_n" -ge 4 ] && break
done

rm -f /data/adb/hifi.conf /data/adb/hifi.log /data/adb/hifi.state /data/adb/hifi.pid
