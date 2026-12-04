import { applyNativeAccent } from '../common/AppearanceAccent';
import { cachedDesktopIconId, desktopIcon, readDesktopIcon } from '../common/DesktopIcons';
import { COLOR_TEXT_TITLE } from '../common/Constants';

const STARTUP_LOGO_DISPLAY_MS: number = 300;

@Entry
@Component
struct StartupPage {
  @StorageProp('bika_startup_destination') @Watch('openDestination') destination: string = '';
  @State icon: Resource = $r('app.media.bika');
  @State failed: boolean = false;
  private active: boolean = false;
  private visible: boolean = false;
  private opening: boolean = false;
  private logoReady: boolean = false;
  private logoTimer: number = -1;
  private iconId: string = '';

  aboutToAppear(): void {
    this.active = true;
    this.iconId = cachedDesktopIconId();
    this.icon = desktopIcon(this.iconId).image;
    readDesktopIcon().then((id: string): void => {
      const current = desktopIcon(id);
      if (this.active && !this.opening && current.id !== this.iconId) {
        this.iconId = current.id;
        this.icon = current.image;
        if (this.visible && !this.failed) {
          this.holdStartupLogo();
        }
      }
    }).catch((): void => {});
  }

  aboutToDisappear(): void {
    this.active = false;
    this.visible = false;
    this.clearLogoTimer();
  }

  onPageShow(): void {
    this.visible = true;
    if (this.logoReady) {
      this.openDestination();
    } else {
      this.holdStartupLogo();
    }
  }

  onPageHide(): void {
    this.visible = false;
    this.clearLogoTimer();
  }

  private clearLogoTimer(): void {
    if (this.logoTimer >= 0) {
      clearTimeout(this.logoTimer);
      this.logoTimer = -1;
    }
  }

  private holdStartupLogo(): void {
    this.clearLogoTimer();
    this.logoReady = false;
    this.logoTimer = setTimeout((): void => {
      this.logoTimer = -1;
      this.logoReady = true;
      this.openDestination();
    }, STARTUP_LOGO_DISPLAY_MS);
  }

  private openDestination(): void {
    if (!this.visible || this.opening || !this.logoReady || this.destination.length === 0) {
      return;
    }
    this.opening = true;
    this.failed = false;
    this.getUIContext().getRouter().replaceUrl({ url: this.destination }).then((): void => {
      applyNativeAccent();
    }).catch((): void => {
      this.opening = false;
      this.failed = true;
    });
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Image(this.icon)
        .syncLoad(true)
        .width(120).height(120)
        .objectFit(ImageFit.Contain)
        .borderRadius(26)
        .draggable(false)
        .accessibilityText('Bika')
      if (this.failed) {
        Button('重试', { type: ButtonType.Capsule })
          .height(44)
          .fontColor(COLOR_TEXT_TITLE)
          .backgroundColor(Color.Transparent)
          .translate({ y: 104 })
          .onClick((): void => this.openDestination())
      }
    }
    .width('100%').height('100%')
    .backgroundColor($r('app.color.start_window_background'))
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
  }
}
