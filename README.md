# wasmdroid（HarmonyOS HAP）

把 [wasmdroid](https://github.com/Aditya1404Sal/wasmdroid) 的 Android 17（LineageOS 24）WebAssembly 虚拟机装进鸿蒙应用。默认所有大文件都打进 HAP：**首次打开不用联网下载，之后每次启动也不重复下载**；右上角保留「在线版」用于需要 Android 15/16/17、虚拟机内联网的完整功能。

包名：`com.yg.wasmdroid` · 版本：`1.0.2` · 应用名：`wasmdroid 本地版`

## 已经做了什么

| 能力 | 说明 |
|---|---|
| 完全本地化 | 页面、`unkernel` wasm/kernel、Android 17 系统镜像、1080p 4CPU/8CPU 手机快照全部内嵌 `rawfile` |
| 不再重复下载 | 内嵌 1.59 GB 资源由进程内 HTTP 服务器按 Range 流式读取；原页面写入 OPFS 的 Android 用户数据跨启动保留，不自动清缓存 |
| 本地文件服务器 | ArkTS `TCPSocketServer` 只监听 `127.0.0.1:8497`，白名单路径映射到 rawfile，支持 Range / HEAD / 206，响应带 COOP/COEP/CORP（满足 SharedArrayBuffer 的跨源隔离要求） |
| Android UA 修正 | 解决 wasmdroid issue #3：鸿蒙触屏设备 UA 不含 Android 会被误判成 iPhone/iPad；这里注入 Android Chrome UA，同时避开 in-app browser 检测 |
| APK 文件选择 | 接管 ArkWeb `onShowFileSelector`，用系统文件选择器选 `.apk/.xapk/.apks/.apkm` 交给页面 |
| 离线/在线双模式 | 默认离线本地模式；顶端「在线」加载 wasmdroid.dev，在线模式同样复用 OPFS，正常使用后不会反复下载 |
| Web 内核固定 | 启动时调用 `setActiveWebEngineVersion(ARKWEB_EVERGREEN)` 选系统最新常青内核，HarmonyOS 7 上即 M144；旧内核 M132 没有 JSPI。应用名已改为 `wasmdroid` |
| 亮屏 | 前台运行时保持屏幕常亮，避免 Android 冷启动/恢复时熄屏 |
| 自检提示 | 页面加载后检查 JSPI、WebGL2、crossOriginIsolated，内核不满足时在顶部给出原因 |
| 资源精简 | 只打包 1080p 的 4/8 CPU 快照；移除 1440p 清单，页面自动隐藏 1440p 选项，避免点到缺失资源 |
| 明文 HTTP 放行 | `network_config.json` 中给 ArkWeb 打开明文开关并仅对 127.0.0.1/localhost 放行。HarmonyOS 7 的 ArkWeb 默认拒绝 http 明文，少了这份配置本地页会直接 ERR_CLEARTEXT_NOT_PERMITTED |

### 本地模式与在线模式

| | 本地离线 | 在线完整版 |
|---|---|---|
| Android 版本 | 17（LineageOS 24） | 15 / 16 / 17 |
| 页面/镜像来源 | HAP 内置，无需下载 | wasmdroid.dev（OPFS 缓存） |
| 虚拟机内互联网 | 无（未内置 Wisp 中继） | 有（wasmdroid 公共中继） |
| 文件导出/下载 | 不支持，请用在线版页面或系统浏览器 | 受 ArkWeb 下载委托限制，建议导出时用系统浏览器打开 wasmdroid.dev |
| APK 导入 | 支持系统文件选择器 | 支持 |

> 本地模式故意不实现 Wisp 中继：中继需要 WebSocket 服务器和公网 TCP 转发，超出离线包的范围。Android 系统本身可离线运行，APK 可离线安装；需要虚拟机内联网时切「在线版」。

## 环境要求

- **HarmonyOS 7.0 及以上**（ArkWeb 默认 Chromium M144）。wasmdroid 依赖 JSPI（`WebAssembly.Suspending` / `WebAssembly.promising`），该特性 Chromium 137 才默认开启；HarmonyOS 6.x 的 ArkWeb M132 不满足，页面会显示不兼容原因。
- WebGL2 + 可用图形加速；建议 8GB 及以上内存。Android 虚拟手机固定占用约 2GB 内存，ArkWeb 自身内存另算。
- 仅支持 arm64 的 Android APK。
- HAP 未签名；真机安装需用登记了该设备 UDID 的调试证书/profile 签名。

## 安装

产物是未签名 HAP，推荐在自己的电脑上用 DevEco 的 `hap-sign-tool.jar` 签名（p12/cer/p7b 必须与 `com.yg.wasmdroid` 匹配），然后：

```bash
hdc install -r wasmdroid-1.0.2-signed.hap
```

没有现成 profile 时，在 AGC 新建包名 `com.yg.wasmdroid` 的应用，生成调试证书/profile 并登记设备 UDID。签名命令模板：

```bash
java -jar hap-sign-tool.jar sign-app -mode localSign -signAlg SHA256withECDSA \
  -keyAlias KEY_ALIAS -keystoreFile APP.p12 -keyPwd KEY_PWD -keystorePwd STORE_PWD \
  -appCertFile APP.cer -profileFile APP.p7b \
  -inFile wasmdroid-1.0.2-unsigned.hap -outFile wasmdroid-1.0.2-signed.hap
```

## 目录

```
wasmdroid-hap/
├── AppScope/                         # 包名、图标、应用名
├── entry/src/main/
│   ├── module.json5                  # INTERNET 权限 + EntryAbility
│   ├── ets/entryability/EntryAbility.ets   # 窗口、亮屏
│   ├── ets/pages/Index.ets           # 顶栏、WebView、文件选择、自检
│   ├── ets/common/LocalServer.ets    # 127.0.0.1:8497 静态服务器
│   └── resources/rawfile/web/        # 占位页；CI 用真实页面替换
├── .github/workflows/build.yml       # 下载资源 → 编译 → 发 Release（公开资源，无需华为账号）
└── scripts/build-local.sh            # 本机已有 DevEco/hvigor 时的一键构建
```

## 自己构建

GitHub Actions（仓库需开启 Actions，public 仓库不消耗私有分钟数）：

1. 新建 Release tag（默认 `v1.0.0`）。
2. Actions → `wasmdroid-hap` → Run workflow。
3. 输入 `bundle=1`（或 `0` 只检查代码能编译），运行约 10–30 分钟，产物在 Release 的 `wasmdroid-1.0.2-unsigned.hap`（大包 1.5GB 级，首次上传耗时较长）。

本机 DevEco/hvigor 环境：

```bash
./scripts/build-local.sh              # 自动下载并校验 wasmdroid v0.0.1 资源，编译 HAP
# 或已有资源时：
./scripts/build-local.sh --no-assets
```

脚本默认只设置工程目录和调用 `hvigorw assembleHap`，不替你签名。

## 体积与来源

- 上游 wasmdroid：MIT，`v0.0.1` Release（[仓库](https://github.com/Aditya1404Sal/wasmdroid)、[Release](https://github.com/Aditya1404Sal/wasmdroid/releases/tag/v0.0.1)）。
- 内置：`wasmdroid-page.zip`（15 MB，页面+wasm）、`android-25b3694716302df8.erofs`（983 MB）、1080p 4CPU/8CPU 的 `home.kwsnap.gz` 与 `data.kwsparse.gz`（约 594 MB）。
- 上游 SHA-256 在 CI 中逐个校验；原始许可证见 `LICENSE` 与 `entry/src/main/resources/rawfile/web/licenses.md`。

## 调研到但未默认加入 / 后续方向

- 上游 issue #6（[多实例](https://github.com/Aditya1404Sal/wasmdroid/issues/6)）：需要两套独立 OPFS + 内存，HAP 版本当前保持单实例，避免 2GB×N 内存压力。
- 上游 issue #4（[自动化 API](https://github.com/Aditya1404Sal/wasmdroid/issues/4)）：wasmdroid 后续会提供云端代理测试接口；本地版已在页面里保留 `console`/调试能力，等上游稳定后再暴露快捷入口。
- 上游 PR #1（繁中 README）与 issue #2（openSUSE 最新 Chrome）：属于上游兼容性/文档，未改动页面源码。
- 上游 issue #3（触屏 Linux 设备误判）：本地版用 Android UA 规避；如果后续上游修复该检测，UA 注入仍可保留。
- 其他可做：把 1440p 4/8 CPU 快照做成按需下载包；用本地离线 Wisp 实现虚拟机内联网；为「导出手机」接管 ArkWeb `WebDownloadDelegate` 并落盘。
