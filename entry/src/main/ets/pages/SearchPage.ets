import { ACCENT_COLORS_KEY, AccentColors, DEFAULT_ACCENT_COLORS } from '../common/AppearanceAccent';
import { GlassNavigationHeader } from '../components/GlassNavigationHeader';
import { navigationBlurTitleBar } from '../common/NavigationBlur';
import { router } from '@kit.ArkUI';
import { HdsNavigation, HdsNavigationTitleMode } from '@kit.UIDesignKit';
import { DetailGlassCapsule } from '../components/DetailGlassCapsule';
import { GlassActionButton } from '../components/GlassActionButton';
import { ChannelControlCapsule } from '../components/ChannelControlCapsule';
import { compatibleSheetOptions } from '../common/CompatibleMaterial';
import { ApiService } from '../network/ApiService';
import { ComicSearchKind, SearchShortcut } from '../models/Comic';
import { CacheManager } from '../common/CacheManager';
import { showImmersiveToast } from '../common/ImmersiveToast';
import { publishContinuationRoute, ROUTE_SEARCH } from '../common/ContinuationState';
import {
  COLOR_BG,
  COLOR_CARD,
  COLOR_DIVIDER,
  COLOR_INPUT_BG,
  COLOR_TEXT_TITLE,
  COLOR_TEXT_HINT,
  COLOR_TEXT_SECONDARY,
  BikaChannel,
  DEFAULT_CHANNELS,
  SORT_OPTIONS,
  SortOption
} from '../common/Constants';

/**
 * 搜索页（关键词推荐 + 高级搜索 + 排序）
 */
@Entry
@Component
struct SearchPage {
  @StorageProp(ACCENT_COLORS_KEY) appearanceColors: AccentColors = DEFAULT_ACCENT_COLORS;
  @State keyword: string = '';
  @State keywords: string[] = [];
  @State searchHistory: string[] = [];
  @State showAdvanced: boolean = false;
  @State advancedKeyword: string = '';
  @State advancedCategories: string[] = [];
  @State advancedSort: string = 'dd';
  @State advancedKind: ComicSearchKind = 'keyword';
  @State searchShortcuts: SearchShortcut[] = [];
  @State managingShortcuts: boolean = false;
  private categoriesRequested: boolean = false;
  private searchSortOptions: SelectOption[] = SORT_OPTIONS.map((item: SortOption): SelectOption => ({
    value: item.label
  }));
  private searchTypes: SelectOption[] = [{ value: '关键词' }, { value: '汉化组' }];
  @StorageProp('bika_material_style') materialStyle: string = 'THIN';
  @StorageProp('bika_material_level') materialLevel: string = 'EXQUISITE';
  @State searchCategories: string[] = DEFAULT_CHANNELS.filter((channel: BikaChannel): boolean =>
    channel.kind === 'topic').map((channel: BikaChannel): string => channel.label);
  @StorageProp('topSafeHeight') topSafeHeight: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafeHeight: number = 0;
  @StorageProp('bika_animations') animationsOn: boolean = true;
  private searchScroller: Scroller = new Scroller();
  private apiService: ApiService = ApiService.getInstance();
  private stack: NavPathStack = new NavPathStack();
  private openingSearch: boolean = false;

  aboutToAppear(): void {
    this.loadKeywords();
    this.loadSearchHistory();
  }

  /** 应用接续：本页可见即发布「当前页面」 */
  onPageShow(): void {
    this.openingSearch = false;
    this.loadSearchHistory();
    this.managingShortcuts = false;
    publishContinuationRoute(ROUTE_SEARCH, {});
  }

  private loadSearchHistory(): void {
    CacheManager.getInstance().then(cache => {
      this.searchHistory = cache.loadSearchHistory();
      this.searchShortcuts = cache.loadSearchShortcuts();
    }).catch((_err: Error): void => { console.warn('[SearchPage] history unavailable'); });
  }

  private clearSearchHistory(): void {
    CacheManager.getInstance().then(cache => {
      cache.clearSearchHistory();
      this.searchHistory = [];
    }).catch((_err: Error): void => { console.warn('[SearchPage] history could not be cleared'); });
  }

