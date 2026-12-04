import { ACCENT_COLORS_KEY, AccentColors, DEFAULT_ACCENT_COLORS } from '../common/AppearanceAccent';
import { compatibleSheetOptions } from '../common/CompatibleMaterial';
import { GlassNavigationHeader } from '../components/GlassNavigationHeader';
import { DetailGlassCapsule } from '../components/DetailGlassCapsule';
import { navigationBlurTitleBar } from '../common/NavigationBlur';
import { router, ComponentContent } from '@kit.ArkUI';
import { HdsNavigation, HdsNavigationTitleMode } from '@kit.UIDesignKit';
import { ApiService } from '../network/ApiService';
import { showImmersiveToast } from '../common/ImmersiveToast';
import { ComicViewModel, BikaComicSummary, BikaKnightUser, buildImageUrl, isBlockedComic } from '../models/Comic';
import { ComicCard } from '../components/ComicCard';
import { ChannelControlCapsule } from '../components/ChannelControlCapsule';
import { NetImage } from '../components/NetImage';
import { publishContinuationRoute, ROUTE_CHANNEL_LIST } from '../common/ContinuationState';
import {
  COLOR_BG,
  COLOR_CARD,
  COLOR_DIVIDER,
  COLOR_GLASS_TOP,
  COLOR_TEXT_TITLE,
  COLOR_TEXT_HINT,
  COLOR_TEXT_SECONDARY,
  COLOR_TEXT_DISABLED,
  SORT_OPTIONS,
  SortOption,
  ChannelKind,
  adaptiveListColumns
} from '../common/Constants';

/**
 * 频道漫画列表页（
 * 沉浸毛玻璃返回栏 + 顶部筛选 + 内容网格/骑士榜）
 */

interface ChannelListParams {
  label: string;
  kind: ChannelKind;
}

const LEADERBOARD_TABS: string[] = ['H24', 'D7', 'D30', 'knights'];
const LEADERBOARD_TAB_LABELS: string[] = ['日榜', '周榜', '月榜', '骑士榜'];
const KNIGHT_RANK_WIDTH: number = 36;
const KNIGHT_UPLOAD_WIDTH: number = 86;
const KNIGHT_LIST_MAX_WIDTH: number = 640;

// 原生 Refresh 仅管理拉动与刷新状态；可见提示单独按实际拉动距离绘制。
@Builder
function channelRefreshPlaceholder() {
  Row().width('100%').height(0)
}

@Entry
@Component
struct ChannelListPage {
  @StorageProp(ACCENT_COLORS_KEY) appearanceColors: AccentColors = DEFAULT_ACCENT_COLORS;
  @State label: string = '';
  @State kind: ChannelKind = 'topic';
  @State comics: ComicViewModel[] = [];
  @State knights: BikaKnightUser[] = [];
  @State isLoading: boolean = false;
  /** 下拉刷新中 */
  @State refreshing: boolean = false;
  @State refreshPullOffset: number = 0;
  @State errorMsg: string = '';
  @State currentPage: number = 1;
  @State hasMore: boolean = false;
  @State currentSort: string = 'dd';
  @State leaderboardTab: number = 0;
  /** 筛选（主题/排除主题/状态/话数/页数五组，客户端过滤） */
  @State filterTopics: string[] = [];
  @State filterExcludeTopics: string[] = [];
  @State filterStatus: string = '全部';
  @State filterEps: string = '全部';
  @State filterPages: string = '全部';
  @State showFilter: boolean = false;
  /** 筛选子面板：'' | 'topics' | 'excludeTopics' */
  @State filterSubPanel: string = '';
  private readonly TOPIC_OPTIONS: string[] = [
    '全彩', '長篇', '同人', '短篇', '圓神領域', '碧藍幻想', 'CG雜圖', '英語 ENG', '生肉',
    '純愛', '百合花園', '耽美花園', '偽娘哲學', '後宮閃光', '扶他樂園', '單行本',
    '姐姐系', '妹妹系', 'SM', '性轉換', '足の恋', '人妻', 'NTR', '強暴', '非人類',
    '艦隊收藏', 'Love Live', 'SAO 刀劍神域', 'Fate', '東方', 'WEBTOON', '禁書目錄',
    '歐美', 'Cosplay', '重口地帶'
  ];
  @StorageProp('topSafeHeight') topSafeHeight: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafeHeight: number = 0;
  @StorageProp('bika_animations') animationsOn: boolean = true;
  private leaderboardRequestId: number = 0;
  @StorageProp('bika_material_level') materialLevel: string = 'EXQUISITE';
  @StorageProp('bika_material_style') materialStyle: string = 'THIN';
  private apiService: ApiService = ApiService.getInstance();
  private listScroller: Scroller = new Scroller();
  private knightsScroller: Scroller = new Scroller();
  private stack: NavPathStack = new NavPathStack();
  private refreshContent: ComponentContent<Object> | undefined = undefined;

