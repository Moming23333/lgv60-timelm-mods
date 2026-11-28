#!/system/bin/sh
# ============================================================
# 模块配置文件（针对 LG V60 / timelm / LineageOS 23.2 真机实测定制）
# 修改后重启生效
# ============================================================

# 核心：强制框架 USB 网络共享使用的 function
#   0 = RNDIS（实测可用，默认）—— LG 原厂 0x1004/0x61d9，电脑免驱
#   1 = NCM（LineageOS 默认，用户反馈"用不了"）
# 原理：设置 tether_force_usb_functions 覆盖 vendor overlay 的 NCM 默认值，
#       让 tethering 服务原生走 RNDIS 并自动完成 IP/DHCP/NAT/IPA 配置。
USB_TETHER_FUNC=0

# 是否启用后台守护（状态监控 + 防止设置被 ROM 重置 + 极端情况兜底）
ENABLE_MONITOR=1

# 守护轮询间隔（秒）
POLL_INTERVAL=1

# 最后的兜底：底层若被设成 ncm，是否强制改写为 rndis,adb
# 正常走 USB_TETHER_FUNC=0 后框架直接用 rndis，此项很少触发
FORCE_RNDIS=1
RNDIS_CONFIG="rndis,adb"

# 极端兜底：tethering 服务确实没给 rndis0 配 IP 时，是否手动补 IP + NAT
# 实测原生 RNDIS 流程下系统会自动配好，无需开启；保持 0 避免冲突
ENABLE_NAT_FALLBACK=0
RNDIS_IP="192.168.42.129/24"
UPSTREAM_IFACE=""      # 留空=自动检测默认出口网卡