  private async loadKeywords(): Promise<void> {
    try {
      this.keywords = await this.apiService.getKeywords();
    } catch (err) {
      console.warn('[SearchPage] keywords failed: ' + JSON.stringify(err));
    }
  }

  /** 执行搜索：保存历史并跳转独立的搜索结果页 */
  private goSearch(kw: string, categories: string[] = [], sort: string = 'dd',
    kind: ComicSearchKind = 'keyword', displayName: string = ''): void {
    const keyword = kw.trim();
    const selected = kind === 'keyword' ? categories : [];
    if (this.openingSearch || (keyword.length === 0 && selected.length === 0)) {
      return;
    }
    if (kind === 'keyword') {
      this.keyword = keyword;
    }
    this.openingSearch = true;
    this.showAdvanced = false;
    if (kind === 'keyword' && keyword.length > 0) {
      CacheManager.getInstance().then(cache => {
        cache.saveSearchHistory(keyword);
        this.searchHistory = cache.loadSearchHistory();
      }).catch((_err: Error): void => { console.warn('[SearchPage] keyword history could not be saved'); });
    }
    router.pushUrl({
      url: 'pages/SearchResultPage',
      params: { keyword: keyword, searchKind: kind, searchCategories: selected.slice(), searchSort: sort,
        searchDisplayName: displayName }
    }).catch((_err: Error): void => {
      this.openingSearch = false;
      showImmersiveToast({ message: '打开搜索失败，请重试', duration: 1600 });
    });
  }


  private async openAdvancedSearch(): Promise<void> {
    this.advancedKeyword = this.keyword;
    this.showAdvanced = true;
    if (this.categoriesRequested) {
      return;
    }
    this.categoriesRequested = true;
    try {
      const categories = await this.apiService.getCategories();
      if (categories.length > 0) {
        this.searchCategories = Array.from(new Set<string>(categories.concat(this.advancedCategories)));
      } else {
        this.categoriesRequested = false;
      }
    } catch (_err) {
      this.categoriesRequested = false;
    }
  }

  private async removeShortcut(id: string): Promise<void> {
    try {
      const cache = await CacheManager.getInstance();
      if (!cache.isReady()) {
        throw new Error('搜索设置暂不可用');
      }
      cache.removeSearchShortcut(id);
      this.searchShortcuts = cache.loadSearchShortcuts();
      if (this.searchShortcuts.length === 0) {
        this.managingShortcuts = false;
      }
    } catch (_err) {
      showImmersiveToast({ message: '移除失败，请重试', duration: 1600 });
    }
  }

  private toggleSearchCategory(category: string): void {
    this.advancedCategories = this.advancedCategories.includes(category)
      ? this.advancedCategories.filter((value: string): boolean => value !== category)
      : this.advancedCategories.concat(category);
  }

  @Builder
  advancedCategoryChip(category: string, removable: boolean) {
    Button(category + (removable ? ' ×' : ''), { type: ButtonType.Capsule })
      .height(36).fontSize(13)
      .fontColor(this.advancedCategories.includes(category) ? this.appearanceColors.primary : COLOR_TEXT_TITLE)
      .backgroundColor(this.advancedCategories.includes(category) ? this.appearanceColors.tint : COLOR_INPUT_BG)
      .accessibilityText(removable ? '移除分类' + category : category)
      .accessibilitySelected(this.advancedCategories.includes(category))
      .margin({ right: 8, bottom: 8 })
      .onClick((): void => this.toggleSearchCategory(category))
  }

  private submitAdvancedSearch(): void {
    this.goSearch(this.advancedKeyword, this.advancedCategories, this.advancedSort, this.advancedKind);
  }