  aboutToAppear(): void {
    this.refreshContent = new ComponentContent(this.getUIContext(), wrapBuilder(channelRefreshPlaceholder));
    let params = router.getParams() as ChannelListParams;
    if (params) {
      this.label = params.label || '';
      this.kind = params.kind || 'topic';
    }
    this.load(true);
  }

  aboutToDisappear(): void {
    this.leaderboardRequestId++;
    this.refreshContent?.dispose();
    this.refreshContent = undefined;
    this.refreshPullOffset = 0;
  }

  /** 应用接续：本页可见即发布「当前页面」（从二级页返回时也会重新发布） */
  onPageShow(): void {
    publishContinuationRoute(ROUTE_CHANNEL_LIST, { label: this.label, kind: this.kind });
  }

  private isFixedChannel(): boolean {
    return this.kind === 'leaderboard' || this.kind === 'random';
  }

  /** 是否有筛选条件 */
  private hasFilter(): boolean {
    return this.filterStatus !== '全部' || this.filterEps !== '全部' || this.filterPages !== '全部' ||
      this.filterTopics.length > 0 || this.filterExcludeTopics.length > 0;
  }

  /** 主题多选切换 */
  private toggleTopic(v: string, exclude: boolean): void {
    let arr = exclude ? this.filterExcludeTopics : this.filterTopics;
    let idx = arr.indexOf(v);
    if (idx >= 0) {
      let next = arr.slice();
      next.splice(idx, 1);
      if (exclude) {
        this.filterExcludeTopics = next;
      } else {
        this.filterTopics = next;
      }
    } else {
      if (exclude) {
        this.filterExcludeTopics = arr.concat(v);
      } else {
        this.filterTopics = arr.concat(v);
      }
    }
    this.load(true);
  }

  /** 客户端过滤 */
  private applyFilters(vms: ComicViewModel[]): ComicViewModel[] {
    return vms.filter((c: ComicViewModel) => {
      // 主题：选中任一命中（any）
      if (this.filterTopics.length > 0) {
        let hit = false;
        for (let t of this.filterTopics) {
          if (c.categories.indexOf(t) >= 0) {
            hit = true;
            break;
          }
        }
        if (!hit) {
          return false;
        }
      }
      // 排除主题：任一命中即排除
      for (let t of this.filterExcludeTopics) {
        if (c.categories.indexOf(t) >= 0) {
          return false;
        }
      }
      if (this.filterStatus === '连载' && c.finished) {
        return false;
      }
      if (this.filterStatus === '完结' && !c.finished) {
        return false;
      }
      if (this.filterEps === '单话 (1话)' && c.epsCount !== 1) {
        return false;
      }
      if (this.filterEps === '短篇 (2-5话)' && (c.epsCount < 2 || c.epsCount > 5)) {
        return false;
      }
      if (this.filterEps === '中篇 (6-20话)' && (c.epsCount < 6 || c.epsCount > 20)) {
        return false;
      }
      if (this.filterEps === '长篇 (21-100话)' && (c.epsCount < 21 || c.epsCount > 100)) {
        return false;
      }
      if (this.filterEps === '超长篇 (100话以上)' && c.epsCount <= 100) {
        return false;
      }
      if (c.pagesCount > 0) {
        if (this.filterPages === '少页 (<50页)' && c.pagesCount >= 50) {
          return false;
        }
        if (this.filterPages === '中等 (50-200页)' && (c.pagesCount < 50 || c.pagesCount > 200)) {
          return false;
        }
        if (this.filterPages === '多页 (200-500页)' && (c.pagesCount < 201 || c.pagesCount > 500)) {
          return false;
        }
        if (this.filterPages === '超多页 (500页以上)' && c.pagesCount <= 500) {
          return false;
        }
      }
      return true;
    });
  }

