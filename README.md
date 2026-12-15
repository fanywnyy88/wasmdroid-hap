# wasmdroid（HarmonyOS HAP）

把 [wasmdroid](https://github.com/Aditya1404Sal/wasmdroid) 的 Android 17（LineageOS 24）WebAssembly 虚拟机装进鸿蒙应用。所有大文件都打进 HAP：不用联网下载，不再提供在线模式。

包名：`com.yg.wasmdroid` · 版本：`1.0.3` · 应用名：`wasmdroid`

## v1.0.3 功能

| 能力 | 说明 |
|---|---|
| 仅离线本地 | 移除 wasmdroid.dev 在线模式；顶栏只剩「文件」「刷新」 |
| 全部内置 | 页面、`unkernel` wasm/kernel、Android 17 系统镜像、1080p 4/8 CPU 快照均在 rawfile，总包约 1.62 GB |
| 文件传送 | 顶栏「文件」打开 wasmdroid 自带 Files 面板：Add files 把文件送进虚拟手机 Download；Get files 把虚拟手机文件导出。导入走系统文件选择器，导出走 ArkWeb 下载委托并弹系统保存框 |
| 本地 HTTP 服务 | ArkTS `TCPSocketServer` 只监听 `127.0.0.1:8497`，Range/HEAD，响应带 COOP/COEP/CORP；rawfile fd 按路径缓存 |
| 数据持久化 | Android 用户数据写入 OPFS，跨启动保留 |
| ArkWeb 适配 | 放行明文 HTTP（127.0.0.1/localhost）；启动时选常青内核；Android Chrome UA 避开 iPhone 误判与 in-app 检测 |
| 自检修复 | 不再用带引号的 JSON 字符串比对 runJavaScript 结果（ArkWeb 会再编码一次，导致 M144 上误报缺 JSPI）；改为 J/W/I 单字符标记 |
| GPU 兼容尝试 | wasmdroid 严格比较 WebGL2 capsets 与快照 GPU，鸿蒙 ArkWeb 通不过并显示 “This device's GPU cannot run wasmdroid yet”。构建时把该覆盖检查改为放行，让 virgl 渲染器直接尝试启动；这是尽力而为的兼容补丁，真缺 WebGL2 能力时仍会由页面报错 |

## 文件传送怎么用

1. 等 Android 启动到桌面。
2. 点顶栏「文件」，页面打开 Files 面板。
3. **Add files**：选鸿蒙里的文件（`DocumentViewPicker`，最多 20 个），送入虚拟手机 `Download` 文件夹。
4. **Get files**：在页面选择虚拟手机里的文件/文件夹，点击下载；应用把内容下到缓存，再弹系统保存框让你选保存位置。
5. 页面按钮在 Android 未启动时是灰的，先点页面里的 Start/继续启动。

## 环境要求

- 建议 HarmonyOS 7.0+、ArkWeb 常青内核 M144；WebGL2 与图形加速必需，建议 8GB 以上内存，仅支持 arm64 APK。
- 本地模式虚拟机内没有互联网（不内置 Wisp 中继）；只做离线运行和文件传送。
- HAP 未签名；真机安装前用登记了设备 UDID、包名 `com.yg.wasmdroid` 的调试证书/profile 签名。

## 构建

- GitHub Actions：`wasmdroid-hap` 工作流，输入 `bundle=1`（或 `bundle=0` 只验证编译）与 tag；流程会下载并校验 wasmdroid v0.0.1 资源、删 1440p 清单、打 GPU 放行补丁、编译并发布 Release。
- 本机 DevEco：`bash scripts/build-local.sh`（有 hvigorw 时），脚本不会替你签名。

## 代码结构

```
entry/src/main/ets/entryability/EntryAbility.ets  # 选 ArkWeb 常青内核、亮屏
entry/src/main/ets/pages/Index.ets                # 仅离线 WebView、Files 按钮、导入/导出
entry/src/main/ets/common/LocalServer.ets         # rawfile 本地 HTTP 服务
entry/src/main/resources/base/profile/network_config.json  # 明文 HTTP 放行
.github/workflows/build.yml                       # 下载/校验/GPU 补丁/构建/Release
```

## 上游与声明

- wasmdroid v0.0.1（MIT，Copyright (c) 2026 Aditya Salunkhe），见 `LICENSE` 与 `entry/src/main/resources/rawfile/web/licenses.md`。
- Android / LineageOS / microG 商标与许可归各自权利人；本应用与 Google、LineageOS、microG 无关联。
