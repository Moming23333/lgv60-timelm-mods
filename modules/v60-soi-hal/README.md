# v60_soi_hal — LG SOI HAL（修 IMS 短信）

装回 LG 原厂的 `vendor.lge.hardware.soi@1.0::ISoi/default` HAL，让 LineageOS 上的 LG IMS 能正常收发短信。

- **设备**：LG V60 (timelm) + LineageOS 23.2 + Magisk alpha 31100
- **版本**：v0.10-smsfix (10)
- **模块 id**：`v60_soi_hal`

## 为什么需要它

LG 的 `com.lge.ims` 在收发短信时会调用 `vendor.lge.hardware.soi@1.0`（SOI = SMS Over IMS 相关服务）通过
hwbinder 拿 QMI WMS 通道，这个 HAL 在 LineageOS 上不存在，于是短信通路直接断掉，典型症状是
`Prev SMS_DELIVER is not processed yet` 之后消息永久排队。

## 做法（三段，缺一不可）

1. **静态 overlay（post-fs-data）**：把原厂 VINTF device-manifest 片段、`liblgesoi-impl.so`、
   `vendor.lge.hardware.soi@1.0.so`、`vendor.lge.hardware.soi@1.0-service` 放进 `/vendor`，
   **必须早于 hwservicemanager 解析 VINTF**，所以只能在 `post-fs-data` 做，并对文件 relabel
   （`vendor_file` / `vendor_configs_file`）。
2. **SELinux（late_start）**：`magiskpolicy --live --apply soipolicy.txt` 打一整套
   `hal_soi_default` 域策略，放通 `hal_soi_default` ↔ `vendor_qtelephony`（LG IMS 的运行域）的 binder 调用、
   `hwservicemanager` 的 `hwservice_manager find`，以及 registrar 在 `magisk` 域下注册服务的权限。
3. **拉起 registrar（late_start）**：以 passthrough 模式启动 `vendor.lge.hardware.soi@1.0-service`
   （`LD_LIBRARY_PATH=/vendor/lib64:...`），用 `lshal` 确认已注册，然后重启一次 `com.lge.ims`
   （`am start-service`，不用 `start-foreground-service` —— LG 服务不及时 `startForeground` 会 ANR）。

## v0.10 的待机优化

| 项 | v0.9 | v0.10 |
|---|---|---|
| 看门狗周期 | 120 s | 180 s |
| 存活判定 | 每轮 `ps -A` 全表扫描 | `pidfile` + `/proc/<pid>/cmdline`（O(1) 读文件） |
| 周期性 `lshal` | 探测循环里最多连打 26 次 | 只在启动时最多 5 次 |
| 短信卡死检测 | dump 500 行 logcat，数到 3 条就动手 | `logcat -s ImsWms:*` 走 logd 服务端过滤，且**只认 5 分钟内还在出现的记录** |
| 重启 IMS | 无上限（每 125 s 一轮） | 每次开机最多 3 次，且通话中一律跳过 |
| 开机看门狗 | 在 `post-fs-data` 里 `( sleep 200; reboot ) &` | 搬到 `late_start`，用 `boot_ok` 标记记账 |

`post-fs-data` 的阻塞阶段从 Magisk alpha 31100 起有超时，放后台子进程当看门狗会被连带回收 ——
既不管用，还可能误触发一次重启。现在改成「`service.sh` 等 `boot_completed`（600 s）→ 写 `boot_ok` →
下次 `post-fs-data` 读到标记就清零失败计数」，连续 3 次读不到标记就 `touch disable` 自禁用。

## 依赖与安装

- 建议先装 **`v60_ims_volte`**（IMS 基底，另一个模块，不在本仓库），再装本模块。
- 支持覆盖安装，不用先卸载（module id 没变）。装完重启。

## 验证

```sh
su -c "lshal -i | grep soi"                    # 应看到 vendor.lge.hardware.soi@1.0::ISoi/default
su -c "cat /data/local/tmp/soi_service.log"     # 启动/策略/注册结果
su -c "cat /data/local/tmp/soi_boot.log"        # post-fs-data 阶段的失败计数与 relabel
su -c "cat /data/soi/fails; cat /data/soi/ims_restarts"
```

已知局限（需要实机确认，属 HAL 内部问题，shell 层只能善后）：

- HAL 内部用 `qmi_client_send_raw_msg_sync`（同步、无超时）。modem 丢一次响应就会永久阻塞一个
  hwbinder 线程，只能靠看门狗重启 registrar。复现：`su -c "timeout 5 lshal -i | grep soi"`，
  命令超时但进程还活着 = 卡在 QMI 上。
- HAL 自己开了一个 WMS QMI client 并注册 MO SMS 回调，与 qcril 抢同一个 WMS 服务，
  这正是 `Prev SMS_DELIVER is not processed yet` 的根因；这条只能改 HAL。

## 回滚

Magisk 里停用/卸载 → 重启。模块只做 overlay（`/vendor` 原文件未被修改）+ live policy（重启即失效）。
