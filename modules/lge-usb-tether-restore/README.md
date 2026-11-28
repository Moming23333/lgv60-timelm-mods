# LG USB 网络共享恢复模块（NCM → RNDIS）v3.0

针对 **LG V60（LM-V600 / timelm）+ LineageOS 23.2（Android 16）** 真机实测定制，把 USB 网络共享从 LineageOS 默认的 **NCM** 改成 **LG 原厂 RNDIS**，电脑免驱、稳定联网。Systemless / Magisk。

## 效果（真机端到端验证）

| 项目 | LineageOS 默认（用不了） | 本模块（已验证可上网） |
|------|---------------|-----------|
| USB function | `ncm` | `rndis` |
| `sys.usb.config` | `ncm,adb` | `rndis,adb` |
| Gadget f1 | `ncm.0` | `gsi.rndis` |
| 网卡 | `usb0` | `rndis0` |
| VID/PID | `05C6:908C`（高通） | `1004:61D9`（LG 原厂） |
| IP / DHCP / NAT / IPA | ✗ 不配置 | ✓ 系统自动配置 |
| 电脑 | "未识别的网络" | 自动拿到 IP，ping 8.8.8.8 与 HTTP 正常 |
| ADB | 保留 | 保留（实测不掉线） |

## 根因与真正解法（重要）

排查过程发现两个层次的问题：

1. **表层**：只把底层 `sys.usb.config` 改成 `rndis,adb`，虽然 rndis0 网卡出现了、DHCP 甚至能通过，但**单播数据不通**（ping 不通）——因为高通平台的 `gsi.rndis` 走 IPA 硬件数据通道，必须由 **tethering 服务**通过 HAL 激活，手动 setprop 绕不过这一步。
2. **根因**：LG 的 `NcmTetheringOverlay.apk` 把 `config_tether_usb_functions=1`（NCM），所以框架的 USB 网络共享只走 NCM，`svc usb setFunctions rndis,adb` 会被拒绝。

**真正的解法**：Android 的 `TetheringConfiguration` 支持用 Settings key 覆盖：

```
settings put global tether_force_usb_functions 0    # 0=RNDIS, 1=NCM
```

设为 0 后，框架**原生**走 RNDIS 流程：自动调用 `setCurrentFunctions(FUNCTION_RNDIS)`、识别 rndis0、下发 IP、启动 dnsmasq、配好 NAT 与 IPA 数据通道。这是 v3.0 的核心，v2.0 单纯"拦截改 config"不够。

## 安装

1. 手机已 root 且装有 **Magisk v21+**。
2. Magisk App → 模块 → 从本地安装 → 选择 `LGE_USB_Tether_Restore.zip`。
3. 重启（开机后 `service.sh` 会自动设置 `tether_force_usb_functions=0`）。
4. 插 USB 数据线，在「设置 → 热点和网络共享 → USB 网络共享」打开开关。
5. 电脑上等待自动获取 IP（若没有，执行 `ipconfig /renew`）。

验证（root shell）：
```
settings get global tether_force_usb_functions   # 应为 0
svc usb getFunctions                             # 应为 rndis
ip -4 addr show rndis0                           # 应有 10.x.x.x 之类的 IP
ps -A | grep dnsmasq                             # 应有 dns_tether 进程
```

> 不改动 system 分区，可正常 OTA / 卸载。

## 配置项（可选）

编辑 `/data/adb/modules/lge_usb_tether_restore/config.sh`：

| 项 | 默认 | 说明 |
|----|------|------|
| `USB_TETHER_FUNC` | 0 | **核心**：0=RNDIS（实测可用），1=NCM（原生但用户反馈不可用） |
| `ENABLE_MONITOR` | 1 | 守护：每分钟复核设置防止 ROM 重置 + 状态日志 |
| `POLL_INTERVAL` | 1 | 守护轮询间隔（秒） |
| `FORCE_RNDIS` | 1 | 兜底：底层被设成 ncm 时改写为 rndis,adb |
| `RNDIS_CONFIG` | `rndis,adb` | 保留 ADB，实测不掉线 |
| `ENABLE_NAT_FALLBACK` | 0 | 极端兜底：系统确实没配 IP 时手动补 NAT。**正常无需开启** |

改完重启生效。

## 排查

```
sh /data/adb/modules/lge_usb_tether_restore/scripts/diagnose.sh
```

生成的 `/sdcard/lge_usb_tether_diag.txt` 含机型、内核、Gadget 配置、日志，可据此进一步适配。

日志：
- `/data/adb/lge_usb_tether_restore/boot.log`
- `/data/adb/lge_usb_tether_restore/tether.log`

## 卸载

Magisk App → 模块 → 取消启用 / 删除，重启即可（清理日志目录，不留系统残留）。
注意：卸载后 `tether_force_usb_functions=0` 仍会保留，如需完全还原执行：
```
settings delete global tether_force_usb_functions
```

## 风险提示

- 绕过运营商 tethering 限制请遵守当地法规与运营商合约。
- `USB_TETHER_FUNC=0` 改变了 USB 共享协议，个别只认 NCM 的电脑可能反而需要设回 1。
- `ENABLE_NAT_FALLBACK` 属非常规手段，仅在理解后果时开启。
