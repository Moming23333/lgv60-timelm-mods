# 三个模块的待机优化版（v60 / LineageOS 23.2）

目标：**功能一条都不减，但让系统在待机时几乎感觉不到模块存在**。
对着 Magisk alpha `0972f67d-alpha`（MAGISK_VER_CODE=31100）核对过模块 API，三个包都按新版本的
执行方式调整过。

| 包 | 版本 | 原版本 |
|---|---|---|
| `lgv60-hifi-mixer-v3.5.zip` | v3.5 (35) | v3.4 (34) |
| `v60_ims_volte_v06-idle.zip` | v0.6-idle (8) | v0.5-review (7) |
| `v60_soi_hal_v010-idle.zip` | v0.10-smsfix (10) | v0.9-smsfix (9) |

安装顺序不变：先 `v60_ims_volte`（基底），再 `v60_soi_hal`，`hifi` 独立。三个可以覆盖安装，
不需要先卸载（module id 没变）。**装完重启一次**。

---

## 关键前提：alpha 31100 把 post-fs-data 变成有超时的阶段

新 magiskd 里有一条 `post-fs-data scripts blocking phase timeout`。原来两个模块的
「开机 200/240 秒还没 boot_completed 就 reboot」是靠 post-fs-data 里
`( sleep 200; ... ) &` 的后台子进程实现的 —— 这个子进程会被阶段超时连带回收：

- 坏处一：看门狗其实已经失效，你以为有兜底，其实没有。
- 坏处二：万一它侥幸活下来，就是一次没有依据的强制重启。

现在改成两段式，**不再靠定时猜**：

1. `service.sh`（late_start 阶段，没有这个超时）等 `sys.boot_completed`，600 秒还没到才 reboot；
2. 等到了就写一个 `boot_ok` 标记；
3. 下次 `post-fs-data` 读到标记 → 失败计数清零；读不到 → 说明上次没走完 → 计数 +1；
4. 连续 3 次 → `touch <module>/disable` 自禁用，并把计数归零（避免重新启用后立刻又被禁）。

这套状态机我单独跑过：首次安装 → 0，正常开机 → 0，连续卡死 3 次 → 禁用。

---

## 1. lgv60-hifi-mixer v3.5

音质相关的挂载、档位、切换判定**逐行没动**，只改「多久看一次」：

| | v3.4 | v3.5 |
|---|---|---|
| 耳机插拔检测 | 每 2 秒 `dumpsys media.audio_policy`（~130ms，持 AudioPolicy 全局锁） | 读 `/sys/class/switch/h2w/state`，微秒级 |
| 待机轮询 | 固定 2 秒，不分状态 | 没插耳机 15s / 插着不播 6s / 播放中 2s |
| 音轨采样率探测 | 插着耳机就每 2 秒 `dumpsys media.audio_flinger` | 只在 `pcm0p` 为 RUNNING 时探测 |
| 待机开销 | ≈29 次/分钟 dumpsys 打音频锁 | 4 次/分钟读一个几字节文件 |

另外三处修正：

- **通话中不重启 audioserver**（`mCallState` 非 0 或 audio mode 为 `MODE_IN_CALL`/`MODE_IN_COMMUNICATION`）。
  被推迟的那次重启会挂起，通话结束后自动补做，不会留下"挂载了但没生效"的半成品。
- **重启后 6 秒内不做拔出判定**。音频服务刚起来设备列表还没枚举，v3.4 会误判成拔出 →
  `clear + restart`，下一轮又 `apply + restart`，一次插拔能连锁三次重启。
- **单实例改校验 cmdline**。v3.4 直接 `kill` PID 文件里的旧 PID，跨重启 PID 复用会误杀无关进程。

sysfs 节点不存在、或开机交叉校验发现它与 dumpsys 不一致 → 自动退回 v3.4 的 dumpsys 路径，
日志里记 `fallback to dumpsys`；之后每 90 秒还会抽查一次，任一次不一致就永久切换。

## 2. v60_ims_volte v0.6-idle

