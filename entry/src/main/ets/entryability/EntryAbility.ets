import UIAbility from '@ohos.app.ability.UIAbility';
import type Want from '@ohos.app.ability.Want';
import type AbilityConstant from '@ohos.app.ability.AbilityConstant';
import window from '@ohos.window';
import hilog from '@ohos.hilog';

const TAG: string = 'wdApp';
const DOMAIN: number = 0x0000;

export default class EntryAbility extends UIAbility {
  private win: window.Window | null = null;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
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
