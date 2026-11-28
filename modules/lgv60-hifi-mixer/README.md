# LGV60 HiFi Mixer v3.5

插上有线耳机才启用，采样率跟随当前曲目；拔掉立刻恢复系统默认。

设备：LG V60 ThinQ（timelm / LM-V600TM）+ LineageOS 23.2 + Magisk

---

## 行为

| 场景 | 结果 |
|---|---|
| 没插耳机 | 不介入音频通路。外放/蓝牙/通话都走系统原始 48kHz，改造挂载已卸掉；后台只剩 15 秒一次的 sysfs read |
| 插入耳机 | 媒体混音线程切到曲目的采样率（48k–384k 自动变档；44.1k 内容按 48k 出） |
| 耳机播着、换到另一种采样率的曲子 | 检测到新采样率稳定约 4 秒后立即切档，实测静音约 5 秒，播放器随后自动续播 |
| 拔出耳机 | 立即卸载改写，恢复系统默认 |

链路效果：

```
QQ 音乐音轨  176400 Hz PCM_FLOAT
      ↓
音频混音线程 176400 Hz          ← 采样率一致，不做重采样
      ↓
pcm0p        S32_LE 176400
      ↓
ESS ES9018   Hifi（拿到原生采样率）
```

## 为什么是"改混音总线"而不是"App 独占直通"

App 是否走 `AUDIO_OUTPUT_FLAG_DIRECT` 由 App 自己的 `AudioTrack` 决定，
`audio_policy_configuration.xml` 没有"按 UID 指定输出通道"这种机制，模块层无法做 App 级直通。
但采样率一致时链路上不存在重采样，"绕过 SRC"这个目的就达到了。

另外试过更优雅的做法——**新增一个只路由到耳机口的输出端口**，这样插拔就不用重启音频服务。
实测不可行：这台机器的高通 HAL 只分配了 **一个 deep-buffer 输出槽**，
第二个 deep-buffer 端口打开必失败（`openOutputWithProfileAndDevice failed to open output -19 ENODEV`），
还会让 audioserver 反复崩溃重启。所以最终采用"单端口 + 插拔时切换"的方案。

## 代价（必须知道）

- **插拔耳机、换采样率都会重启一次 audioserver，实测约 5 秒**（策略文件只在 audioserver 启动时读取，
  没有热加载接口；重启连带 `vendor.audio-hal` 冷启动，其中 audioserver 初始化就占 3.7–4.3 秒）。
  插着耳机拔掉时音乐本来就会因 `ACTION_AUDIO_BECOMING_NOISY` 暂停，所以通常无感；
  但如果**外放着音乐时插入耳机**，音乐会被打断，需要重新点播放（想避免就把 `APPLY_ON_PLUG` 设成 `idle`）。
- **44.1k 内容默认按 48k 出**（`MINRATE=48000`）：换来 CD 音质歌单里 44.1k/48k 混排不切档，
  代价是 44.1k→48k 一次非整数重采样。要严格原采样率就 `hifi.sh min 44100`，但那样两种采样率会互相切档。
- 若宁可保持连续播放也要避免断音，把 `/data/adb/hifi.conf` 里的 `SWITCH` 改成 `nice`
  （此时当前曲子保持上一档采样率，等暂停/放完才切）。
- 影响的是全局媒体混音总线，不只 QQ 音乐（此时其它 App 也按这档采样率输出）。

## v3.5 待机优化（不改任何音质行为）

v3.4 在待机时有三个持续开销，v3.5 全部去掉：

| 项 | v3.4 | v3.5 |
|---|---|---|
| 耳机插拔检测 | 每 2 秒 `dumpsys media.audio_policy`（~130ms，持 AudioPolicy 锁） | 读 `/sys/class/switch/h2w/state`（一次 read，微秒级） |
| 待机轮询间隔 | 固定 2 秒，**不分状态** | 未插耳机 15 秒 / 插着不播 6 秒 / 播放中 2 秒 |
| 音轨采样率探测 | 插着耳机就每 2 秒 `dumpsys media.audio_flinger` | 只有 `pcm0p` 处于 RUNNING 才探测 |

`dumpsys media.audio_policy` 和 `media.audio_flinger` 都要拿全局锁，v3.4 在待机时等于
**每 2 秒往音频服务里插一次 130ms 的锁**，29 次/分钟的唤醒也是待机耗电和偶发卡顿的来源。
v3.5 待机时是 4 次/分钟、每次只读一个几字节的 sysfs 文件。

另外三处修正：

- **重启 audioserver 前先判通话**（`mCallState` / audio mode 为 `MODE_IN_CALL`、
  `MODE_IN_COMMUNICATION` 就不动）。v3.4 在通话中插拔耳机或换曲会把语音通路一起拆掉。
- **重启后 6 秒内不做"拔耳机"判定**。音频服务刚起来设备列表还没枚举，v3.4 会误判成拔出 →
  `clear + restart`，下一轮又检测到耳机 → `apply + restart`，一次插拔能连锁三次重启。
