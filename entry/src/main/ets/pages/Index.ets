import common from '@ohos.app.ability.common';
import webview from '@ohos.web.webview';
import picker from '@ohos.file.picker';
import fileIo from '@ohos.file.fs';
import socket from '@ohos.net.socket';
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
  @State progress: number = 0;      // 页面加载进度 0-100
  @State pageLoading: boolean = true;
  @State pageOk: boolean = false;
  @State serverOk: boolean = false; // 本地服务自检（真实 TCP 请求 index.html）
  @State stuck: boolean = false;    // 页面在超时内没加载完
  @State status: string = '准备本地服务…';
  private pageTimer: number = -1;
  private triedLocalhost: boolean = false;
  private autoStarted: boolean = false;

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
      this.pageLoading = true;
      this.progress = 1;
      this.updateStatus();
      this.load(LOCAL_URL);
      this.selfTest();
      this.scheduleStuck(9000);
    } catch (err) {
      this.ready = false;
      this.bootError = true;
      this.bootText = '本地引擎启动失败';
      hilog.error(DOMAIN, TAG, 'startLocal failed: %{public}s', JSON.stringify(err));
    }
  }

  private updateStatus(): void {
    const svc: string = this.serverOk ? '本地服务正常' : (this.ready ? '本地服务已启动' : '本地服务启动中');
    let page: string = '等待页面';
    if (this.stuck) {
      page = '页面加载超时 ' + Math.round(this.progress) + '%';
    } else if (this.pageLoading) {
      page = '页面加载 ' + Math.round(this.progress) + '%';
    } else if (this.pageOk) {
      page = '页面已加载';
    }
    this.status = svc + ' · ' + page + (this.compat.length > 0 ? ' · 见顶部提示' : '');
  }

  /** 用独立 TCP 客户端请求一次 index.html，确认本地服务与 rawfile 读取真的可用（不依赖 WebView）。 */
  private selfTest(): void {
    try {
      const s: socket.TCPSocket = socket.constructTCPSocketInstance();
      let resp: string = '';
      let done: boolean = false;
      s.on('message', (info: socket.SocketMessageInfo) => {
        if (done) {
          return;
        }
        const bytes: Uint8Array = new Uint8Array(info.message);
        let chunk: string = '';
        for (let i = 0; i < bytes.length; i++) {
          chunk += String.fromCharCode(bytes[i]);
        }
        resp += chunk;
        if (resp.indexOf('200 OK') >= 0 && (resp.indexOf('wasmdroid') >= 0 || resp.length > 4096)) {
          done = true;
          this.serverOk = true;
          this.updateStatus();
          try {
            s.close();
          } catch (e) {
          }
        } else if (resp.indexOf('HTTP/1.1 4') >= 0 || resp.indexOf('HTTP/1.1 5') >= 0) {
          done = true;
          this.serverOk = false;
          this.updateStatus();
          try {
            s.close();
          } catch (e) {
          }
        }
      });
      s.on('error', () => {
        if (!done) {
          done = true;
          this.serverOk = false;
          this.updateStatus();
        }
      });
      const addr: socket.NetAddress = { address: '127.0.0.1', port: 8497, family: 1 };
      const connOpt: socket.TCPConnectOptions = { address: addr, timeout: 3000 };
      s.connect(connOpt).then(() => {
        const req: socket.TCPSendOptions = { data: 'GET /index.html HTTP/1.1\r\nHost: 127.0.0.1:8497\r\nConnection: close\r\n\r\n' };
        return s.send(req);
      }).catch(() => {
        if (!done) {
          done = true;
          this.serverOk = false;
          this.updateStatus();
          try {
            s.close();
          } catch (e) {
          }
        }
      });
    } catch (err) {
      this.serverOk = false;
      this.updateStatus();
    }
  }

  private scheduleStuck(ms: number): void {
    if (this.pageTimer >= 0) {
      clearTimeout(this.pageTimer);
    }
    this.pageTimer = setTimeout(() => {
      if (!this.pageLoading) {
        return;
      }
      if (!this.triedLocalhost) {
        this.triedLocalhost = true;
        this.status = '127.0.0.1 无响应，改试 localhost…';
        this.load('http://localhost:8497/');
        this.scheduleStuck(8000);
      } else {
        this.pageLoading = false;
        this.stuck = true;
        this.updateStatus();
      }
    }, ms);
  }

  private clearPageTimer(): void {
    if (this.pageTimer >= 0) {
      clearTimeout(this.pageTimer);
      this.pageTimer = -1;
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
    if (!this.pageOk) {
      promptAction.showToast({ message: '页面还没加载完成，请看顶部进度' });
      return;
    }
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

  /** 本地页加载完成后自动点 wasmdroid 的开始按钮，直接进入虚拟手机。 */
  private autoStartPhone(): void {
    if (this.autoStarted || !this.pageOk) {
      return;
    }
    this.autoStarted = true;
    const script: string = "(()=>{for(const id of ['start','continue-saved','start-new','start-latest']){const b=document.getElementById(id);if(b&&!b.disabled){b.click();return id;}}return 'none';})()";
    this.controller.runJavaScript(script).then((result: string) => {
      if (result.indexOf('none') >= 0) {
        this.autoStarted = false;
      } else {
        this.status = '页面已加载 · 正在进入 Android';
      }
    }).catch(() => {
      this.autoStarted = false;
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
        setTimeout(() => {
          this.autoStartPhone();
        }, 1200);
      }
      this.updateStatus();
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

      if (this.pageLoading || this.stuck) {
        Progress({ value: this.progress, total: 100, type: ProgressType.Linear })
          .width('100%')
          .height(4)
          .color(this.stuck ? '#F59E0B' : '#34D399')
          .backgroundColor('#1E293B')
      }
      Text(this.status)
        .fontSize(10)
        .fontColor(this.stuck ? '#FCD34D' : '#94A3B8')
        .width('100%')
        .padding({ left: 12, right: 12, top: 4, bottom: 4 })
        .backgroundColor('#0B0D12')
        .maxLines(2)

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
          .onPageBegin(() => {
            this.pageLoading = true;
            this.pageOk = false;
            this.stuck = false;
            if (this.progress < 2) {
              this.progress = 2;
            }
            this.updateStatus();
            this.scheduleStuck(9000);
          })
          .onProgressChange((event) => {
            if (this.pageLoading) {
              this.progress = event.newProgress;
              this.updateStatus();
            }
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
            this.progress = 100;
            this.pageLoading = false;
            this.pageOk = true;
            this.stuck = false;
            this.clearPageTimer();
            this.updateStatus();
            this.checkCompat();
          })
          .onErrorReceive((event) => {
            if (event) {
              try {
                if (event.request.isMainFrame()) {
                  this.compat = '页面加载失败：' + event.error.getErrorInfo() + '（' + event.error.getErrorCode() + '）';
                  this.pageLoading = false;
                  this.stuck = true;
                  this.clearPageTimer();
                  this.updateStatus();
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
                  this.pageLoading = false;
                  this.stuck = true;
                  this.clearPageTimer();
                  this.updateStatus();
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
            Progress({ value: this.progress, total: 100, type: ProgressType.Linear })
              .width('70%')
              .height(4)
              .color('#34D399')
              .backgroundColor('#1E293B')
              .margin({ top: 12 })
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
