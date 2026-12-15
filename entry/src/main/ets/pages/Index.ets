import common from '@ohos.app.ability.common';
import webview from '@ohos.web.webview';
import picker from '@ohos.file.picker';
import fileIo from '@ohos.file.fs';
import deviceInfo from '@ohos.deviceInfo';
import promptAction from '@ohos.promptAction';
import hilog from '@ohos.hilog';
import { LocalServer } from '../common/LocalServer';

const LOCAL_URL: string = 'http://127.0.0.1:8497/';
const TAG: string = 'wdApp';
const DOMAIN: number = 0x0000;

// ArkWeb 默认 UA 不含 Android，wasmdroid 会把“触屏 + 非 Android UA”误判成 iPhone。
// issue #3：给正常的 Android Chrome UA，既过平台检查，也不会触发 in-app browser 拦截。
const WASM_UA: string = 'Mozilla/5.0 (Linux; Android 17; Pixel 9) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Mobile Safari/537.36';

@Entry
@Component
struct Index {
  private controller: webview.WebviewController = new webview.WebviewController();
  private server: LocalServer = new LocalServer();
  private initialUrl: string = 'about:blank';
  private downloadDelegate: webview.WebDownloadDelegate = new webview.WebDownloadDelegate();

  @State ready: boolean = false;    // 内嵌文件服务器是否已监听
  @State booting: boolean = true;   // 是否显示启动遮罩
  @State bootText: string = '正在启动本地引擎…';
  @State bootError: boolean = false;
  @State compat: string = '';       // JSPI / WebGL2 / 跨源隔离 / 页面加载错误

  aboutToAppear(): void {
    this.setupDownloads();
    this.startLocal();
  }

  aboutToDisappear(): void {
    this.server.stop().catch(() => {
    });
  }

  /** 把页面触发的下载（Get files / 导出手机）落到沙箱，随后弹系统保存框让用户选择目标位置。 */
  private setupDownloads(): void {
    this.downloadDelegate.onBeforeDownload((item: webview.WebDownloadItem) => {
      try {
        const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
        const dir: string = ctx.cacheDir + '/wd-downloads';
        try {
          if (!fileIo.accessSync(dir)) {
            fileIo.mkdirSync(dir);
          }
        } catch (e) {
          try {
            fileIo.mkdirSync(dir, true);
          } catch (e2) {
          }
        }
        const name: string = this.safeName(item.getSuggestedFileName());
        item.start(dir + '/' + name);
      } catch (err) {
        hilog.error(DOMAIN, TAG, 'onBeforeDownload failed: %{public}s', JSON.stringify(err));
      }
    });
    this.downloadDelegate.onDownloadFinish((item: webview.WebDownloadItem) => {
      this.finishDownload(item);
    });
    this.downloadDelegate.onDownloadFailed(() => {
      promptAction.showToast({ message: '文件导出失败' });
    });
  }

  private safeName(name: string): string {
    let out: string = name.replace(/[\\/:*?"<>|]/g, '_').trim();
    if (out.length === 0) {
      out = 'wasmdroid-file.bin';
    }
    if (out.length > 120) {
      out = out.substring(out.length - 120);
    }
    return out;
  }

  private async finishDownload(item: webview.WebDownloadItem): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const name: string = this.safeName(item.getSuggestedFileName());
      const src: string = ctx.cacheDir + '/wd-downloads/' + name;
      const options: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
      options.newFileNames = [name];
      const documentViewPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker();
      const uris: string[] = await documentViewPicker.save(options);
      if (uris.length === 0) {
        return;
      }
      const dest = fileIo.openSync(uris[0], fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE);
      fileIo.copyFileSync(src, dest.fd);
      fileIo.closeSync(dest.fd);
      promptAction.showToast({ message: '已导出：' + name });
    } catch (err) {
      promptAction.showToast({ message: '导出已取消或保存失败' });
    }
  }

