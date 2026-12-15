import common from '@ohos.app.ability.common';
import webview from '@ohos.web.webview';
import picker from '@ohos.file.picker';
import deviceInfo from '@ohos.deviceInfo';
import hilog from '@ohos.hilog';
import { LocalServer } from '../common/LocalServer';

const LOCAL_URL: string = 'http://127.0.0.1:8497/';
const ONLINE_URL: string = 'https://wasmdroid.dev/';
const TAG: string = 'wdApp';
const DOMAIN: number = 0x0000;

// ArkWeb 在鸿蒙手机上默认 UA 不含 Android，wasmdroid 会把“触屏 + 非 Android UA”误判成 iPhone。
// issue #3：给一个正常的 Android Chrome UA，既过平台检查，也不会触发 in-app browser 拦截。
const WASM_UA: string = 'Mozilla/5.0 (Linux; Android 17; Pixel 9) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Mobile Safari/537.36';

@Entry
@Component
struct Index {
  private controller: webview.WebviewController = new webview.WebviewController();
  private server: LocalServer = new LocalServer();
  private initialUrl: string = 'about:blank';

  @State mode: number = 0;          // 0 = 本地离线，1 = 在线完整版
  @State ready: boolean = false;    // 内嵌文件服务器是否已监听
  @State booting: boolean = true;   // 是否显示启动遮罩
  @State bootText: string = '正在启动本地引擎…';
  @State bootError: boolean = false;
  @State compat: string = '';       // JSPI / WebGL2 / 跨源隔离自检结果

  aboutToAppear(): void {
    this.startLocal();
  }

  aboutToDisappear(): void {
    this.server.stop().catch(() => {
    });
  }

  private async startLocal(): Promise<void> {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    try {
      await this.server.start(ctx);
      this.ready = true;
      if (this.mode === 0) {
        this.bootText = '资源就绪，正在打开 Android 17…';
        this.booting = false;
        this.load(LOCAL_URL);
      }
    } catch (err) {
      this.ready = false;
      this.bootError = true;
      this.bootText = '本地引擎启动失败';
      hilog.error(DOMAIN, TAG, 'startLocal failed: %{public}s', JSON.stringify(err));
    }
  }