  private async load(reset: boolean): Promise<void> {
    if (this.kind === 'leaderboard') {
      await this.loadLeaderboard();
      return;
    }
    if (this.isLoading) {
      return;
    }
    this.isLoading = true;
    this.errorMsg = '';
    if (reset) {
      this.currentPage = 1;
      this.hasMore = false;
    }
    try {
      await this.doLoad(reset);
    } catch (err) {
      let msg = (err as Error).message || '加载失败';
      this.errorMsg = msg;
      console.error('[ChannelListPage] load failed: ' + msg);
    } finally {
      this.isLoading = false;
    }
  }

  /**
   * 下拉刷新：回到第一页重新拉取，保留当前筛选与排序条件（与首屏加载共用 doLoad）。
   * 注意：进入 onRefreshing 时 Refresh 组件已通过 $$ 把 refreshing 置为 true，
   * 所以这里不能用 refreshing 做自守卫（那样会直接 return 且永不复位，指示器一直悬停）；
   * 也不额外置 true，只负责在加载完成/失败后复位。
   */
  private async onPullRefresh(): Promise<void> {
    if (this.kind === 'leaderboard') {
      try {
        await this.loadLeaderboard();
      } finally {
        this.refreshing = false;
      }
      return;
    }
    this.currentPage = 1;
    this.hasMore = false;
    try {
      this.errorMsg = '';
      await this.doLoad(true);
    } catch (err) {
      this.errorMsg = (err as Error).message || '刷新失败';
      console.error('[ChannelListPage] refresh failed: ' + this.errorMsg);
    } finally {
      this.refreshing = false;
    }
  }

  private async loadLeaderboard(): Promise<void> {
    const tab = this.leaderboardTab;
    const requestId = ++this.leaderboardRequestId;
    this.isLoading = true;
    this.errorMsg = '';
    try {
      if (tab === 3) {
        const knights = await this.apiService.getKnightLeaderboard();
        if (requestId === this.leaderboardRequestId) {
          this.knights = knights;
        }
      } else {
        const comics = await this.apiService.getLeaderboard(LEADERBOARD_TABS[tab]);
        if (requestId === this.leaderboardRequestId) {
          this.comics = comics
            .filter((comic: BikaComicSummary): boolean => !isBlockedComic(comic.tags))
            .map((comic: BikaComicSummary): ComicViewModel => ComicViewModel.fromSummary(comic));
        }
      }
    } catch (err) {
      if (requestId === this.leaderboardRequestId) {
        this.errorMsg = (err as Error).message || '加载失败';
        console.error('[ChannelListPage] leaderboard load failed: ' + this.errorMsg);
      }
    } finally {
      if (requestId === this.leaderboardRequestId) {
        this.isLoading = false;
      }
    }
  }

  private async doLoad(reset: boolean): Promise<void> {
    let vms: ComicViewModel[] = [];
    if (this.kind === 'random') {
      vms = (await this.apiService.getRandomComics())
        .filter((c: BikaComicSummary) => !isBlockedComic(c.tags))
        .map((c: BikaComicSummary) => ComicViewModel.fromSummary(c));
    } else if (this.kind === 'recommend') {
      // 「推荐」= 全部漫画按最新排序的分页流（comics?page=&s=dd），可无限下滑
      let result = await this.apiService.getComics('', 'dd', this.currentPage);
      vms = result.comics
        .filter((c: BikaComicSummary) => !isBlockedComic(c.tags))
        .map((c: BikaComicSummary) => ComicViewModel.fromSummary(c));
      this.hasMore = this.currentPage < result.pages;
    } else {
      let topic = this.kind === 'recent' ? '' : this.label;
      let result = await this.apiService.getComics(topic, this.currentSort, this.currentPage);
      vms = result.comics
        .filter((c: BikaComicSummary) => !isBlockedComic(c.tags))
        .map((c: BikaComicSummary) => ComicViewModel.fromSummary(c));
      this.hasMore = this.currentPage < result.pages;
    }
    if (this.kind === 'recommend' || this.kind === 'recent' || this.kind === 'topic') {
      vms = this.applyFilters(vms);
    }
    if (reset) {
      this.comics = vms;
    } else {
      this.comics = this.comics.concat(vms);
    }
  }