  @Builder
  advancedCloseAction() {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph($r('sys.symbol.xmark')).fontSize(18).fontColor([COLOR_TEXT_TITLE])
    }
    .width(40).height(40).padding(0).backgroundColor(Color.Transparent)
    .accessibilityText('关闭高级搜索')
    .onClick((): void => { this.showAdvanced = false; })
  }

  @Builder
  advancedSearchSheet() {
    Column({ space: 12 }) {
      Row({ space: 12 }) {
        Text('高级搜索')
          .fontSize(20).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_TITLE)
          .layoutWeight(1)
        DetailGlassCapsule({
          capsuleWidth: 40, capsuleHeight: 40, fallbackColor: COLOR_INPUT_BG,
          content: (): void => { this.advancedCloseAction(); }
        })
      }
      .width('100%')
      Scroll() {
        Column({ space: 12 }) {
          Row({ space: 12 }) {
            Text('搜索类型').fontSize(14).fontColor(COLOR_TEXT_TITLE).layoutWeight(1)
            Select(this.searchTypes)
              .selected(this.advancedKind === 'translator' ? 1 : 0)
              .value(this.advancedKind === 'translator' ? '汉化组' : '关键词')
              .accessibilityText('搜索类型')
              .onSelect((index: number): void => { this.advancedKind = index === 1 ? 'translator' : 'keyword'; })
          }
          .width('100%').padding({ left: 12, right: 8, top: 6, bottom: 6 })
          .borderRadius(16).border({ width: 1, color: COLOR_DIVIDER })

          Row({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(18).fontColor([COLOR_TEXT_SECONDARY])
            TextInput({ placeholder: this.advancedKind === 'translator' ? '输入汉化组名称' : '关键词（选填）',
              text: this.advancedKeyword })
              .layoutWeight(1).height(44)
              .fontSize(14).fontColor(COLOR_TEXT_TITLE).placeholderColor(COLOR_TEXT_HINT)
              .backgroundColor(Color.Transparent).caretColor(this.appearanceColors.primary)
              .enterKeyType(EnterKeyType.Search)
              .onChange((value: string): void => { this.advancedKeyword = value; })
              .onSubmit((): void => this.submitAdvancedSearch())
          }
          .width('100%').borderRadius(16).backgroundColor(COLOR_INPUT_BG)
          .padding({ left: 12, right: 4 })

          if (this.advancedKind === 'keyword' && this.advancedCategories.length > 0) {
            Column({ space: 8 }) {
              Text('已选分类').width('100%').fontSize(14).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_TITLE)
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(this.advancedCategories, (category: string): void => {
                  this.advancedCategoryChip(category, true)
                }, (category: string): string => category)
              }
              .width('100%')
            }
            .width('100%')
          }

          Row({ space: 12 }) {
            Text('排序').fontSize(14).fontColor(COLOR_TEXT_TITLE).layoutWeight(1)
            Select(this.searchSortOptions)
              .selected(SORT_OPTIONS.findIndex((item: SortOption): boolean => item.key === this.advancedSort))
              .value(SORT_OPTIONS.find((item: SortOption): boolean => item.key === this.advancedSort)?.label ?? '最新')
              .accessibilityText('结果排序')
              .onSelect((index: number): void => { this.advancedSort = SORT_OPTIONS[index]?.key ?? 'dd'; })
          }
          .width('100%').padding({ left: 12, right: 8, top: 6, bottom: 6 })
          .borderRadius(16).border({ width: 1, color: COLOR_DIVIDER })

          if (this.advancedKind === 'keyword') {
            Column({ space: 8 }) {
              Row() {
                Text('分类').fontSize(14).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_TITLE).layoutWeight(1)
                Text('可多选').fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
              }
              .width('100%')
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(this.searchCategories, (category: string): void => {
                  this.advancedCategoryChip(category, false)
                }, (category: string): string => category)
              }
              .width('100%')
            }
            .width('100%').padding({ left: 12, right: 8, top: 12, bottom: 4 })
            .borderRadius(16).border({ width: 1, color: COLOR_DIVIDER })
          }
        }
        .width('100%')
      }
      .width('100%').layoutWeight(1)
      .align(Alignment.Top).scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      Row({ space: 12 }) {
        GlassActionButton({
          label: '重置', buttonWidth: 88,
          onActivate: (): void => {
            this.advancedCategories = [];
            this.advancedSort = 'dd';
            this.advancedKind = 'keyword';
          }
        })
        GlassActionButton({
          label: '搜索作品', emphasized: true,
          actionEnabled: this.advancedKeyword.trim().length > 0 ||
            (this.advancedKind === 'keyword' && this.advancedCategories.length > 0),
          onActivate: (): void => this.submitAdvancedSearch()
        }).layoutWeight(1)
      }
      .width('100%')
    }
    .width('100%').height('100%').constraintSize({ maxWidth: 620 })
    .padding({ left: 16, right: 16, top: 8, bottom: 12 })
  }

  @Builder
  navigationHeaderSlot() {
    Row().width('100%').height(56)
      .hitTestBehavior(HitTestMode.None)
      .accessibilityLevel('no-hide-descendants')
  }

  @Builder
  searchInputContent() {
    Row({ space: 6 }) {
      SymbolGlyph($r('sys.symbol.magnifyingglass'))
        .fontSize(19)
        .fontColor([COLOR_TEXT_SECONDARY])
      TextInput({ placeholder: '搜索漫画 / 作者 / 标签', text: this.keyword })
        .fontSize(14)
        .fontColor(COLOR_TEXT_TITLE)
        .placeholderColor(COLOR_TEXT_HINT)
        .caretColor(this.appearanceColors.primary)
        .backgroundColor(Color.Transparent)
        .height(44)
        .layoutWeight(1)
        .enterKeyType(EnterKeyType.Search)
        .onChange((value: string): void => { this.keyword = value; })
        .onSubmit((): void => this.goSearch(this.keyword))
    }
    .width('100%').height(44)
    .padding({ left: 14, right: 4 })
  }

  @Builder
  searchHeader() {
    Row() {
      Row() {
        GlassNavigationHeader({ title: '搜索', onBack: (): void => router.back() }).layoutWeight(1)
        ChannelControlCapsule({
          label: '高级搜索', filterIcon: true,
          onActivate: (): void => { this.openAdvancedSearch(); }
        })
        .margin({ right: 16 })
      }
      .width('100%').constraintSize({ maxWidth: 680 })
    }
    .width('100%').height(56).justifyContent(FlexAlign.Center)
    .position({ x: 0, y: this.topSafeHeight })
    .zIndex(3)
  }

  @Builder
  searchControls() {
    Row() {
      Row({ space: 10 }) {
        DetailGlassCapsule({ content: (): void => { this.searchInputContent(); } }).layoutWeight(1)
        GlassActionButton({
          label: '搜索', buttonWidth: 64, emphasized: true, actionEnabled: this.keyword.trim().length > 0,
          onActivate: (): void => this.goSearch(this.keyword)
        })
      }
      .width('100%').constraintSize({ maxWidth: 680 })
      .padding({ left: 16, right: 16 })
    }
    .width('100%').height(60)
    .justifyContent(FlexAlign.Center)
    .position({ x: 0, y: this.topSafeHeight + 56 })
    .zIndex(2)
  }

  @Builder
  searchShortcutControls() {
    Column({ space: 6 }) {
      Row() {
        Text('常用搜索').fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_TITLE).layoutWeight(1)
        Button(this.managingShortcuts ? '完成' : '管理', { type: ButtonType.Capsule })
          .height(36).fontSize(13).fontColor(this.appearanceColors.primary).backgroundColor(Color.Transparent)
          .padding({ left: 6, right: 6 })
          .onClick((): void => { this.managingShortcuts = !this.managingShortcuts; })
      }
      .width('100%')
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.searchShortcuts, (shortcut: SearchShortcut): void => {
          Button(this.managingShortcuts ? shortcut.label + ' ×' : shortcut.label, { type: ButtonType.Capsule })
            .height(36).fontSize(13).fontColor(COLOR_TEXT_TITLE).backgroundColor(COLOR_INPUT_BG)
            .constraintSize({ maxWidth: '95%' })
            .margin({ right: 8, bottom: 8 })
            .accessibilityText(this.managingShortcuts ? '移除' + shortcut.label : shortcut.label)
            .onClick((): void => {
              if (this.managingShortcuts) {
                this.removeShortcut(shortcut.id);
              } else {
                this.goSearch(shortcut.keyword, shortcut.categories, shortcut.sort, shortcut.kind, shortcut.displayName);
              }
            })
        }, (shortcut: SearchShortcut): string => shortcut.id)
      }
      .width('100%')
    }
    .width('100%').padding({ left: 12, right: 12, top: 6, bottom: 4 })
    .backgroundColor(COLOR_CARD).borderRadius(18).border({ width: 1, color: COLOR_DIVIDER })
  }

  @Builder
  searchKeywordGroup(title: string, values: string[], recent: boolean) {
    Column({ space: 6 }) {
      Row() {
        Text(title).fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_TITLE).layoutWeight(1)
        if (recent && values.length > 0) {
          Button('清空', { type: ButtonType.Capsule })
            .height(36).fontSize(13).fontColor(this.appearanceColors.primary).backgroundColor(Color.Transparent)
            .padding({ left: 6, right: 6 })
            .onClick((): void => this.clearSearchHistory())
        }
      }
      .width('100%').height(36)
      if (values.length > 0) {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(values, (keyword: string) => {
            Button({ type: ButtonType.Capsule }) {
              Text(keyword).fontSize(13).fontColor(COLOR_TEXT_TITLE).maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .height(36).backgroundColor(COLOR_INPUT_BG).padding({ left: 12, right: 12 })
            .constraintSize({ maxWidth: '95%' }).margin({ right: 8, bottom: 8 })
            .onClick((): void => this.goSearch(keyword))
          }, (keyword: string): string => keyword)
        }
        .width('100%')
      } else if (recent) {
        Text('暂无搜索记录').width('100%').fontSize(13).fontColor(COLOR_TEXT_SECONDARY)
          .padding({ bottom: 8 })
      }
    }
    .width('100%').padding({ left: 12, right: 12, top: 6, bottom: 4 })
    .backgroundColor(COLOR_CARD).borderRadius(18).border({ width: 1, color: COLOR_DIVIDER })
  }

  @Builder
  searchSuggestions() {
    Scroll(this.searchScroller) {
      Column({ space: 12 }) {
        if (this.searchShortcuts.length > 0) {
          this.searchShortcutControls()
        }
        this.searchKeywordGroup('最近搜索', this.searchHistory, true)
        if (this.keywords.length > 0) {
          this.searchKeywordGroup('热门搜索', this.keywords, false)
        }
      }
      .width('100%').constraintSize({ maxWidth: 680 })
      .padding({ left: 16, right: 16, top: this.topSafeHeight + 56 + 68, bottom: this.bottomSafeHeight + 24 })
    }
    .width('100%').height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
    .clip(false)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      HdsNavigation(this.stack) {
        this.searchSuggestions()
      }
      .mode(NavigationMode.Stack)
      .titleMode(HdsNavigationTitleMode.MINI)
      .titleBar(navigationBlurTitleBar((): void => { this.navigationHeaderSlot(); }))
      .hideTitleBar(false)
      .hideBackButton(true)
      .bindToScrollable([this.searchScroller])
      .backgroundColor(COLOR_BG)
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
      .width('100%').height('100%')
      this.searchHeader()
      // 控件独立位于模糊层上方，文字与输入内容不会被标题栏滤镜处理。
      this.searchControls()
    }
    .bindSheet($$this.showAdvanced, this.advancedSearchSheet(), compatibleSheetOptions({
      detents: [SheetSize.LARGE, SheetSize.MEDIUM],
      preferType: SheetType.BOTTOM,
      showClose: false,
      dragBar: true,
      scrollSizeMode: ScrollSizeMode.CONTINUOUS
    }, true, this.materialStyle, this.materialLevel))
    .backgroundColor(COLOR_BG)
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .width('100%').height('100%')
  }
}