功能没动（jar、seapp、property_contexts、mac_permissions、selector、CarrierConfig 全部原样）。

- 开机 240 秒看门狗 → 移到 `service.sh`，600 秒 + `boot_ok` 标记。
- 三段 `while n<60 + sleep 2 + su -c cmd phone` 的重试压到 10 次。原来全失败最坏要起
  **180 个 app_process**（su+sh+cmd 各一个进程），开机后几分钟 CPU 被吃掉，这就是"开机很卡"。
- `pm enable` / `pm grant` 加安装指纹标记（`/data/adb/v60_ims/prep_<fingerprint>`）。这两项一次成功
  就持久，不再每次开机重跑 8 次 app_process；换了 ROM 指纹会自动重做。
- 调用方式缓存：确认 `su` 路径可用后不再每轮先试一次直连。
- **去掉了 `updateJson`**。它是上游仓库的更新检查，留着会在上游发版时提示"更新"，
  把这里的修改覆盖掉。需要恢复的话在 `module.prop` 里加回一行即可。

## 3. v60_soi_hal v0.10-smsfix

HAL 本体、VINTF 片段、策略、重启 IMS 的流程都没动：

- 看门狗 120s → 180s；存活判定用 `pidfile + /proc/<pid>/cmdline`（O(1)），不再每轮 `ps -A` 全表扫。
- **去掉周期性 `lshal`**。lshal 会挨个向所有已注册 HAL 要接口列表，是开机后最重的一串 binder
  往返；v0.9 在注册探测循环里最多连打 26 次，现在最多 5 次，且只在启动时。
- 短信卡死检测：`logcat -s ImsWms:*` 走 logd 服务端过滤（不再 dump 500 行全量），
  并且**只认 5 分钟内还在出现的记录**。v0.9 数到 3 条就动作，而旧日志不会消失 ——
  等于不管修没修好，每 15 分钟必 `am force-stop com.lge.ims` 一次，每次都是一次基站重注册。
- 重启 IMS 有预算：每次开机最多 3 次，且**通话中一律跳过**。
- registrar 启动后校验 pid（`setsid` 可能 fork 后父进程退出，`$!` 会是死进程），错了就从
  `/proc` 认真正的那个，避免"以为死了→再起一个"叠出多个 registrar。

---

## 还没解决的（需要你在机器上确认）

这三条是逻辑上推断得出、但必须实测才能定的，不影响上面的改动：

1. SOI HAL 内部用的是 `qmi_client_send_raw_msg_sync`（同步、无线程池冗余）。如果 modem 丢一次
   响应，那一个 hwbinder 线程会永久阻塞，`com.lge.ims` 后续调用就会排队。shell 层没法给别人的
   同步调用加超时 —— 只能靠看门狗把 registrar 重起（v0.10 已把重启预算和通话保护加上）。
   复现方式：开机后 `su -c "timeout 5 lshal -i | grep soi"`，如果这条命令超时但进程还活着，
   就是卡在 QMI 上了。
2. 同一个 HAL 自己开了一个 WMS QMI client 并注册 MO SMS 回调，和 qcril 抢同一个 WMS 服务 ——
   "Prev SMS_DELIVER is not processed yet" 很可能就是这么来的。这条只能改 HAL，shell 层只能善后。
3. `telephony-common.jar` 替换 boot classpath 后，ART 会永久走 "imageless running"，
   `system_server` 和所有用到电话类的进程都解释执行 + JIT。这是 v0.6 之后**唯一还在的全局性
   性能损失**，但只要你还用这个 jar 就消不掉。如果哪天确认 VoLTE 不依赖它，把它删掉能显著改善
   整机流畅度。

## 回滚

- Magisk 里禁用/卸载对应模块，重启即恢复（三个模块都只做 overlay / bind mount，没改分区）。
- hifi 单独回系统默认：`sh /data/adb/modules/lgv60_hifi_mixer/hifi.sh off`
- 旧版 zip 保留在 `Y:\SHUAJI\v60vote\` 原处，直接重刷即可回退。
