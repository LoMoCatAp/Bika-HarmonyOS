import { ACCENT_COLORS_KEY, AccentColors, DEFAULT_ACCENT_COLORS } from '../common/AppearanceAccent';
import { COLOR_INPUT_BG, COLOR_TEXT_TITLE, COLOR_WHITE } from '../common/Constants';
import { DetailGlassCapsule } from './DetailGlassCapsule';

@Component
export struct GlassActionButton {
  @Prop label: string = '';
  @Prop buttonWidth: Length = '100%';
  @Prop buttonHeight: number = 44;
  @Prop actionEnabled: boolean = true;
  @Prop emphasized: boolean = false;
  @Prop readerMaterial: boolean = false;
  @StorageProp(ACCENT_COLORS_KEY) appearanceColors: AccentColors = DEFAULT_ACCENT_COLORS;
  @StorageProp('bika_animations') animationsOn: boolean = true;
  onActivate: () => void = (): void => {};

  @Builder
  actionContent() {
    Button(this.label, { type: ButtonType.Capsule })
      .width('100%').height(this.buttonHeight)
      .fontSize(14).fontWeight(this.emphasized ? FontWeight.Bold : FontWeight.Medium)
      .fontColor(this.readerMaterial ? COLOR_WHITE : this.emphasized ? this.appearanceColors.primary : COLOR_TEXT_TITLE)
      .backgroundColor(Color.Transparent)
      .padding({ left: 8, right: 8 })
      .enabled(this.actionEnabled)
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: this.animationsOn ? 0.96 : 1 })
      .onClick((): void => this.onActivate())
  }

  build() {
    DetailGlassCapsule({
      capsuleWidth: this.buttonWidth,
      capsuleHeight: this.buttonHeight,
      fallbackColor: this.readerMaterial ? '#1C1C1E' : COLOR_INPUT_BG,
      readerMaterial: this.readerMaterial,
      content: (): void => { this.actionContent(); }
    })
    .opacity(this.actionEnabled ? 1 : 0.5)
  }
}