  private load(url: string): void {
    try {
      this.controller.loadUrl(url);
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'loadUrl failed: %{public}s', JSON.stringify(err));
    }
  }

  private setMode(next: number): void {
    if (next === 0 && !this.ready) {
      this.booting = true;
      this.bootText = this.bootError ? '本地引擎启动失败' : '本地引擎还在启动…';
      return;
    }
    if (this.mode === next) {
      return;
    }
    this.mode = next;
    this.compat = '';
    this.booting = false;
    this.load(next === 0 ? LOCAL_URL : ONLINE_URL);
  }

  private reload(): void {
    try {
      this.controller.refresh();
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'refresh failed');
    }
  }

  /** 出错时显示：设备 API 版本 + 当前 ArkWeb 内核枚举，便于在真机定位问题。 */
  private engineTag(): string {
    let api: string = '?';
    let eng: string = '?';
    try {
      api = String(deviceInfo.sdkApiVersion);
    } catch (err) {
    }
    try {
      eng = String(webview.WebviewController.getActiveWebEngineVersion());
    } catch (err) {
    }
    return 'API ' + api + ' / Web内核 ' + eng;
  }

  /** 页面加载后自检。JSPI 需要常青 ArkWeb 内核 Chromium 137+（M144）。 */
  private checkCompat(): void {
    const script: string = "JSON.stringify({jspi:typeof WebAssembly.Suspending==='function'&&typeof WebAssembly.promising==='function',webgl2:!!document.createElement('canvas').getContext('webgl2'),isolated:typeof SharedArrayBuffer!=='undefined'&&window.crossOriginIsolated===true})";
    this.controller.runJavaScript(script).then((result: string) => {
      if (result.indexOf('"jspi":true') < 0) {
        this.compat = '当前 ArkWeb 内核缺少 JSPI（' + this.engineTag() + '）。需要常青内核 M144 / Chromium 137+；请更新系统或 Web 内核后重开应用';
      } else if (result.indexOf('"webgl2":true') < 0) {
        this.compat = '当前 WebView 没有 WebGL2（' + this.engineTag() + '），请检查系统图形加速';
      } else if (result.indexOf('"isolated":true') < 0) {
        this.compat = '本地页没有跨源隔离（crossOriginIsolated，' + this.engineTag() + '），请点「刷新」重试';
      } else {
        this.compat = '';
      }
    }).catch(() => {
    });
  }

  build() {
    Column() {
      // 原生顶栏：与页面自带 UI 互补，切换本地/在线、刷新。
      Row() {
        Column() {
          Text('wasmdroid')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor('#F8FAFC')
          Text(this.mode === 0 ? '离线本地 · Android 17 · 1080p' : '在线完整版 · Android 15/16/17')
            .fontSize(10)
            .fontColor('#94A3B8')
            .margin({ top: 1 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Row({ space: 6 }) {
          Button(this.mode === 0 ? '在线' : '离线')
            .fontSize(12)
            .height(30)
            .padding({ left: 12, right: 12 })
            .fontColor('#FFFFFF')
            .backgroundColor('#1E293B')
            .onClick(() => {
              this.setMode(this.mode === 0 ? 1 : 0);
            })
          Button('刷新')
            .fontSize(12)
            .height(30)
            .padding({ left: 12, right: 12 })
            .fontColor('#FFFFFF')
            .backgroundColor('#1E293B')
            .onClick(() => {
              this.reload();
            })
        }
      }
      .width('100%')
      .height(50)
      .padding({ left: 12, right: 8, top: 6, bottom: 6 })
      .backgroundColor('#0B0D12')

      if (this.compat.length > 0) {
        Text(this.compat)
          .fontSize(11)
          .fontColor('#FECACA')
          .width('100%')
          .padding({ left: 12, right: 12, top: 7, bottom: 7 })
          .backgroundColor('#7F1D1D')
      }

      Stack() {
        Web({ src: this.initialUrl, controller: this.controller })
          .width('100%')
          .height('100%')
          .javaScriptAccess(true)
          .domStorageAccess(true)
          .databaseAccess(true)
          .fileAccess(true)
          .mixedMode(MixedMode.All)
          .cacheMode(CacheMode.Default)
          .darkMode(WebDarkMode.Auto)
          .textZoomRatio(100)
          .zoomAccess(false)
          .onControllerAttached(() => {
            try {
              this.controller.setCustomUserAgent(WASM_UA);
            } catch (err) {
              hilog.warn(DOMAIN, TAG, 'setCustomUserAgent failed');
            }
            // aboutToAppear 里的 loadUrl 可能早于 Web 组件绑定 controller，此时会静默失败。
            // 绑定完成后补一次加载：本地服务器就绪则加载本地页，否则加载已选择的在线页。
            if (this.ready && this.mode === 0) {
              this.load(LOCAL_URL);
            } else if (this.mode === 1) {
              this.load(ONLINE_URL);
            }
          })
          .onShowFileSelector((event) => {
            // APK / XAPK / APKS / APKM 选择：把系统文件选择器的 URI 直接交给 <input type=file>。
            try {
              const options: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
              options.maxSelectNumber = 20;
              const documentViewPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker();
              documentViewPicker.select(options).then((uris: string[]) => {
                try {
                  event.result.handleFileList(uris);
                } catch (e) {
                }
              }).catch(() => {
                try {
                  event.result.handleFileList([]);
                } catch (e) {
                }
              });
            } catch (err) {
              hilog.error(DOMAIN, TAG, 'file selector failed');
              return false;
            }
            return true;
          })
          .onPageEnd(() => {
            // about:blank 检查会误报 JSPI 缺失；只检查真正加载完成的页面。
            let current: string = '';
            try {
              current = this.controller.getUrl();
            } catch (err) {
              return;
            }
            if (current.length === 0 || current === 'about:blank') {
              return;
            }
            this.checkCompat();
          })

        if (this.booting) {
          Column() {
            if (!this.bootError) {
              LoadingProgress()
                .width(44)
                .height(44)
                .color('#34D399')
            }
            Text(this.bootText)
              .fontSize(15)
              .fontColor('#E2E8F0')
              .margin({ top: 14 })
            Text(this.bootError ? '可点右上角「在线版」；或把系统升级到 HarmonyOS 7.0 后重开' : '全部资源已内置在安装包里，无需再次下载')
              .fontSize(12)
              .fontColor('#94A3B8')
              .margin({ top: 8 })
              .textAlign(TextAlign.Center)
              .padding({ left: 24, right: 24 })
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .backgroundColor('#0B0D12')
        }
      }
      .layoutWeight(1)
      .width('100%')
      .backgroundColor('#0B0D12')
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#0B0D12')
  }
}