- **单实例保护改校验 cmdline**。v3.4 直接 `kill` PID 文件里的旧 PID，跨重启 PID 复用时会
  以 root 杀掉一个无关进程。

sysfs 节点不存在、或开机交叉校验发现它与 dumpsys 不一致时，会自动退回 v3.4 的 dumpsys 路径，
并在日志里记一行 `fallback to dumpsys`；此后每 90 秒还会抽查一次，任一次不一致就永久切换。

## 安装

```
adb push lgv60-hifi-mixer-v3.5.zip /data/local/tmp/
adb shell su -c "magisk --install-module /data/local/tmp/lgv60-hifi-mixer-v3.5.zip"
```

重启后守护进程自动接管（开机后约 10 秒开始工作）。

## 使用

```sh
sh /data/adb/modules/lgv60_hifi_mixer/hifi.sh status        # 状态 + 实时链路
sh /data/adb/modules/lgv60_hifi_mixer/hifi.sh auto          # 跟随曲目采样率（默认）
sh /data/adb/modules/lgv60_hifi_mixer/hifi.sh fixed 192000  # 固定一档
sh /data/adb/modules/lgv60_hifi_mixer/hifi.sh off           # 完全关闭，回系统默认
sh /data/adb/modules/lgv60_hifi_mixer/hifi.sh on
sh /data/adb/modules/lgv60_hifi_mixer/hifi.sh fmt 824       # float | 824 | p32
sh /data/adb/modules/lgv60_hifi_mixer/hifi.sh mode fast     # fast(准确优先) | nice(静默优先)
sh /data/adb/modules/lgv60_hifi_mixer/hifi.sh list
```

配置：`/data/adb/hifi.conf`，日志：`/data/adb/hifi.log`

## 自己验证

```sh
su -c "cat /proc/asound/card0/pcm0p/sub0/hw_params"
```

拨掉耳机应看到 `S16_LE / 48000`；插上耳机播放 hi-res 后应看到 `S32_LE / 176400`（或与曲目一致）。


## v3.1 修掉的三个问题

这三个都是实测踩出来的，不是假想：

**1. 降级后误判死锁（最严重）。** `track_rate()` 原本只在 `AUDIO_OUTPUT_FLAG_DEEP_BUFFER`
那条线程下找音轨。但换到更高采样率的曲子时，上一首的 deep_buffer 输出还占着唯一的槽位，
新速率开不出来，音轨会被 APM 挤到 48k 的 primary 线程上。此时只在 deep_buffer 下找就会读到空，
兜底逻辑于是退回"当前档位"，守护进程永远认为"不需要切"——**卡在旧档位再也回不来**，
hi-res 内容一直被降到 48k。现在同时探测 deep_buffer 和 primary 两种线程，并在发现音轨
落在 primary 时不等二次确认、立即重新挂载。

**2. 开机误判导致来回挂载。** 音频服务刚启动时 `dumpsys media.audio_policy` 的设备列表还没
枚举出来，看起来就像"没插耳机"，于是刚挂上就 `revert to stock`，接着又 `apply`，白重启两次
音频服务。现在加了两道防线：`audioserver` 不是 running 就跳过本轮；拔耳机要连续两次确认
才真恢复。实测开机日志从 `apply → revert → apply` 收敛成只有一次 `apply`。

**3. 检测间隔可配。** 新增 `POLL`（默认 2 秒）。之前固定 5 秒，切歌后要等 5 秒才切档，
这段时间听的是 48k 版本。单轮 dumpsys 实测约 130ms（flinger 41ms + policy 90ms），
2 秒一轮约 6% 单核占用，换来切歌后等 48k 的时间从 5 秒缩到 2 秒。

## 一个试过但不可行的做法

把 `deep_buffer` 的 profile 一次声明多个采样率，理论上能让 AudioFlinger 直接按曲目开不同速率、
连重启都不需要。实测前半段成立：单一 44.1k 曲目确实以 44100 打开（把 48000 写在列表首位也一样）。
但**跨采样率切歌会掉到 48k**：上一首的 deep_buffer 输出仍占着唯一的槽位，新速率开不出来，
APM 就退回到 48kHz 的 primary 输出——hi-res 内容反而被降到 48k。所以没有采用。

## 支持的采样率

48000 88200 96000 176400 192000 352800 384000

低于最低档的一律抬到 `MINRATE`（默认 48000）：44100、32000、22050 等全部按 48k 出，
所以 44.1k 与 48k 曲目共用同一个档位，歌单里混排不会来回切。
（64000 归 96000，128000 归 192000）

改最低档：`hifi.sh min 44100` 恢复严格原采样率，`hifi.sh min 48000` 回到默认。

## 回滚

- `hifi.sh off`，或 Magisk 里停用/卸载模块
- 模块只做 bind mount，`/vendor` 里的原始文件从未被修改；重启即彻底还原
