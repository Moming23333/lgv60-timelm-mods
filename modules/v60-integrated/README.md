# v60_integrated — LG V60 整合包

把 LineageOS 上缺失/不好用的原厂应用一次性补齐，并停用 LineageOS 自带的对应应用。

- **设备**：LG V60 (timelm) + LineageOS 23.2
- **版本**：1.3.7-callfix (20)
- **模块 id**：`v60_integrated`


## 1.3.7-callfix 更新（拨号器归属地显示）

| 场景 | 小窗 | 全屏大字 | 全屏小字 |
|---|---|---|---|
| 陌生号码 | `地区·号码` / 来电 | 号码 | 归属地（省 + 运营商） |
| 通讯录号码 | 联系人名 / 来电 | 联系人名 | 号码标签 + 号码（原生） |

通话记录：标题 `地区·号码`，第二行 `归属地, 时间`。

要点：
- 归属地来自模块内置离线号段库 `assets/phone2503.dat`（约 4.6 MB），不联网；
- 修复了「来电只显示本机号码」「通话记录号码被归属地顶掉」两个老问题；
- 只通过模块覆盖 `/product/priv-app/Dialer/Dialer.apk`，不改系统分区；
- 刷入后**必须重启**（热替换 APK 会让系统通知图标缓存失效）。

## 装了什么

| 应用 | 包名 | 安装方式 | 说明 |
|---|---|---|---|
| LG 相机 9.91.3 | `com.lge.camera` | `pm install -r -g` | 已打 LineageOS 兼容补丁的构建；装成普通应用以保留数据目录、避免系统应用身份带来的权限变化 |
| LG 录音机 | `org.lineageos.recorder.dev` | priv-app 挂载 | 带 `CAPTURE_AUDIO_OUTPUT`，支持**通话录音**；权限 XML 一并挂载 |
| LG 日历 | `ws.xsoh.etar.debug` | 挂载 | 沿用 Etar 包名 |
| LG 图库 | `org.lineageos.glimpse.dev` | 挂载 | 沿用 Glimpse 包名 |
| 小米计算器 | `com.android.calculator` | `pm install -r -g` | 带 native 库 `libUrlManager.so`，必须走 `pm install`，直接挂到 `/system/app` 会因缺少 `lib/arm64` 而 `dlopen` 失败 |
| 拨号器（改） | `com.android.dialer` | **就地覆盖** `/product/priv-app/Dialer/Dialer.apk` | 新增国内号码归属地查询（内置离线号段库）；来电全屏大字=号码、小字=归属地，小窗与通话记录显示 `地区·号码` |
| ToF 工程软件（可选） | `com.lge.alphadepth` | `pm install` | `TimeDepthViewer`，装不上不影响其它 |

同时**停用** LineageOS 自带的对应应用（可逆，记录在 `stock-disabled.list`）：
`org.lineageos.etar`、`org.lineageos.glimpse`、`com.android.calculator2`、`org.lineageos.recorder`。

## 三个容易踩的坑（都在代码里处理了）

**1. 拨号器不能被 magic mount 覆盖。**
Magisk 的 magic mount 在本机不会为 `/product/priv-app` 建 tmpfs 覆盖（实测只有 `/system/app`、
`/system/priv-app` 等被覆盖，`/product` 下仍是原版），所以模块里的 `product/priv-app/Dialer/Dialer.apk`
不会被系统看到。改成在 `late_start` 就地覆盖，并且要满足两点：

- `post-fs-data` 阶段 `/product` 仍受 dm-verity 保护，`remount rw` 直接失败；
- Magisk 脚本自身所在的 SELinux 域 `remount /product` 会 `Permission denied`，**必须显式 `su -c`**。

覆盖前会把原厂 APK 备份到模块目录 `Dialer.stock.apk`；就地覆盖失败则退回 `pm install -r -g`。

**2. APK 只在版本变化时才重装。**
100 MB 的相机包如果每次开机都 `pm install`，开机会明显变慢。现在用 `payload/<apk>.version`
（构建期由 `aapt2` 提取的 versionCode）与 `dumpsys package` 的已装版本比对，一致就完全跳过。

**3. 相机 aux 属性有 92 字节上限。**
`vendor.camera.aux.packagelist` 是 92 字节的属性，超了会被静默截断。当前值
`com.lge.camera,com.lge.alphadepth,org.lineageos.aperture` 刚好够用，再加包名要自己算长度。
另外补了 EA40g 原厂 vendor 上有、LineageOS 上缺的几个 flag：
`ro.vendor.lge.expose_tof_sensor`、`ro.vendor.lge.logical.camera`、`ro.vendor.lge.aux.camera`、
`ro.vendor.lge.physical.camera`，并建好 ToF 工作目录 `/mnt/vendor/persist-lg/tof`（属主 `cameraserver:audio`）。

## 防 bootloop

`post-fs-data.sh` 每次开机先建 `.boot_flag`；`service.sh` 等到 `sys.boot_completed=1` 且再等 12 秒后
才删掉这个标记。如果上一次开机卡在开机动画（标记还在），本次开机就 `touch disable` 自动停用模块，
日志写进 `last_boot.log`。

> 早先的写法是 `service.sh` 一开始就删标记，等于「卡在开机动画时标记也没了」，下一次开机检测不到失败，
> 会一直卡下去。现在只在确认这次开机真的完成之后才清标记。

## 关于 APK 不在仓库里

`payload/*.apk` 与 `system/**/*.apk` **没有**提交到本仓库（100 MB 的相机包超出 GitHub 单文件限制，
且属第三方作品）。仓库里保留脚本、privapp 权限 XML 与 `.version` 版本号，方便你换成自己的 APK 重新打包：

```sh
# 把 APK 按原路径放回去，再打包
cp /path/to/LGCameraApp-compat.apk  modules/v60-integrated/payload/
cp /path/to/XiaomiCalculator.apk    modules/v60-integrated/payload/
cp /path/to/TimeDepthViewer-4.0.2.apk modules/v60-integrated/payload/
cp /path/to/Dialer.apk              modules/v60-integrated/product/priv-app/Dialer/
cp /path/to/GKUICalendar.apk        modules/v60-integrated/system/app/GKUICalendar/
cp /path/to/GKUIPhotos.apk          modules/v60-integrated/system/app/GKUIPhotos/
cp /path/to/GKUIRecorder.apk        modules/v60-integrated/system/priv-app/GKUIRecorder/
./tools/pack.sh modules/v60-integrated
```

完整 zip 见 [Releases](../../../releases)。

## 安装与回滚

- Magisk 里刷入 → 重启。首次开机会在 `late_start` 之后逐个装应用（约 10–30 秒），相机会在后台重装一次。
- 卸载时 `uninstall.sh` 会把 `stock-disabled.list` 里的 LineageOS 应用重新 `pm enable`。
- 拨号器若要还原原厂版本：把模块目录下的 `Dialer.stock.apk` 覆盖回 `/product/priv-app/Dialer/Dialer.apk`。

日志：`logcat -s v60_integrated`，或 `adb logcat | grep v60_integrated`。