  private onSortChange(sort: string): void {
    if (this.currentSort === sort) {
      return;
    }
    this.currentSort = sort;
    this.load(true);
  }

  private onLeaderboardTab(index: number): void {
    if (this.leaderboardTab === index) {
      return;
    }
    this.leaderboardTab = index;
    this.comics = [];
    this.load(true);
  }

  /** 是否支持排序（推荐/那年今天/大家都在看/官方都在看 等特色频道不支持） */
  private isSortableChannel(): boolean {
    if (this.kind === 'recent') {
      return true;
    }
    if (this.kind === 'topic') {
      return this.label !== '大家都在看' && this.label !== '官方都在看' && this.label !== '那年今天';
    }
    return false;
  }

  /** 是否支持筛选（推荐/那年今天 无筛选） */
  private isFilterableChannel(): boolean {
    if (this.kind === 'recent') {
      return true;
    }
    if (this.kind === 'topic') {
      return this.label !== '那年今天';
    }
    return false;
  }

  /** 下拉刷新指示器：下拉/刷新中均显示主色 loading，与首页下拉刷新观感一致，深浅两模式都清晰 */
  @Builder
  refreshIndicator() {
    Row({ space: 8 }) {
      LoadingProgress()
        .width(20)
        .height(20)
        .color(this.appearanceColors.primary)
      Text(this.refreshing ? '正在刷新' : '下拉刷新')
        .fontSize(13)
        .fontColor(COLOR_TEXT_SECONDARY)
    }
    .width('100%')
    .height(44)
    .justifyContent(FlexAlign.Center)
    .position({ x: 0, y: this.topSafeHeight + 56 + this.controlsHeight() + Math.max(0, (this.refreshPullOffset - 44) / 2) })
    .opacity(Math.min(1, Math.max(0, (this.refreshPullOffset - 24) / 24)))
    .hitTestBehavior(HitTestMode.None)
    .accessibilityLevel('no-hide-descendants')
  }

  private onRefreshOffsetChange(offset: number): void {
    this.refreshPullOffset = Number.isFinite(offset) ? Math.max(0, offset) : 0;
  }

  private controlsHeight(): number {
    return this.kind === 'leaderboard' || this.isFilterableChannel() || this.isSortableChannel() ? 52 : 0;
  }

