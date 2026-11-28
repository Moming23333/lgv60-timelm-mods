# payload/

这个目录放**不在 Git 仓库里**的 APK。模块运行时会按 `payload/<apk>.version` 记录的 versionCode
与已装版本比对，不一致才 `pm install -r -g`。

| 文件 | 包名 | 期望 versionCode |
|---|---|---|
| `LGCameraApp-compat.apk` | `com.lge.camera` | 见 `.version` |
| `XiaomiCalculator.apk` | `com.android.calculator` | 见 `.version` |
| `TimeDepthViewer-4.0.2.apk` | `com.lge.alphadepth` | 见 `.version` |

仓库里只保留了 `*.apk.version`。要重新打包，把对应 APK 按原文件名放回本目录，再执行：

```sh
./tools/pack.sh modules/v60-integrated
```

`*.version` 不匹配新 APK 时，`service.sh` 会拿 `dumpsys package` 的已装版本和它比对 ——
两者不一致就会重装，所以换 APK 后请同步更新 `.version`（值取 `aapt2 dump badging <apk> | grep versionCode`
的数字部分），否则可能每次开机都重装一次。