  private async startLocal(): Promise<void> {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    try {
      await this.server.start(ctx);
      this.ready = true;
      this.bootText = '资源就绪，正在打开 Android 17…';
      this.booting = false;
      this.load(LOCAL_URL);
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

  private reload(): void {
    try {
      this.controller.refresh();
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'refresh failed');
    }
  }

  /** 打开 wasmdroid 自带的 Files 面板（Add files / Get files）。 */
  private openFiles(): void {
    const script: string = "(()=>{const b=document.getElementById('row-files');if(!b)return 'none';if(b.disabled)return 'off';b.click();return 'ok';})()";
    this.controller.runJavaScript(script).then((result: string) => {
      if (result.indexOf('ok') < 0) {
        if (result.indexOf('off') >= 0) {
          promptAction.showToast({ message: '先在页面里启动 Android，再用「文件」传送' });
        } else {
          promptAction.showToast({ message: '页面还没准备好，请稍后再点「文件」' });
        }
      }
    }).catch(() => {
    });
  }

  /** 出错时显示设备 API 版本 + 当前 ArkWeb 内核枚举，便于真机定位。 */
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

  /**
   * 页面加载后自检。注意不要比较 JSON 里的引号：ArkWeb 的 runJavaScript 可能把结果再 JSON 编码一层，
   * 旧写法会把 M144 上存在 JSPI 也误报成缺失。这里改为返回无引号的 J/W/I 标记。
   */
  private checkCompat(): void {
    const script: string = "(typeof WebAssembly.Suspending==='function'&&typeof WebAssembly.promising==='function'?'J':'j') + (document.createElement('canvas').getContext('webgl2')?'W':'w') + (typeof SharedArrayBuffer!=='undefined'&&window.crossOriginIsolated===true?'I':'i')";
    this.controller.runJavaScript(script).then((result: string) => {
      if (result.indexOf('J') < 0) {
        this.compat = '当前 ArkWeb 缺少 JSPI（' + this.engineTag() + '），请更新系统 Web 内核后重开应用';
      } else if (result.indexOf('W') < 0) {
        this.compat = '当前 WebView 没有 WebGL2（' + this.engineTag() + '），请检查系统图形加速';
      } else if (result.indexOf('I') < 0) {
        this.compat = '本地页没有跨源隔离（crossOriginIsolated，' + this.engineTag() + '），请点「刷新」重试';
      } else {
        this.compat = '';
      }
    }).catch(() => {
    });
  }

  build() {
    Column() {
      Row() {
        Column() {
          Text('wasmdroid')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor('#F8FAFC')
          Text('Android 17 · 离线 · 1080p')
            .fontSize(10)
            .fontColor('#94A3B8')
            .margin({ top: 1 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Row({ space: 6 }) {
          Button('文件')
            .fontSize(12)
            .height(30)
            .padding({ left: 12, right: 12 })
            .fontColor('#FFFFFF')
            .backgroundColor('#1E293B')
            .onClick(() => {
              this.openFiles();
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
              this.controller.setDownloadDelegate(this.downloadDelegate);
            } catch (err) {
              hilog.warn(DOMAIN, TAG, 'web setup failed');
            }
            if (this.ready) {
              this.load(LOCAL_URL);
            }
          })
          .onShowFileSelector((event) => {
            // APK / XAPK / APKS / APKM 或普通文件：把系统文件选择器的 URI 直接交给 <input type=file>。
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
          .onErrorReceive((event) => {
            if (event) {
              try {
                if (event.request.isMainFrame()) {
                  this.compat = '页面加载失败：' + event.error.getErrorInfo() + '（' + event.error.getErrorCode() + '）';
                }
              } catch (err) {
              }
            }
          })
          .onHttpErrorReceive((event) => {
            if (event) {
              try {
                if (event.request.isMainFrame()) {
                  this.compat = '页面返回 HTTP ' + event.response.getResponseCode() + '：' + event.request.getRequestUrl();
                }
              } catch (err) {
              }
            }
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
            Text(this.bootError ? '资源内置在安装包内；请重开应用重试' : '全部资源已内置在安装包里，无需再次下载')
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