  @Builder
  filterBar() {
    Scroll() {
      Row({ space: 8 }) {
        if (this.kind === 'leaderboard') {
          ForEach(LEADERBOARD_TAB_LABELS, (tab: string, index: number) => {
            ChannelControlCapsule({
              label: tab,
              selected: this.leaderboardTab === index,
              onActivate: (): void => this.onLeaderboardTab(index)
            })
          }, (tab: string) => tab)
        } else {
          if (this.isFilterableChannel()) {
            ChannelControlCapsule({
              label: this.hasFilter() ? '已筛选' : '筛选',
              selected: this.hasFilter(),
              filterIcon: true,
              onActivate: (): void => { this.showFilter = true; }
            })
          }
          if (this.isSortableChannel()) {
            ForEach(SORT_OPTIONS, (item: SortOption) => {
              ChannelControlCapsule({
                label: item.label,
                selected: this.currentSort === item.key,
                onActivate: (): void => this.onSortChange(item.key)
              })
            }, (item: SortOption) => item.key)
          }
        }
      }
      .height(36)
      .justifyContent(FlexAlign.Start)
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .height(52)
    .scrollable(ScrollDirection.Horizontal)
    .align(Alignment.Start)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    .padding({ left: 16, right: 16, top: 8, bottom: 8 })
    .backgroundColor(Color.Transparent)
    .position({ x: 0, y: this.topSafeHeight + 56 })
    .zIndex(2)
  }

  @Builder
  knightTableHeader() {
    Row() {
      Row({ space: 8 }) {
        Text('排名').width(KNIGHT_RANK_WIDTH).textAlign(TextAlign.Center)
          .fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
        Text('骑士').layoutWeight(1).fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
        Text('上传作品').width(KNIGHT_UPLOAD_WIDTH).textAlign(TextAlign.End)
          .fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
      }
      .width('100%').constraintSize({ maxWidth: KNIGHT_LIST_MAX_WIDTH })
      .padding({ left: 16, right: 16, bottom: 8 })
    }
    .width('100%').justifyContent(FlexAlign.Center)
  }

  @Builder
  knightUploadAction(knight: BikaKnightUser) {
    Button({ type: ButtonType.Capsule }) {
      Stack({ alignContent: Alignment.End }) {
        Text((knight.comicsUploaded ?? 0).toLocaleString())
          .width('100%').textAlign(TextAlign.Center).padding({ left: 18, right: 18 })
          .fontSize(13).maxFontScale(1.3).fontWeight(FontWeight.Bold).fontColor(this.appearanceColors.primary)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(12).fontColor([this.appearanceColors.primary]).margin({ right: 6 })
      }
      .width('100%').height('100%')
    }
    .width('100%').height(38).padding(0).backgroundColor(Color.Transparent)
    .enabled(!!knight._id)
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: this.animationsOn ? 0.96 : 1 })
    .accessibilityText('查看' + (knight.name || '此用户') + '上传的作品，' + (knight.comicsUploaded ?? 0) + ' 部')
    .onClick((): void => {
      router.pushUrl({ url: 'pages/SearchResultPage', params: {
        keyword: knight._id, searchKind: 'creator', searchDisplayName: knight.name ?? ''
      } }).catch((): void => {
        showImmersiveToast({ message: '打开作品列表失败，请重试', duration: 1600 });
      });
    })
  }

  @Builder
  knightRow(knight: BikaKnightUser, index: number) {
    Row() {
      Column() {
        Divider().color(COLOR_DIVIDER).height(1)
        Row({ space: 8 }) {
          Text(String(index + 1))
            .fontSize(15).fontWeight(FontWeight.Bold)
            .fontColor(index < 3 ? this.appearanceColors.primary : COLOR_TEXT_SECONDARY)
            .width(KNIGHT_RANK_WIDTH).textAlign(TextAlign.Center)
            .accessibilityText('第 ' + (index + 1) + ' 名')
          if (knight.avatar?.path) {
            NetImage({
              src: buildImageUrl(knight.avatar),
              fit: ImageFit.Cover, radius: 18, fillParent: true
            }).width(36).height(36)
          } else {
            Image($r('app.media.ic_default_avatar'))
              .width(36).height(36).borderRadius(18).objectFit(ImageFit.Cover)
          }
          Column({ space: 3 }) {
            Text(knight.name || '匿名')
              .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_TITLE)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            Text('LV. ' + (knight.level ?? 0) + (knight.title ? ' · ' + knight.title : ''))
              .fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
              .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .layoutWeight(1).alignItems(HorizontalAlign.Start)
          DetailGlassCapsule({
            capsuleWidth: KNIGHT_UPLOAD_WIDTH, capsuleHeight: 38,
            content: (): void => { this.knightUploadAction(knight); }
          })
        }
        .width('100%').constraintSize({ minHeight: 60 })
        .padding({ top: 8, bottom: 8 })
      }
      .width('100%').constraintSize({ maxWidth: KNIGHT_LIST_MAX_WIDTH })
      .padding({ left: 16, right: 16 })
    }
    .width('100%').justifyContent(FlexAlign.Center)
  }

  @Builder
  knightList() {
    List({ scroller: this.knightsScroller }) {
      if (this.knights.length > 0) {
        ListItem() {
          this.knightTableHeader()
        }
        ForEach(this.knights, (knight: BikaKnightUser, index: number): void => {
          ListItem() {
            this.knightRow(knight, index)
          }
        }, (knight: BikaKnightUser, index: number): string => knight._id + ':' + index + ':' + knight.name + ':' +
          (knight.level ?? 0) + ':' + (knight.title ?? '') + ':' + (knight.comicsUploaded ?? 0) + ':' +
          (knight.avatar?.fileServer ?? '') + ':' + (knight.avatar?.path ?? ''))
      } else {
        ListItem() {
          Column() {
            if (this.isLoading) {
              LoadingProgress().width(28).height(28).color(this.appearanceColors.primary)
                .accessibilityText('加载骑士榜中')
            } else {
              Text('暂无骑士榜数据').fontSize(14).fontColor(COLOR_TEXT_SECONDARY)
            }
          }
          .width('100%').padding({ top: 60, bottom: 40 })
        }
      }
    }
    .width('100%').height('100%')
    .contentStartOffset(this.controlsHeight() + 8)
    .contentEndOffset(this.bottomSafeHeight + 12)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    .scrollBar(BarState.Off)
    .clip(false)
    .cachedCount(3, true)
  }

  @Builder
  contentArea() {
    if (this.errorMsg.length > 0) {
      Column({ space: 12 }) {
        Text(this.errorMsg)
          .fontSize(14)
          .fontColor(COLOR_TEXT_HINT)
          .textAlign(TextAlign.Center)
          .padding({ left: 24, right: 24 })
        Button('重新加载', { type: ButtonType.Normal })
          .fontSize(13)
          .fontColor(this.appearanceColors.primary)
          .backgroundColor(this.appearanceColors.tint)
          .borderRadius(18)
          .height(36)
          .onClick(() => this.load(true))
      }
      .width('100%')
      .padding({ top: this.controlsHeight() + 60 })
      .alignItems(HorizontalAlign.Center)
    } else if (this.kind === 'leaderboard' && this.leaderboardTab === 3) {
      this.knightList()
    } else if (this.comics.length === 0 && this.isLoading) {
      Column() {
        LoadingProgress().width(40).height(40).color(this.appearanceColors.primary)
      }
      .width('100%')
      .padding({ top: this.controlsHeight() + 60 })
      .alignItems(HorizontalAlign.Center)
    } else if (this.comics.length === 0 && !this.isLoading) {
      Column({ space: 10 }) {
        SymbolGlyph($r('sys.symbol.square_grid_2x2'))
          .fontSize(36)
          .fontColor([COLOR_TEXT_DISABLED])
        Text('该频道暂无内容')
          .fontSize(14)
          .fontColor(COLOR_TEXT_HINT)
        Text('换个频道或稍后再来看看')
          .fontSize(12)
          .fontColor(COLOR_TEXT_HINT)
        Button('重新加载', { type: ButtonType.Normal })
          .fontSize(13)
          .fontColor(this.appearanceColors.primary)
          .backgroundColor(this.appearanceColors.tint)
          .borderRadius(18)
          .height(36)
          .onClick(() => this.load(true))
      }
      .width('100%')
      .padding({ top: this.controlsHeight() + 70 })
      .alignItems(HorizontalAlign.Center)
    } else {
      // 这里必须让 Scroll 成为 Refresh 的直接子节点：中间再夹一层 Stack 会截断下拉手势，导致下拉刷新永远不触发
      Scroll(this.listScroller) {
        Grid() {
          ForEach(this.comics, (comic: ComicViewModel) => {
            GridItem() {
              ComicCard({ comic: comic })
            }
            .onClick(() => {
              router.pushUrl({
                url: 'pages/ComicDetailPage',
                params: { comicId: comic.id, comicTitle: comic.title }
              });
            })
          }, (comic: ComicViewModel) => comic.id + '_' + this.currentSort + '_' + this.leaderboardTab)
        }
        .columnsTemplate(adaptiveListColumns())
        .enableScrollInteraction(false)
        .clip(false)
        .cachedCount(3, true)
        .columnsGap(10)
        .rowsGap(12)
        .padding({ left: 12, right: 12, top: this.controlsHeight() + 8, bottom: 24 })
      }
      .width('100%')
      .height('100%')
      .align(Alignment.Top)
      // 允许内容穿透到原生标题栏后方，供渐变模糊采样。
      .clip(false)
      .scrollBar(BarState.Off)
      .onReachEnd(() => {
        if (!this.isFixedChannel() && this.hasMore && !this.isLoading) {
          this.currentPage++;
          this.load(false);
        }
      })
    }
  }

  /** 与主页一致的透明渐变模糊标题栏；内容依靠组件安全区避让。 */
  @Builder
  navigationHeaderSlot() {
    Row().width('100%').height(56)
      .hitTestBehavior(HitTestMode.None)
      .accessibilityLevel('no-hide-descendants')
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      HdsNavigation(this.stack) {
        Stack({ alignContent: Alignment.Top }) {
          // Stack 只负责把「上拉加载更多」指示器浮在底部；Refresh 必须直接包住 contentArea（内部 Scroll），
          // 否则下拉手势会被中间层截断，刷新不会触发
          Stack({ alignContent: Alignment.Bottom }) {
            Refresh({ refreshing: $$this.refreshing, refreshingContent: this.refreshContent }) {
              this.contentArea()
            }
            .width('100%')
            .height('100%')
            .refreshOffset(64)
            .maxPullDownDistance(128)
            .onOffsetChange((offset: number) => this.onRefreshOffsetChange(offset))
            .clip(false)
            .onRefreshing(() => { this.onPullRefresh(); })

            if (this.isLoading && (this.kind !== 'leaderboard' || this.leaderboardTab !== 3)) {
              Row({ space: 6 }) {
                LoadingProgress()
                  .width(16)
                  .height(16)
                  .color(this.appearanceColors.primary)
                Text('加载中…')
                  .fontSize(12)
                  .fontColor(COLOR_TEXT_SECONDARY)
              }
              .padding({ left: 14, right: 16, top: 8, bottom: 8 })
              .margin({ bottom: 20 })
              .backgroundColor(COLOR_CARD)
              .borderRadius(18)
              .border({ width: 1, color: COLOR_DIVIDER })
            }
          }
          .width('100%')
          .height('100%')

        }
        .width('100%')
        .height('100%')
        .backgroundColor(COLOR_BG)
      }
      .mode(NavigationMode.Stack)
      .titleMode(HdsNavigationTitleMode.MINI)
      .titleBar(navigationBlurTitleBar((): void => { this.navigationHeaderSlot(); }, true))
      .hideTitleBar(false)
      .hideBackButton(true)
      .bindToScrollable([this.listScroller, this.knightsScroller])
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
      .bindSheet($$this.showFilter, this.filterSheet(), compatibleSheetOptions({
        detents: [SheetSize.FIT_CONTENT],
        preferType: SheetType.BOTTOM,
        showClose: true,
        dragBar: false,
        scrollSizeMode: ScrollSizeMode.CONTINUOUS,
        onWillDismiss: (): void => {
          this.showFilter = false;
        }
      }, true, this.materialStyle, this.materialLevel))
      .width('100%')
      .height('100%')
      .backgroundColor(COLOR_BG)

      if (this.controlsHeight() > 0) {
        this.filterBar()
      }
      if (this.refreshPullOffset > 0) {
        this.refreshIndicator()
      }
      GlassNavigationHeader({ title: this.label.length > 0 ? this.label : '列表', onBack: (): void => router.back() })
        .position({ x: 0, y: this.topSafeHeight })
        .zIndex(3)
    }
    .width('100%').height('100%')
    .backgroundColor(COLOR_BG)
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
  }

  /** 筛选面板：主面板（入口行）+ 子面板（标签列表，ArkUI 弹窗列表式） */
  @Builder
  filterSheet() {
    Column({ space: 14 }) {
      Text('')
        .width(36)
        .height(4)
        .borderRadius(2)
        .backgroundColor(COLOR_TEXT_SECONDARY)
        .opacity(0.32)
      if (this.filterSubPanel.length === 0) {
        Text('筛选')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_TITLE)
          .width('100%')
        // 主题入口（点击弹子列表）
        this.topicEntry('主题', this.filterTopics.length, () => {
          this.filterSubPanel = 'topics';
        })
        this.topicEntry('排除主题', this.filterExcludeTopics.length, () => {
          this.filterSubPanel = 'excludeTopics';
        })
        this.filterGroup('status', '状态', ['全部', '连载', '完结'])
        this.filterGroup('eps', '话数', ['全部', '单话 (1话)', '短篇 (2-5话)', '中篇 (6-20话)', '长篇 (21-100话)', '超长篇 (100话以上)'])
        this.filterGroup('pages', '页数', ['全部', '少页 (<50页)', '中等 (50-200页)', '多页 (200-500页)', '超多页 (500页以上)'])
        Row().height(12)
      } else {
        // 子面板：标签选择列表
        Row() {
          SymbolGlyph($r('sys.symbol.chevron_left'))
            .fontSize(20)
            .fontColor([COLOR_TEXT_TITLE])
            .padding(4)
            .onClick(() => {
              this.filterSubPanel = '';
            })
          Text(this.filterSubPanel === 'topics' ? '选择主题' : '排除主题')
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT_TITLE)
            .margin({ left: 8 })
            .layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        List({ space: 0 }) {
          ForEach(this.TOPIC_OPTIONS, (opt: string, index: number) => {
            ListItem() {
              Column() {
                Row() {
                  Text(opt)
                    .fontSize(15)
                    .fontColor(this.isTopicSelected(opt) ? this.appearanceColors.primary : COLOR_TEXT_TITLE)
                    .fontWeight(this.isTopicSelected(opt) ? FontWeight.Medium : FontWeight.Normal)
                    .layoutWeight(1)
                  if (this.isTopicSelected(opt)) {
                    SymbolGlyph($r('sys.symbol.checkmark'))
                      .fontSize(18)
                      .fontColor([this.appearanceColors.primary])
                  }
                }
                .width('100%')
                .height(48)
                .padding({ left: 14, right: 14 })
                .backgroundColor(this.isTopicSelected(opt) ? this.appearanceColors.tint : Color.Transparent)
                .onClick(() => this.toggleTopic(opt, this.filterSubPanel === 'excludeTopics'))
              }
              .width('100%')
            }
          }, (opt: string) => opt)
        }
        .width('100%')
        .height(320)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
        .backgroundColor(COLOR_CARD)
        .borderRadius(16)
      }
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: 20 })
    .backgroundColor(COLOR_BG)
  }

  private isTopicSelected(opt: string): boolean {
    let arr = this.filterSubPanel === 'topics' ? this.filterTopics : this.filterExcludeTopics;
    return arr.indexOf(opt) >= 0;
  }

  /** 主题入口行（点击弹子列表） */
  @Builder
  topicEntry(title: string, count: number, onOpen: () => void) {
    Row() {
      Text(title)
        .fontSize(15)
        .fontColor(COLOR_TEXT_TITLE)
        .layoutWeight(1)
      Text(count > 0 ? '已选 ' + count : '全部')
        .fontSize(13)
        .fontColor(count > 0 ? this.appearanceColors.primary : COLOR_TEXT_HINT)
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(16)
        .fontColor([COLOR_TEXT_DISABLED])
        .margin({ left: 4 })
    }
    .width('100%')
    .height(44)
    .padding({ left: 4, right: 8 })
    .onClick(() => onOpen())
  }

  /** 单选组（读 this 状态，响应式） */
  @Builder
  filterGroup(kind: string, title: string, options: string[]) {
    Column({ space: 0 }) {
      Text(title)
        .fontSize(13)
        .fontColor(COLOR_TEXT_HINT)
        .width('100%')
        .margin({ bottom: 6 })
      Flex({ wrap: FlexWrap.Wrap, direction: FlexDirection.Row }) {
        ForEach(options, (opt: string) => {
          Text(opt)
            .fontSize(13)
            .fontColor(this.currentFilterValue(kind) === opt ? this.appearanceColors.onPrimary : COLOR_TEXT_TITLE)
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .backgroundColor(this.currentFilterValue(kind) === opt ? this.appearanceColors.primary : COLOR_CARD)
            .borderRadius(14)
            .margin({ right: 8, bottom: 8 })
            .onClick(() => this.setFilterValue(kind, opt))
        }, (opt: string) => opt)
      }
      .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  private currentFilterValue(kind: string): string {
    if (kind === 'status') {
      return this.filterStatus;
    }
    if (kind === 'eps') {
      return this.filterEps;
    }
    return this.filterPages;
  }

  private setFilterValue(kind: string, value: string): void {
    if (kind === 'status') {
      this.filterStatus = value;
    } else if (kind === 'eps') {
      this.filterEps = value;
    } else {
      this.filterPages = value;
    }
    this.load(true);
  }
}
