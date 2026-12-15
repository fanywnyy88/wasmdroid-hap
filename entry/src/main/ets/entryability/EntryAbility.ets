import UIAbility from '@ohos.app.ability.UIAbility';
import type Want from '@ohos.app.ability.Want';
import type AbilityConstant from '@ohos.app.ability.AbilityConstant';
import window from '@ohos.window';
import webview from '@ohos.web.webview';
import hilog from '@ohos.hilog';

const TAG: string = 'wdApp';
const DOMAIN: number = 0x0000;

export default class EntryAbility extends UIAbility {
  private win: window.Window | null = null;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    // HarmonyOS 6.x 默认 ArkWeb 内核可能是 M132（没有 JSPI）；HarmonyOS 7 也允许应用回退到遗留内核。
    // 在 Web 内核初始化前强制选常青内核（系统最新内核）：7.0 上即 M144（Chromium 144，默认开启 JSPI）。
    // 必须在任何 Web 组件加载前、主线程调用；旧系统不支持时会自动回退到系统默认内核。
    try {
      webview.WebviewController.setActiveWebEngineVersion(webview.ArkWebEngineVersion.ARKWEB_EVERGREEN);
      hilog.info(DOMAIN, TAG, 'ArkWeb engine set to evergreen');
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'setActiveWebEngineVersion failed: %{public}s', JSON.stringify(err));
    }
    hilog.info(DOMAIN, TAG, 'onCreate');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      try {
        this.win = windowStage.getMainWindowSync();
        // Android 冷启动/恢复要几十秒，前台时保持亮屏。
        this.win.setWindowKeepScreenOn(true);
        this.win.setWindowSystemBarProperties({
          statusBarColor: '#0B0D12',
          statusBarContentColor: '#FFFFFF',
          navigationBarColor: '#0B0D12',
          navigationBarContentColor: '#FFFFFF'
        });
      } catch (err) {
        hilog.warn(DOMAIN, TAG, 'window setup failed');
      }
    });
  }

  onWindowStageDestroy(): void {
    this.win = null;
    hilog.info(DOMAIN, TAG, 'onWindowStageDestroy');
  }

  onForeground(): void {
  }

  onBackground(): void {
  }

  onDestroy(): void {
    hilog.info(DOMAIN, TAG, 'onDestroy');
  }
}
