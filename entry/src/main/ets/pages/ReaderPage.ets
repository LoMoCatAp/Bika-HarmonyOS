import { ACCENT_COLORS_KEY, AccentColors, DEFAULT_ACCENT_COLORS } from '../common/AppearanceAccent';
import { immersiveCapsuleTint } from '../common/ImmersiveMaterialLevel';
import { router, window, curves, CommonModifier, SegmentButtonV2Items } from '@kit.ArkUI';
import { unifiedDataChannel } from '@kit.ArkData';
import { inputConsumer, KeyCode } from '@kit.InputKit';
import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker, fileUri } from '@kit.CoreFileKit';
import { showImmersiveToast } from '../common/ImmersiveToast';
import { WindowHelper } from '../common/WindowHelper';
import { GlassCapsuleMaterial, noImmersiveMaterial, compatibleSheetOptions, compatibleMenuOptions } from '../common/CompatibleMaterial';
import { ApiService } from '../network/ApiService';
import { ReaderChapterCache, ReaderChapter, ReaderImage } from '../common/ReaderChapterCache';
import { NetImage } from '../components/NetImage';
import { ReaderLayoutOptions } from '../components/ReaderLayoutOptions';
import { GlassActionButton } from '../components/GlassActionButton';
import { ReaderSettingSegments, ReaderSettingSelect, ReaderSettingToggle } from '../components/ReaderSettingSegments';
import { ReaderStatusIndicator } from '../components/ReaderStatusIndicator';
import { ReaderCurlPager } from '../components/ReaderCurlPager';
import { ReaderCurlController } from '../models/ReaderCurlController';
import { ReaderLayoutTransition } from '../components/ReaderLayoutTransition';
import { ReaderLayoutTransitionController } from '../models/ReaderLayoutTransitionController';
import {
  ReaderPaperRect, READER_PAGE_GAP, readerPaperImageRect, readerPaperPairRects, readerTwoPageWidth
} from '../models/ReaderSpineMesh';
import {
  ReaderTurnEffect, normalizeReaderTurnEffect, readerBoundarySwipeDelta, readerSideTapDelta
} from '../models/ReaderCurlGeometry';
import { ReaderWidthOptions } from '../components/ReaderWidthOptions';
import {
  ReaderPageLayout, ReaderPageSpread, normalizeReaderPageLayout, normalizeReaderStripWidth, useReaderDoublePage, isReaderWideImage,
  buildReaderPageSpreads, readerSpreadIndex, readerSpreadPages, adjacentReaderSpreadPage, readerPageRange
} from '../models/ReaderPageSpread';
import { ChapterDownloadSheet } from '../components/ChapterDownloadSheet';
import { ImageLoader } from '../common/ImageLoader';
import { exportImagesZip, exportImagesPdf } from '../common/ExportUtils';
import { ComicDetailViewModel, EpViewModel } from '../models/Comic';
import { CacheManager } from '../common/CacheManager';
import {
  CONTINUATION_READING_KEY,
  CurrentReadingState,
  publishContinuationRoute,
  clearContinuationRoute,
  readContinuationRoute,
  ContinuationRouteState,
  ROUTE_READER
} from '../common/ContinuationState';
import { DownloadManager } from '../common/DownloadManager';
import {
  COLOR_READER_TEXT_MUTED,
  COLOR_READER_BG,
  COLOR_BG,
  COLOR_TEXT_HINT,
  COLOR_TEXT_TITLE,
  COLOR_TEXT_SECONDARY,
  COLOR_DIVIDER,
  COLOR_CARD,
  COLOR_WHITE
} from '../common/Constants';

const READER_SINGLE_PAGE_MAX_WIDTH: number = 780;
const READER_CONTROLS_FADE_MS: number = 180;
const READER_CONTROLS_REVEAL_TIMEOUT_MS: number = 200;
const READER_SETTINGS_TABS: SegmentButtonV2Items = new SegmentButtonV2Items([
  { text: '阅读' }, { text: '显示' }
]);
const READER_MODES: SegmentButtonV2Items = new SegmentButtonV2Items([
  { text: '翻页' }, { text: '条漫' }
]);
const READER_DIRECTION_OPTIONS: SelectOption[] = [
  { value: '从左到右' }, { value: '从右到左' }, { value: '从上到下' }
];
interface ReaderAutoSpeed {
  key: string;
  label: string;
  stripVpPerSecond: number;
  pageIntervalMs: number;
}

const READER_AUTO_SPEEDS: ReaderAutoSpeed[] = [
  { key: 'slowest', label: '极慢', stripVpPerSecond: 26, pageIntervalMs: 16000 },
  { key: 'slow', label: '慢', stripVpPerSecond: 52, pageIntervalMs: 10000 },
  { key: 'normal', label: '适中', stripVpPerSecond: 104, pageIntervalMs: 6000 },
  { key: 'fast', label: '快', stripVpPerSecond: 208, pageIntervalMs: 3500 },
  { key: 'fastest', label: '极快', stripVpPerSecond: 360, pageIntervalMs: 2300 }
];
const READER_AUTO_SPEED_DEFAULT: number = 2;
const READER_AUTO_SPEED_OPTIONS: SelectOption[] = READER_AUTO_SPEEDS.map((speed: ReaderAutoSpeed): SelectOption => ({
  value: speed.label
}));
const READER_AUTO_BUTTON_SPRING = curves.springMotion(0.28, 0.65);
const READER_CHAPTER_SWIPE_MS: number = 2000;
const READER_ORIENTATIONS: string[] = ['system', 'portrait', 'landscape'];
const READER_ORIENTATION_OPTIONS: SelectOption[] = [
  { value: '跟随系统' }, { value: '锁定竖屏' }, { value: '锁定横屏' }
];

/**
 * 阅读器页面（
 * 5 种阅读模式 + 沉浸工具栏 + 设置面板）
 */

interface ReaderBoundarySwipe {
  id: number;
  x: number;
  y: number;
  atStart: boolean;
  atEnd: boolean;
  mode: number;
  revision: number;
  generation: number;
  navigationId: number;
}

interface ReaderChapterSwipeConfirmation {
  delta: number;
  mode: number;
  generation: number;
  startedAt: number;
}

interface ReaderRouterParams {
  comicId: string;
  comicTitle: string;
  epsCount: number;
  currentOrder: number;
  localDir?: string;
  localCount?: number;
  offlineOnly?: boolean;
  localChapterOrders?: number[];
  coverUrl?: string;
}

type ChapterLanding = 'resume' | 'first' | 'last';

/** LazyForEach 数据源 */
class ImageDataSource implements IDataSource {
  private images: ReaderImage[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.images.length;
  }

  getData(index: number): ReaderImage {
    return this.images[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    let pos = this.listeners.indexOf(listener);
    if (pos >= 0) {
      this.listeners.splice(pos, 1);
    }
  }

  reload(images: ReaderImage[]): void {
    this.images = images;
    this.listeners.forEach(l => l.onDataReloaded());
  }

  getAll(): ReaderImage[] {
    return this.images;
  }
}

/** 标题栏及底部栏的外层只承载布局，显式关闭整行材质。 */
class ReaderBarBackground extends CommonModifier {
  applyNormalAttribute(instance: CommonAttribute): void {
    instance.backgroundColor(Color.Transparent);
    instance.backgroundBlurStyle(BlurStyle.NONE);
    const empty = noImmersiveMaterial();
    if (empty !== undefined) {
      instance.systemMaterial(empty);
    }
  }
}

@Entry
@Component
struct ReaderPage {
  @StorageProp(ACCENT_COLORS_KEY) appearanceColors: AccentColors = DEFAULT_ACCENT_COLORS;
  @StorageProp('bika_material_level') readerMaterialLevel: string = 'EXQUISITE';
  @StorageProp('bika_material_style') materialStyle: string = 'THIN';
  private readonly readerBarBackground: ReaderBarBackground = new ReaderBarBackground();
  @State @Watch('syncReaderSystemBars') showControls: boolean = true;
  @State readerControlsFadingOut: boolean = false;
  private readerControlsTransitionId: number = 0;
  private readerControlsRevealPending: boolean = false;
  private readerControlsRevealTimer: number = -1;
  private readerShownTopInset: number = 0;
  private readerShownBottomInset: number = 0;
  @State currentVisibleIndex: number = 0;
  @State @Watch('syncReaderSystemBars') totalImages: number = 0;
  @State @Watch('syncReaderSystemBars') isLoading: boolean = true;
  @State @Watch('syncReaderSystemBars') errorText: string = '';
  @State currentOrder: number = 1;
  @State epsCount: number = 1;
  @State comicTitle: string = '';
  @State hasPrevChapter: boolean = false;
  @State hasNextChapter: boolean = false;
  @State isZoomed: boolean = false;
  @State zoomScale: number = 1.0;
  /** 阅读模式：0 左→右 1 右→左 2 上→下单页 3 条漫(有隙) 4 条漫(无缝，默认) */
  @State readingMode: number = 4;
  private lastPagedReadingMode: number = 0;
  private lastStripReadingMode: number = 4;
  @State pageLayout: ReaderPageLayout = 'auto';
  @State turnEffect: ReaderTurnEffect = 'slide';
  @State curlRevision: number = 0;
  private turnEffectChangeId: number = 0;
  private curlController: ReaderCurlController = new ReaderCurlController();
  @State stripReaderWidth: number = 780;
  private stripWidthChangeId: number = 0;
  private stripRelocating: boolean = false;
  private stripInitialIndex: number = 0;
  private stripSaveTimer: number = -1;
  private warmChapterTimer: number = -1;
  private warmChapterEdges: number = 0;
  private chapterCache: ReaderChapterCache | null = null;
  private readerAccount: string | undefined = undefined;
  @State changingChapter: boolean = false;
  private pendingStripEnd: boolean = false;
  @State firstImageSingle: boolean = false;
  @State doublePageActive: boolean = false;
  @State pageSpreads: ReaderPageSpread[] = [];
  @State pagerDisplayIndex: number = 0;
  @State pagerRelocating: boolean = false;
  private widePageIndices: Set<number> = new Set();
  @State readerViewportHeight: number = 0;
  @State readerImageRatios: Map<number, number> = new Map();
  private readerDecodedImages: Map<number, number> = new Map();
  private readerLayoutTransition: ReaderLayoutTransitionController = new ReaderLayoutTransitionController();
  private pagerLayoutRevision: number = 0;
  private pagerAnimating: boolean = false;
  private readerBoundarySwipe: ReaderBoundarySwipe | null = null;
  private chapterSwipeConfirmation: ReaderChapterSwipeConfirmation | null = null;
  private pagerRebuildPending: boolean = false;
  private pagerAnimationTimer: number = -1;
  private pageLayoutChangeId: number = 0;
  private firstImageChangeId: number = 0;
  private committedFirstImageSingle: boolean = false;
  /** 音量键翻页开关 */
  @State volumeTurnEnabled: boolean = true;
  /** 动画总开关 */
  @StorageProp('bika_animations') animationsOn: boolean = true;
  /** 页码胶囊提示 */
  @State pageTipVisible: boolean = false;
  @State pageTipText: string = '';
  private pageTipTimer: number = -1;
  /** 底栏整栏进度模式：拖动只预览，松手跳页，空闲 3 秒恢复按钮。 */
  @State progressMode: boolean = false;
  @State autoReading: boolean = false;
  @State autoReadPaused: boolean = false;
  @State autoReadButtonPressed: boolean = false;
  @State autoReadSpeed: number = READER_AUTO_SPEED_DEFAULT;
  private autoReadTimer: number = -1;
  private autoReadScheduleId: number = 0;
  private autoReadStripMoving: boolean = false;
  private autoReadHideControls: boolean = false;
  private autoReadPageStartedAt: number = -1;
  private autoReadImageWaitStartedAt: number = -1;
  @State progressPage: number = 1;
  @State progressDragging: boolean = false;
  @State progressPreviewSource: string | PixelMap | null = null;
  private progressPreviewIndex: number = -1;
  private progressPreviewTimer: number = -1;
  private progressPreviewRequest: number = 0;
  private progressTouching: boolean = false;
  private progressCancelled: boolean = false;
  private progressAppliedPage: number = -1;
  private progressRestoreTimer: number = -1;
  private progressNavigationId: number = 0;
  /** 本次漫画区触摸已用于收起滑条或暂停自动阅读，不再触发工具栏切换。 */
  private readerContentTouchRestoredProgress: boolean = false;
  /** 底部弹窗（单例，按类型分发：settings/saveImage/export/saveFile） */
  @State @Watch('syncReaderSystemBars') showSheet: boolean = false;
  @State sheetKind: string = '';
  @State readerDownloadChapters: EpViewModel[] = [];
  @State downloadSelected: number[] = [];
  @State readerDownloadBusy: boolean = false;
  private readerDownloadComic: ComicDetailViewModel | null = null;
  private readerDownloadActionId: number = 0;
  @State downloadMenuVisible: boolean = false;
  @State exporting: boolean = false;
  @State exportFilePath: string = '';
  @State exportFileName: string = '';
  /** 单页模式的当前页（切换模式时保留阅读位置） */
  @State swiperIndex: number = 0;
  /** 单页模式控制器（非受控 index，避免手势被状态回写打断） */
  private swiperController: SwiperController = new SwiperController();
  @State showSettings: boolean = false;
  /** 阅读亮度（0.1 ~ 1.0，-1 表示跟随系统） */
  @State readerBrightness: number = -1;
  /** 屏幕方向：system | portrait | landscape */
  @State orientation: string = 'system';
  @StorageProp('topSafeHeight') topSafeHeight: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafeHeight: number = 0;
  /** 顶部与底部胶囊使用当前窗口安全区，不修改全局布局数据。 */
  @State readerTopInset: number = 0;
  @State readerBottomInset: number = 0;
  @State readerWindowHeight: number = 0;
  @State readerWindowWidth: number = 0;
  @State readerLeftInset: number = 0;
  @State readerRightInset: number = 0;
  @State readerSettingsTab: number = 0;
  private readerSettingsController: SwiperController = new SwiperController();
  @State readerShowStatus: boolean = false;
  @State readerPageVisible: boolean = true;
  private readerStatusChangeId: number = 0;
  @State readerSettingsMeasuredHeight: number = 0;
  private readerWindow: window.Window | undefined = undefined;
  private readerWindowActive: boolean = false;
  private readerSystemBarsVisible: boolean | undefined = true;
  private readerWindowStatusListener = (status: window.WindowStatusType): void => {
    if (this.readerWindowActive &&
      (status === window.WindowStatusType.FULL_SCREEN || status === window.WindowStatusType.MAXIMIZE)) {
      // 小窗／分屏返回全屏后，重新应用当前阅读状态。
      this.readerSystemBarsVisible = undefined;
      this.syncReaderSystemBars();
    }
  };
  private readerAvoidAreaListener = (options: window.AvoidAreaOptions): void => {
    if (options.type === window.AvoidAreaType.TYPE_SYSTEM || options.type === window.AvoidAreaType.TYPE_CUTOUT ||
      options.type === window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR) {
      this.updateReaderInsets();
    }
  };

  private readerWindowSizeListener = (size: window.Size): void => {
    if (!this.readerWindowActive) {
      return;
    }
    this.updateReaderWindowSize(size.width, size.height);
    this.updateReaderInsets();
  };

  private comicId: string = '';
  private coverUrl: string = '';
  private offlineOnly: boolean = false;
  private localChapterOrders: number[] = [];
  /** 是否本地离线阅读模式 */
  private apiService: ApiService = ApiService.getInstance();
  private generation: number = 0;
  /** 忽略已被下一次模式选择或页面退出取代的设置操作。 */
  private readingModeChangeId: number = 0;
  private scrollScroller: Scroller = new Scroller();
  private listScroller: Scroller = new Scroller();
  private imageDataSource: ImageDataSource = new ImageDataSource();

  async aboutToAppear(): Promise<void> {
    this.observeReaderInsets();
    let cache = await CacheManager.getInstance();
    if (!this.readerWindowActive) {
      return;
    }
    const savedMode = cache.getSetting('reader_mode', '4');
    this.readingMode = /^[0-4]$/.test(savedMode) ? Number(savedMode) : 4;
    this.pageLayout = normalizeReaderPageLayout(cache.getSetting('reader_page_layout', 'auto'));
    this.turnEffect = normalizeReaderTurnEffect(cache.getSetting('reader_turn_effect', 'slide'));
    this.stripReaderWidth = normalizeReaderStripWidth(cache.getSetting('reader_strip_width', '780'));
    this.volumeTurnEnabled = cache.getSetting('reader_volume_turn', 'true') === 'true';
    this.readerShowStatus = cache.getSetting('reader_show_status', 'false') === 'true';
    const savedSpeed = cache.getSetting('reader_auto_read_speed', '');
    const speedIndex = READER_AUTO_SPEEDS.findIndex((speed: ReaderAutoSpeed): boolean => speed.key === savedSpeed);
    // 旧版的 0、1、2 对应慢、适中、快。
    this.autoReadSpeed = speedIndex >= 0 ? speedIndex :
      /^[0-2]$/.test(savedSpeed) ? Number(savedSpeed) + 1 : READER_AUTO_SPEED_DEFAULT;
    if (this.readingMode <= 2) {
      this.lastPagedReadingMode = this.readingMode;
    } else {
      this.lastStripReadingMode = this.readingMode;
    }
    let params = router.getParams() as ReaderRouterParams;
    if (params) {
      this.comicId = params.comicId;
      this.comicTitle = params.comicTitle || '';
      this.coverUrl = params.coverUrl || '';
      this.epsCount = params.epsCount || 1;
      this.currentOrder = params.currentOrder || 1;
      this.offlineOnly = params.offlineOnly === true;
      this.localChapterOrders = (params.localChapterOrders ?? [])
        .filter((order: number): boolean => Number.isInteger(order) && order > 0)
        .sort((a: number, b: number): number => a - b);
    }
    this.firstImageSingle = cache.getSetting('reader_first_single_' + encodeURIComponent(this.comicId), 'false') === 'true';
    this.committedFirstImageSingle = this.firstImageSingle;
    this.updateChapterButtons();
    await this.loadImagesWithCache(this.currentOrder, 'resume', params?.localDir, params?.localCount);
  }

  private updateReaderWindowSize(width: number, height: number, inPixels: boolean = true): void {
    if (Number.isFinite(width) && width > 0) {
      const next = inPixels ? this.getUIContext().px2vp(width) : width;
      if (Math.abs(this.readerWindowWidth - next) > 0.5) {
        this.readerWindowWidth = next;
      }
    }
    this.updateReaderWindowHeight(height, inPixels);
    this.rebuildPageSpreads();
  }

  private updateReaderWindowHeight(height: number, inPixels: boolean = true): void {
    if (!Number.isFinite(height) || height <= 0) {
      return;
    }
    const next = inPixels ? this.getUIContext().px2vp(height) : height;
    if (Math.abs(this.readerWindowHeight - next) > 0.5) {
      this.readerWindowHeight = next;
    }
  }

  private updateReaderWindowMetrics(): void {
    const win = this.readerWindow;
    if (win !== undefined) {
      const rect = win.getWindowProperties().windowRect;
      this.updateReaderWindowSize(rect.width, rect.height);
      this.updateReaderInsets();
    }
  }

  private updateReaderInsets(): void {
    const win = this.readerWindow;
    if (win === undefined) {
      return;
    }
    const systemArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
    const cutoutArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
    const navigationArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
    this.readerTopInset = this.getUIContext().px2vp(Math.max(systemArea.topRect.height, cutoutArea.topRect.height));
    this.readerBottomInset = this.getUIContext().px2vp(Math.max(
      systemArea.bottomRect.height, cutoutArea.bottomRect.height, navigationArea.bottomRect.height));
    this.readerLeftInset = this.getUIContext().px2vp(Math.max(
      systemArea.leftRect.width, cutoutArea.leftRect.width, navigationArea.leftRect.width));
    this.readerRightInset = this.getUIContext().px2vp(Math.max(
      systemArea.rightRect.width, cutoutArea.rightRect.width, navigationArea.rightRect.width));
    this.rebuildPageSpreads();
    this.finishReaderControlsWhenInsetsReady();
  }

  private isImmersiveReading(): boolean {
    return this.readerPageVisible && !this.showControls && !this.showSheet && !this.isLoading &&
      this.errorText.length === 0 && this.totalImages > 0;
  }

  private syncReaderSystemBars(): void {
    const win = this.readerWindow;
    const visible = this.readerControlsRevealPending || this.readerControlsFadingOut || !this.isImmersiveReading();
    if (!this.readerWindowActive || win === undefined || visible === this.readerSystemBarsVisible) {
      return;
    }
    this.readerSystemBarsVisible = visible;
    WindowHelper.setReaderSystemBars(win, visible,
      this.animationsOn && this.readerPageVisible && !this.readerControlsRevealPending);
  }

  private observeReaderInsets(): void {
    this.readerTopInset = this.topSafeHeight;
    this.readerBottomInset = this.bottomSafeHeight;
    this.readerWindowActive = true;
    window.getLastWindow(getContext(this)).then((win: window.Window) => {
      if (!this.readerWindowActive) {
        return;
      }
      this.readerWindow = win;
      this.updateReaderWindowMetrics();
      this.syncReaderSystemBars();
      win.on('windowSizeChange', this.readerWindowSizeListener);
      win.on('avoidAreaChange', this.readerAvoidAreaListener);
      win.on('windowStatusDidChange', this.readerWindowStatusListener);
    }).catch((err: Error) => {
      console.warn('[ReaderPage] window metrics unavailable: ' + JSON.stringify(err));
    });
  }

  private stopObservingReaderInsets(): void {
    this.readerWindowActive = false;
    this.cancelReaderControlsTransition();
    const win = this.readerWindow;
    this.readerWindow = undefined;
    if (win !== undefined) {
      WindowHelper.setReaderSystemBars(win, true, false);
      try {
        win.off('windowStatusDidChange', this.readerWindowStatusListener);
      } catch (err) {
        console.warn('[ReaderPage] remove window status listener failed: ' + JSON.stringify(err));
      }
      try {
        win.off('windowSizeChange', this.readerWindowSizeListener);
      } catch (err) {
        console.warn('[ReaderPage] remove window size listener failed: ' + JSON.stringify(err));
      }
      try {
        win.off('avoidAreaChange', this.readerAvoidAreaListener);
      } catch (err) {
        console.warn('[ReaderPage] remove top safe area listener failed: ' + JSON.stringify(err));
      }
    }
  }

  /** 本地优先：当前话已下载则读本地，否则回退在线 */
  /** 切话前保留当前画面。目录准备好再一次性切换，失败时可以继续阅读原话。 */
  private async loadImagesWithCache(order: number = this.currentOrder, landing: ChapterLanding = 'resume',
    localDir: string = '', localCount: number = 0): Promise<void> {
    if (this.changingChapter || !this.readerWindowActive) {
      return;
    }
    const switching = this.totalImages > 0;
    const generation = this.generation;
    const comicId = this.comicId;
    this.changingChapter = true;
    this.cancelChapterSwipe();
    this.resetProgressControl();
    if (!switching) {
      this.isLoading = true;
      this.errorText = '';
    }
    try {
      const cache = CacheManager.getInstanceIfReady() ?? await CacheManager.getInstance();
      if (this.chapterCache === null) {
        this.readerAccount = cache.getEmail();
        this.chapterCache = new ReaderChapterCache(comicId, this.offlineOnly);
      }
      const chapter = await this.chapterCache.load(order, localDir, localCount);
      if (!this.readerWindowActive || generation !== this.generation || comicId !== this.comicId ||
        cache.getEmail() !== this.readerAccount) {
        return;
      }
      this.applyReaderChapter(cache, order, chapter, landing);
    } catch (error) {
      if (!this.readerWindowActive || generation !== this.generation || comicId !== this.comicId) {
        return;
      }
      const message = (error as Error).message || '加载图片失败，请重试';
      if (switching) {
        showImmersiveToast({ message, duration: 1800 });
      } else {
        this.errorText = message;
      }
    } finally {
      if (this.readerWindowActive) {
        this.isLoading = false;
        this.changingChapter = false;
      }
    }
  }

  private applyReaderChapter(cache: CacheManager, order: number, chapter: ReaderChapter, landing: ChapterLanding): void {
    this.cancelChapterWarmup();
    this.curlController.cancel();
    this.generation++;
    this.progressNavigationId++;
    this.resetPageSpreads();
    // 原生滚动控制器与章节节点同寿命，旧节点卸载时不能解绑新章节。
    if (order !== this.currentOrder) {
      this.curlController = new ReaderCurlController();
      this.swiperController = new SwiperController();
      this.scrollScroller = new Scroller();
      this.listScroller = new Scroller();
    }
    this.currentOrder = order;
    this.updateChapterButtons();
    this.chapterCache?.retain([this.adjacentChapter(-1), order, this.adjacentChapter(1)]);
    this.zoomScale = 1;
    this.isZoomed = false;
    this.imageDataSource = new ImageDataSource();
    this.imageDataSource.reload(chapter.images);
    this.totalImages = chapter.images.length;
    this.restoreLastPage(cache, landing);
    this.publishCurrentReading();
    try {
      cache.saveReaderVisit(this.comicId, this.comicTitle, order, this.coverUrl, this.currentVisibleIndex,
        chapter.newPages === undefined ? undefined : JSON.stringify(chapter.newPages));
      chapter.newPages = undefined;
    } catch (_error) {
      console.warn('[ReaderPage] chapter metadata could not be saved');
    }
  }

  private cancelChapterWarmup(): void {
    if (this.warmChapterTimer >= 0) {
      clearTimeout(this.warmChapterTimer);
      this.warmChapterTimer = -1;
    }
    this.warmChapterEdges = 0;
  }

  private warmAdjacentChapter(delta: number): void {
    const order = this.adjacentChapter(delta);
    if (order <= 0 || this.chapterCache === null) {
      return;
    }
    const generation = this.generation;
    const fromEnd = delta < 0;
    this.chapterCache.warm(order, fromEnd, (): boolean => {
      return this.readerWindowActive && this.readerPageVisible && this.generation === generation &&
        (this.warmChapterEdges & (delta < 0 ? 1 : 2)) !== 0;
    });
  }

  /** 可见页就绪后再预读，快速拖过边界或切到后台时取消。 */
  private scheduleChapterWarmup(): void {
    if (this.chapterCache === null || !this.readerPageVisible || this.changingChapter) {
      return;
    }
    const spread = this.readingMode <= 2 ? this.pageSpreads[this.pagerDisplayIndex] : undefined;
    const first = spread?.first ?? this.currentVisibleIndex;
    const last = spread?.last ?? first;
    const edges = (this.hasPrevChapter && first < 3 ? 1 : 0) |
      (this.hasNextChapter && last >= this.totalImages - 3 ? 2 : 0);
    if (edges === this.warmChapterEdges) {
      return;
    }
    this.cancelChapterWarmup();
    if (edges === 0 || !this.readerDecodedImages.has(first) || !this.readerDecodedImages.has(last)) {
      return;
    }
    this.warmChapterEdges = edges;
    this.warmChapterTimer = setTimeout((): void => {
      this.warmChapterTimer = -1;
      if ((edges & 1) !== 0) {
        this.warmAdjacentChapter(-1);
      }
      if ((edges & 2) !== 0) {
        this.warmAdjacentChapter(1);
      }
    }, 180);
  }

  onBack(): void {
    router.back();
  }

  private cancelReaderControlsTransition(): void {
    this.readerControlsTransitionId++;
    this.readerControlsFadingOut = false;
    this.clearReaderControlsReveal();
  }

  private clearReaderControlsReveal(): void {
    this.readerControlsRevealPending = false;
    if (this.readerControlsRevealTimer >= 0) {
      clearTimeout(this.readerControlsRevealTimer);
      this.readerControlsRevealTimer = -1;
    }
  }

  private finishReaderControlsWhenInsetsReady(): void {
    if (this.readerControlsRevealPending && this.readerTopInset >= this.readerShownTopInset - 0.5 &&
      this.readerBottomInset >= this.readerShownBottomInset - 0.5) {
      this.finishReaderControlsReveal(this.readerControlsTransitionId);
    }
  }

  private finishReaderControlsReveal(transition: number): void {
    if (transition !== this.readerControlsTransitionId || !this.readerControlsRevealPending ||
      !this.readerPageVisible || !this.readerWindowActive) {
      return;
    }
    this.clearReaderControlsReveal();
    this.animateReaderControls(true);
  }

  private animateReaderControls(show: boolean): void {
    this.readerControlsFadingOut = this.animationsOn && !show && this.showControls;
    if (!this.animationsOn || this.showControls === show) {
      this.showControls = show;
      return;
    }
    const transition = this.readerControlsTransitionId;
    this.getUIContext().animateTo({
      duration: READER_CONTROLS_FADE_MS,
      curve: Curve.EaseOut,
      onFinish: (): void => {
        if (transition === this.readerControlsTransitionId && this.readerControlsFadingOut) {
          this.readerControlsFadingOut = false;
          this.syncReaderSystemBars();
        }
      }
    }, (): void => {
      this.showControls = show;
    });
  }

  toggleControls(): void {
    const show = !this.showControls && !this.readerControlsRevealPending;
    this.cancelReaderControlsTransition();
    // 关闭时保留正在淡出的内容形态，重新打开前再恢复按钮。
    this.resetProgressControl(this.showControls);
    if (this.showControls) {
      this.readerShownTopInset = this.readerTopInset;
      this.readerShownBottomInset = this.readerBottomInset;
    }
    if (show && this.animationsOn && this.readerWindow !== undefined && this.readerSystemBarsVisible === false) {
      this.readerControlsRevealPending = true;
      const transition = this.readerControlsTransitionId;
      this.readerControlsRevealTimer = setTimeout((): void => this.finishReaderControlsReveal(transition),
        READER_CONTROLS_REVEAL_TIMEOUT_MS);
      this.syncReaderSystemBars();
      this.finishReaderControlsWhenInsetsReady();
      return;
    }
    this.animateReaderControls(show);
    this.syncReaderSystemBars();
  }

  /** 只监听漫画区，不消费手势；翻页、滚动、缩放仍交给原生组件。 */
  private onReaderContentTouch(event: TouchEvent): void {
    if (event.type === TouchType.Cancel || event.touches.length > 1) {
      this.cancelChapterSwipe();
    }
    if (event.type === TouchType.Down) {
      this.pendingStripEnd = false;
      const restoreProgress = this.showControls && this.progressMode;
      this.readerContentTouchRestoredProgress = restoreProgress || this.autoReading;
      if (this.readerContentTouchRestoredProgress) {
        this.cancelChapterSwipe();
      }
      if (this.autoReading) {
        this.stopAutoReading(true);
      }
      if (restoreProgress) {
        this.resetProgressControl();
      }
    } else if (event.type === TouchType.Cancel) {
      this.readerContentTouchRestoredProgress = false;
    }
    // Up 后保留标记，直到本次 click 或下一次 Down，避免同一次轻触再关掉工具栏。
  }

  private onReaderContentClick(): void {
    this.cancelChapterSwipe();
    if (this.showControls && this.progressMode) {
      // 兼容没有 TouchDown 的点击激活，同样走已有的恢复动画。
      this.resetProgressControl();
    } else if (!this.readerContentTouchRestoredProgress) {
      this.toggleControls();
    }
    this.readerContentTouchRestoredProgress = false;
  }

  private stopAutoReading(allowResume: boolean = false): void {
    this.autoReadPaused = allowResume && (this.autoReading || this.autoReadPaused);
    this.autoReading = false;
    if (!this.autoReadPaused) {
      this.autoReadButtonPressed = false;
    }
    this.autoReadHideControls = false;
    this.autoReadScheduleId++;
    this.stopAutoReadStripMotion();
    this.autoReadPageStartedAt = -1;
    this.autoReadImageWaitStartedAt = -1;
    if (this.autoReadTimer >= 0) {
      clearTimeout(this.autoReadTimer);
      this.autoReadTimer = -1;
    }
  }

  private setAutoReading(enabled: boolean): void {
    if (!enabled || this.totalImages === 0 || this.isLoading || this.errorText.length > 0 || this.isZoomed) {
      this.stopAutoReading(true);
      return;
    }
    this.autoReading = true;
    this.autoReadPaused = false;
    this.autoReadHideControls = this.showControls;
    this.autoReadPageStartedAt = -1;
    this.autoReadImageWaitStartedAt = -1;
    this.scheduleAutoReading(200);
  }

  private setAutoReadSpeed(index: number): void {
    const speed = READER_AUTO_SPEEDS[index];
    if (speed === undefined || index === this.autoReadSpeed) {
      return;
    }
    this.autoReadSpeed = index;
    this.autoReadPageStartedAt = -1;
    try {
      CacheManager.getInstanceIfReady()?.saveSetting('reader_auto_read_speed', speed.key);
    } catch (_err) {
      // 当前阅读会话仍使用已选速度。
    }
    if (this.autoReading) {
      this.stopAutoReadStripMotion();
      this.scheduleAutoReading(0);
    }
  }

  private scheduleAutoReading(delay: number): void {
    if (this.autoReadTimer >= 0) {
      clearTimeout(this.autoReadTimer);
    }
    const scheduleId = ++this.autoReadScheduleId;
    this.autoReadTimer = setTimeout((): void => {
      if (scheduleId !== this.autoReadScheduleId) {
        return;
      }
      this.autoReadTimer = -1;
      this.autoReadingTick();
    }, delay);
  }

  private stopAutoReadStripMotion(): void {
    if (!this.autoReadStripMoving) {
      return;
    }
    this.autoReadStripMoving = false;
    try {
      // List 的 scrollBy 会先停止当前滚动，零位移可停在当前位置。
      this.listScroller.scrollBy(0, 0);
    } catch (_err) {
      // 离开阅读页时列表可能已经解绑。
    }
  }

  private recheckAutoReadStrip(): void {
    if (this.autoReading && this.autoReadStripMoving && this.autoReadTimer < 0) {
      this.scheduleAutoReading(0);
    }
  }

  private autoReadingTick(): void {
    if (!this.autoReading || !this.readerPageVisible || !this.readerWindowActive) {
      this.stopAutoReading();
      return;
    }
    if (this.isLoading || this.totalImages === 0 || this.errorText.length > 0 || this.isZoomed) {
      this.stopAutoReading(true);
      return;
    }
    if (this.showSheet || this.progressMode || this.downloadMenuVisible ||
      this.pagerRelocating || this.pagerAnimating || this.stripRelocating) {
      this.stopAutoReadStripMotion();
      this.autoReadPageStartedAt = -1;
      this.autoReadImageWaitStartedAt = -1;
      this.scheduleAutoReading(200);
      return;
    }
    if (this.autoReadHideControls) {
      this.autoReadHideControls = false;
      if (this.showControls) {
        this.toggleControls();
      }
    }
    try {
      if (this.readingMode <= 2) {
        this.autoTurnPage();
      } else {
        this.autoScrollStrip();
      }
    } catch (_err) {
      this.stopAutoReading(true);
      showImmersiveToast({ message: '自动阅读已暂停，请重试', duration: 1600 });
    }
  }

  private waitForAutoReadImage(): void {
    this.autoReadPageStartedAt = -1;
    const now = Date.now();
    if (this.autoReadImageWaitStartedAt < 0) {
      this.autoReadImageWaitStartedAt = now;
    }
    if (now - this.autoReadImageWaitStartedAt >= 12000) {
      this.stopAutoReading(true);
      showImmersiveToast({ message: '图片仍在加载，已暂停自动阅读', duration: 1600 });
    } else {
      this.scheduleAutoReading(250);
    }
  }

  private autoTurnPage(): void {
    const index = this.pagerDisplayIndex;
    if (!this.isReaderSpreadDecoded(index)) {
      this.waitForAutoReadImage();
      return;
    }
    this.autoReadImageWaitStartedAt = -1;
    const now = Date.now();
    if (this.autoReadPageStartedAt < 0) {
      this.autoReadPageStartedAt = now;
    }
    const wait = READER_AUTO_SPEEDS[this.autoReadSpeed].pageIntervalMs - (now - this.autoReadPageStartedAt);
    if (wait > 0) {
      this.scheduleAutoReading(wait);
      return;
    }
    const target = index + 1;
    if (target >= this.pageSpreads.length) {
      this.finishAutoReading();
      return;
    }
    if (this.usesReaderCurl()) {
      if (!this.curlController.turn(1)) {
        this.scheduleAutoReading(200);
        return;
      }
    } else {
      this.swiperController.changeIndex(target, this.animationsOn);
    }
    this.autoReadPageStartedAt = -1;
    this.scheduleAutoReading(200);
  }

  private autoScrollStrip(): void {
    const atEnd = this.listScroller.isAtEnd();
    if (!this.readerDecodedImages.has(this.currentVisibleIndex) ||
      (atEnd && !this.readerDecodedImages.has(this.totalImages - 1))) {
      this.stopAutoReadStripMotion();
      this.waitForAutoReadImage();
      return;
    }
    this.autoReadImageWaitStartedAt = -1;
    if (atEnd) {
      this.finishAutoReading();
      return;
    }
    if (!this.autoReadStripMoving) {
      this.autoReadStripMoving = true;
      this.listScroller.scrollEdge(Edge.Bottom, { velocity: READER_AUTO_SPEEDS[this.autoReadSpeed].stripVpPerSecond });
    }
  }

  private finishAutoReading(): void {
    this.stopAutoReading();
    showImmersiveToast({ message: '本话读完了', duration: 1600 });
  }

  private showReaderPageBoundary(delta: number): void {
    if (this.totalImages > 0) {
      showImmersiveToast({ message: delta < 0 ? '已经到顶啦！' : '已经到尾啦！', duration: 1500 });
    }
  }

  private cancelChapterSwipe(): void {
    this.readerBoundarySwipe = null;
    this.chapterSwipeConfirmation = null;
  }

  private canSwipeAtChapterBoundary(): boolean {
    return this.readerPageVisible && this.readerWindowActive && this.totalImages > 0 && !this.isLoading && !this.changingChapter &&
      this.errorText.length === 0 && !this.showSheet && !this.downloadMenuVisible && !this.progressMode &&
      !this.readerContentTouchRestoredProgress &&
      (this.readingMode <= 2 ? !this.pagerRelocating : !this.stripRelocating && !this.isZoomed);
  }

  private onReaderBoundaryTurn(delta: number): void {
    if (!this.canSwipeAtChapterBoundary()) {
      this.cancelChapterSwipe();
      return;
    }
    const hasChapter = delta > 0 ? this.hasNextChapter : this.hasPrevChapter;
    if (!hasChapter) {
      this.cancelChapterSwipe();
      this.showReaderPageBoundary(delta);
      return;
    }

    const now = Date.now();
    const pending = this.chapterSwipeConfirmation;
    if (pending !== null && pending.delta === delta && pending.mode === this.readingMode &&
      pending.generation === this.generation && now >= pending.startedAt &&
      now - pending.startedAt <= READER_CHAPTER_SWIPE_MS) {
      this.cancelChapterSwipe();
      if (delta > 0) {
        this.goNextChapter(true);
      } else {
        this.goPrevChapter(true);
      }
      return;
    }

    this.warmChapterEdges |= delta < 0 ? 1 : 2;
    this.warmAdjacentChapter(delta);
    this.chapterSwipeConfirmation = {
      delta: delta, mode: this.readingMode, generation: this.generation, startedAt: now
    };
    showImmersiveToast({
      message: delta > 0 ? '再滑一次进入下一话' : '再滑一次进入上一话',
      duration: READER_CHAPTER_SWIPE_MS
    });
  }

  private isStripAtStart(): boolean {
    const first = this.listScroller.getItemRect(0);
    if (first.height > 0) {
      return first.y >= -0.5;
    }
    return this.currentVisibleIndex === 0 && (this.listScroller.offset()?.yOffset ?? Infinity) <= 0.5;
  }

  private onReaderBoundaryTouch(event: TouchEvent): void {
    this.onReaderContentTouch(event);
    if (event.type === TouchType.Cancel || event.touches.length > 1) {
      return;
    }
    if (event.type === TouchType.Down) {
      const touch = event.touches[0];
      if (touch === undefined || !this.canSwipeAtChapterBoundary() ||
        (this.readingMode <= 2 && this.pagerAnimating)) {
        this.cancelChapterSwipe();
        return;
      }
      const strip = this.readingMode > 2;
      // 在触摸开始时读取真实边界。滑动到达边界的那一次只用于阅读。
      const atStart = strip ? this.isStripAtStart() : this.pageSpreads.length > 0 && this.pagerDisplayIndex === 0;
      const atEnd = strip ? this.listScroller.isAtEnd() :
        this.pageSpreads.length > 0 && this.pagerDisplayIndex === this.pageSpreads.length - 1;
      if (!atStart && !atEnd) {
        this.cancelChapterSwipe();
        return;
      }
      this.readerBoundarySwipe = {
        id: touch.id,
        x: touch.windowX,
        y: touch.windowY,
        atStart: atStart,
        atEnd: atEnd,
        mode: this.readingMode,
        revision: this.pagerLayoutRevision,
        generation: this.generation,
        navigationId: this.progressNavigationId
      };
      return;
    }
    if (event.type !== TouchType.Up) {
      return;
    }
    const start = this.readerBoundarySwipe;
    this.readerBoundarySwipe = null;
    if (start === null) {
      return;
    }
    if (start.mode !== this.readingMode || start.revision !== this.pagerLayoutRevision ||
      start.generation !== this.generation || start.navigationId !== this.progressNavigationId ||
      !this.canSwipeAtChapterBoundary()) {
      this.cancelChapterSwipe();
      return;
    }
    const end = event.changedTouches.find((touch: TouchObject): boolean => touch.id === start.id);
    if (end === undefined) {
      this.cancelChapterSwipe();
      return;
    }
    const dx = end.windowX - start.x;
    const dy = end.windowY - start.y;
    const vertical = start.mode >= 2;
    const delta = readerBoundarySwipeDelta(start.atStart, start.atEnd,
      vertical ? dy : dx, vertical ? dx : dy, start.mode === 1);
    // 图片在拖动时加载完成可能改变条漫边界，松手时再确认一次。
    if (delta === 0 || (start.mode > 2 && (delta > 0 ? !this.listScroller.isAtEnd() : !this.isStripAtStart()))) {
      this.cancelChapterSwipe();
      return;
    }
    this.onReaderBoundaryTurn(delta);
  }

  private onReaderPagerClick(x: number, width: number): void {
    this.cancelChapterSwipe();
    const delta = this.readingMode <= 1 ? readerSideTapDelta(x, width, this.readingMode === 1) : 0;
    if (delta === 0 || this.readerContentTouchRestoredProgress || this.progressMode) {
      this.onReaderContentClick();
      return;
    }
    if (this.changingChapter || this.showSheet || this.downloadMenuVisible || this.pagerRelocating || this.pagerAnimating || this.isLoading) {
      return;
    }
    const target = this.pagerDisplayIndex + delta;
    if (target < 0 || target >= this.pageSpreads.length) {
      this.showReaderPageBoundary(delta);
      return;
    }
    if (this.usesReaderCurl()) {
      this.curlController.turn(delta);
    } else {
      this.swiperController.changeIndex(target, this.animationsOn);
    }
  }

  private adjacentChapter(delta: number): number {
    if (this.offlineOnly) {
      if (delta < 0) {
        return this.localChapterOrders.filter((order: number): boolean => order < this.currentOrder).slice(-1)[0] ?? 0;
      }
      return this.localChapterOrders.find((order: number): boolean => order > this.currentOrder) ?? 0;
    }
    const target = this.currentOrder + delta;
    return target >= 1 && target <= this.epsCount ? target : 0;
  }

  private updateChapterButtons(): void {
    this.hasPrevChapter = this.adjacentChapter(-1) > 0;
    this.hasNextChapter = this.adjacentChapter(1) > 0;
  }

  private changeChapter(delta: number, fromSwipe: boolean): void {
    const order = this.adjacentChapter(delta);
    if (order === 0 || this.changingChapter || this.isLoading) {
      return;
    }
    this.stopAutoReading();
    this.persistPageIndex();
    this.loadImagesWithCache(order, fromSwipe ? (delta < 0 ? 'last' : 'first') : 'resume');
  }

  goPrevChapter(fromSwipe: boolean = false): void {
    this.changeChapter(-1, fromSwipe);
  }

  goNextChapter(fromSwipe: boolean = false): void {
    this.changeChapter(1, fromSwipe);
  }

  /** 音量键回调（官方示例写法：具名回调，off 时精确移除） */
  private volumeUpCallback = (): void => {
    this.turnByVolume(1);
  };
  private volumeDownCallback = (): void => {
    this.turnByVolume(-1);
  };
  /** 上一次音量翻页时间（防重复事件） */
  private lastVolumeTurnAt: number = 0;
  private volumeKeysRegistered: boolean = false;

  /** 音量键翻页（音量上=下一页，音量下=上一页；可在设置中关闭） */
  private registerVolumeKeys(): void {
    if (this.volumeKeysRegistered || !this.volumeTurnEnabled || !this.readerPageVisible) {
      return;
    }
    try {
      let upOptions: inputConsumer.KeyPressedConfig = {
        key: KeyCode.KEYCODE_VOLUME_UP,
        action: 1,
        isRepeat: false
      };
      inputConsumer.on('keyPressed', upOptions, this.volumeUpCallback);
      let downOptions: inputConsumer.KeyPressedConfig = {
        key: KeyCode.KEYCODE_VOLUME_DOWN,
        action: 1,
        isRepeat: false
      };
      inputConsumer.on('keyPressed', downOptions, this.volumeDownCallback);
      this.volumeKeysRegistered = true;
    } catch (err) {
      console.warn('[ReaderPage] volume key register failed: ' + JSON.stringify(err));
    }
  }

  /** 切换音量键翻页开关 */
  private toggleVolumeTurn(enabled: boolean): void {
    this.volumeTurnEnabled = enabled;
    CacheManager.getInstance().then(cache => {
      cache.saveSetting('reader_volume_turn', enabled ? 'true' : 'false');
    });
    if (!enabled) {
      this.unregisterVolumeKeys();
    } else {
      this.registerVolumeKeys();
    }
  }

  private unregisterVolumeKeys(): void {
    if (!this.volumeKeysRegistered) {
      return;
    }
    try {
      inputConsumer.off('keyPressed', this.volumeUpCallback);
      inputConsumer.off('keyPressed', this.volumeDownCallback);
      this.volumeKeysRegistered = false;
    } catch (err) {
      console.warn('[ReaderPage] volume key unregister failed');
    }
  }

  /** 按音量方向翻页（防抖 300ms，弹窗打开时不翻页） */
  private turnByVolume(delta: number): void {
    if (this.changingChapter || this.showSheet || this.downloadMenuVisible || this.progressDragging || this.progressTouching || this.pagerAnimating
      || !this.readerPageVisible) {
      return;
    }
    let now = Date.now();
    if (now - this.lastVolumeTurnAt < 300) {
      return;
    }
    this.lastVolumeTurnAt = now;
    this.pendingStripEnd = false;
    this.cancelChapterSwipe();
    if (this.autoReading) {
      this.stopAutoReading(true);
    }
    if (this.totalImages <= 0) {
      return;
    }
    try {
      let index = this.readingMode <= 2 ? this.swiperIndex : this.currentVisibleIndex;
      let target = this.readingMode <= 2 ? adjacentReaderSpreadPage(this.pageSpreads, index, delta) : index + delta;
      if (target < 0 || target >= this.totalImages) {
        this.showReaderPageBoundary(delta);
        return;
      }
      if (this.readingMode <= 2) {
        if (this.usesReaderCurl()) {
          if (this.curlController.turn(delta)) {
            this.showPageTip(target);
          }
          return;
        }
        this.progressNavigationId++;
        this.swiperIndex = target;
        this.currentVisibleIndex = target;
        this.queuePagerRelocation();
      } else {
        this.stripRelocating = false;
        this.listScroller.scrollToIndex(target, true, ScrollAlign.START);
        this.currentVisibleIndex = target;
      }
      this.persistPageIndex();
      this.showPageTip(target);
    } catch (err) {
      console.warn('[ReaderPage] volume turn failed: ' + JSON.stringify(err));
    }
  }

  private currentReaderPage(): number {
    if (this.totalImages <= 0) {
      return 0;
    }
    const index = this.readingMode <= 2 ? this.swiperIndex : this.currentVisibleIndex;
    return Math.min(this.totalImages, Math.max(1, index + 1));
  }

  private clampProgressPage(value: number): number {
    return Math.min(Math.max(1, this.totalImages), Math.max(1, Math.round(value)));
  }

  private clearProgressRestore(): void {
    if (this.progressRestoreTimer >= 0) {
      clearTimeout(this.progressRestoreTimer);
      this.progressRestoreTimer = -1;
    }
  }

  private hidePageTip(): void {
    if (this.pageTipTimer >= 0) {
      clearTimeout(this.pageTipTimer);
      this.pageTipTimer = -1;
    }
    this.pageTipVisible = false;
  }

  /** 仅切换胶囊内容；背板节点保持稳定，避免材质闪烁。 */
  private setProgressMode(enabled: boolean): void {
    if (this.progressMode === enabled) {
      return;
    }
    if (this.animationsOn && this.showControls) {
      animateTo({ duration: 180, curve: Curve.EaseOut }, () => {
        this.progressMode = enabled;
      });
    } else {
      this.progressMode = enabled;
    }
  }

  private resetProgressControl(keepLayout: boolean = false): void {
    this.clearProgressRestore();
    this.clearProgressPreview();
    const wasProgressMode = this.progressMode;
    if (!keepLayout) {
      this.setProgressMode(false);
    }
    this.progressDragging = false;
    this.progressTouching = false;
    this.progressCancelled = false;
    this.progressAppliedPage = -1;
    if (wasProgressMode) {
      this.hidePageTip();
    }
  }

  private scheduleProgressRestore(): void {
    this.clearProgressRestore();
    if (!this.progressMode) {
      return;
    }
    this.progressRestoreTimer = setTimeout(() => {
      this.progressRestoreTimer = -1;
      if (!this.progressDragging && !this.progressTouching) {
        this.resetProgressControl();
      }
    }, 3000);
  }

  private openProgressControl(): void {
    if (this.progressMode || !this.showControls || this.changingChapter || this.isLoading || this.totalImages <= 1) {
      return;
    }
    this.cancelChapterSwipe();
    if (this.autoReading) {
      this.stopAutoReading(true);
    }
    this.progressPage = this.currentReaderPage();
    this.progressDragging = false;
    this.progressTouching = false;
    this.progressCancelled = false;
    this.progressAppliedPage = -1;
    this.setProgressMode(true);
    this.scheduleProgressRestore();
  }

  private clearProgressPreview(): void {
    this.progressPreviewRequest++;
    if (this.progressPreviewTimer >= 0) {
      clearTimeout(this.progressPreviewTimer);
      this.progressPreviewTimer = -1;
    }
    this.progressPreviewIndex = -1;
    this.progressPreviewSource = null;
  }

  private updateProgressPreview(): void {
    const index = this.progressPage - 1;
    if (index === this.progressPreviewIndex) {
      return;
    }
    this.clearProgressPreview();
    this.progressPreviewIndex = index;
    const url = this.imageDataSource.getData(index)?.url;
    if (!url) {
      return;
    }
    if (url.startsWith('file://')) {
      this.progressPreviewSource = url;
      return;
    }
    const urls = this.imageDataSource.getData(index).candidates;
    for (const candidate of urls) {
      const cached = ImageLoader.getCached(candidate);
      if (cached !== null) {
        this.progressPreviewSource = cached;
        return;
      }
    }

    // 快速扫过的页只更新页码，避免逐页请求原图。
    const request = this.progressPreviewRequest;
    this.progressPreviewTimer = setTimeout((): void => {
      this.progressPreviewTimer = -1;
      this.loadProgressPreview(urls, request);
    }, 120);
  }

  private async loadProgressPreview(urls: string[], request: number): Promise<void> {
    try {
      const preview = await ImageLoader.load(urls);
      if (request === this.progressPreviewRequest) {
        this.progressPreviewSource = preview;
      }
    } catch (_err) {
      // 预览失败时保留页码，正常跳页仍交给阅读器。
    }
  }

  /** 保持图片原始索引，RTL 只反转滑块方向，不反转页码。 */
  private jumpToReaderPage(page: number): boolean {
    if (this.totalImages <= 0 || this.isLoading) {
      return false;
    }
    const target = this.clampProgressPage(page) - 1;
    this.pendingStripEnd = false;
    try {
      this.progressNavigationId++;
      this.swiperIndex = target;
      this.currentVisibleIndex = target;
      this.scheduleChapterWarmup();
      if (this.readingMode <= 2) {
        this.queuePagerRelocation();
      } else {
        this.stripRelocating = false;
        this.listScroller.scrollToIndex(target, false, ScrollAlign.START);
      }
      this.persistPageIndex();
      this.publishCurrentReading();
      return true;
    } catch (err) {
      console.warn('[ReaderPage] progress jump failed: ' + JSON.stringify(err));
      showImmersiveToast({ message: '跳页失败，请重试', duration: 1600 });
      return false;
    }
  }

  private finishProgressSeek(commit: boolean): void {
    if (!this.progressMode) {
      return;
    }
    if (commit && !this.progressCancelled) {
      const target = this.clampProgressPage(this.progressPage);
      if (this.progressAppliedPage === target || this.jumpToReaderPage(target)) {
        this.progressAppliedPage = target;
        this.progressPage = target;
      } else {
        this.progressPage = this.currentReaderPage();
      }
      this.showPageTip(this.progressPage - 1);
    } else {
      this.progressPage = this.currentReaderPage();
      this.hidePageTip();
    }
    this.progressDragging = false;
    this.clearProgressPreview();
    this.scheduleProgressRestore();
  }

  private onProgressChange(value: number, mode: SliderChangeMode): void {
    if (!this.showControls || !this.progressMode || this.totalImages <= 1 || this.isLoading) {
      return;
    }
    if (this.progressCancelled && mode !== SliderChangeMode.Begin && mode !== SliderChangeMode.Click) {
      return;
    }
    this.progressPage = this.clampProgressPage(value);
    if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
      if (mode === SliderChangeMode.Begin) {
        this.progressCancelled = false;
        this.progressAppliedPage = -1;
      }
      this.clearProgressRestore();
      this.progressDragging = true;
      this.showPageTip(this.progressPage - 1, true);
      this.updateProgressPreview();
    } else if (mode === SliderChangeMode.End) {
      this.finishProgressSeek(true);
    } else if (mode === SliderChangeMode.Click) {
      this.progressCancelled = false;
      this.progressAppliedPage = -1;
      this.finishProgressSeek(true);
    }
  }

  private onProgressTouch(event: TouchEvent): void {
    if (!this.showControls || !this.progressMode) {
      return;
    }
    if (event.type === TouchType.Down) {
      this.clearProgressRestore();
      this.progressTouching = true;
      this.progressCancelled = false;
      this.progressAppliedPage = -1;
      this.progressDragging = true;
      this.showPageTip(this.progressPage - 1, true);
      this.updateProgressPreview();
    } else if (event.type === TouchType.Up) {
      this.progressTouching = false;
      // 原始 Up 可能早于 Slider.End，只有 End/Click 的最终值负责跳页。
      this.progressDragging = false;
      this.clearProgressPreview();
      this.showPageTip(this.progressPage - 1);
      this.scheduleProgressRestore();
    } else if (event.type === TouchType.Cancel) {
      this.progressTouching = false;
      this.progressCancelled = true;
      this.finishProgressSeek(false);
    }
  }

  /** 同一枚页码 Toast 持续更新；拖动停住时也保持显示，不循环创建系统 Toast。 */
  private showPageTip(page: number, hold: boolean = false): void {
    if (this.totalImages <= 0) {
      return;
    }
    this.pageTipText = this.readingMode <= 2 && !this.progressMode
      ? readerPageRange(this.pageSpreads, page, this.totalImages)
      : this.clampProgressPage(page + 1) + ' / ' + this.totalImages;
    if (this.pageTipTimer >= 0) {
      clearTimeout(this.pageTipTimer);
      this.pageTipTimer = -1;
    }
    this.pageTipVisible = true;
    if (hold) {
      return;
    }
    this.pageTipTimer = setTimeout(() => {
      if (this.animationsOn) {
        animateTo({ duration: 260, curve: Curve.EaseIn }, () => {
          this.pageTipVisible = false;
        });
      } else {
        this.pageTipVisible = false;
      }
      this.pageTipTimer = -1;
    }, 900);
  }

  /** 切换阅读模式并保留当前阅读位置与设置面板。 */
  private async switchReadingMode(mode: number): Promise<void> {
    if (!Number.isInteger(mode) || mode < 0 || mode > 4) {
      return;
    }
    const changeId = ++this.readingModeChangeId;
    if (mode === this.readingMode) {
      return;
    }
    try {
      const cache = await CacheManager.getInstance();
      if (!this.readerWindowActive || changeId !== this.readingModeChangeId) {
        return;
      }
      if (!cache.isReady()) {
        throw new Error('设置存储尚未就绪');
      }
      cache.saveSetting('reader_mode', String(mode));
    } catch (err) {
      if (this.readerWindowActive && changeId === this.readingModeChangeId) {
        showImmersiveToast({ message: '阅读模式保存失败，请重试', duration: 2000 });
      }
      return;
    }

    // 保持原始图片下标，忽略新列表挂载时报告的临时下标。
    this.pendingStripEnd = false;
    this.resetProgressControl();
    const navigationId = ++this.progressNavigationId;
    const currentIndex = this.readingMode <= 2 ? this.swiperIndex : this.currentVisibleIndex;
    this.stripInitialIndex = currentIndex;
    this.curlController.cancel();
    this.cancelPagerAnimation();
    this.swiperIndex = currentIndex;
    this.currentVisibleIndex = currentIndex;
    this.stripRelocating = mode > 2 && this.totalImages > 0 && !this.isLoading;
    if (mode <= 2) {
      this.lastPagedReadingMode = mode;
    } else {
      this.lastStripReadingMode = mode;
    }
    this.readingMode = mode;
    this.rebuildPageSpreads(true);
    if (this.stripRelocating) {
      const generation = this.generation;
      this.getUIContext().postFrameCallback({
        onFrame: (_time: number): void => {
          if (!this.readerWindowActive || generation !== this.generation || navigationId !== this.progressNavigationId) {
            return;
          }
          try {
            this.listScroller.scrollToIndex(currentIndex, false, ScrollAlign.START);
          } catch (_error) {
            console.warn('[ReaderPage] reading position could not be restored');
          }
          this.getUIContext().postFrameCallback({
            onFrame: (_nextTime: number): void => {
              if (generation === this.generation && navigationId === this.progressNavigationId) {
                this.stripRelocating = false;
              }
            },
            onIdle: (_nextTime: number): void => {}
          });
        },
        onIdle: (_time: number): void => {}
      });
    }
  }

  /** 应用窗口方向锁定 */
  private applyOrientation(): void {
    let context = getContext(this);
    window.getLastWindow(context).then((win: window.Window) => {
      if (this.orientation === 'portrait') {
        win.setPreferredOrientation(window.Orientation.PORTRAIT);
      } else if (this.orientation === 'landscape') {
        win.setPreferredOrientation(window.Orientation.LANDSCAPE);
      } else {
        win.setPreferredOrientation(window.Orientation.UNSPECIFIED);
      }
    }).catch((err: Error) => {
      console.warn('[ReaderPage] setPreferredOrientation failed: ' + JSON.stringify(err));
    });
  }

  /** 应用窗口亮度（-1 恢复跟随系统） */
  private applyBrightness(): void {
    let context = getContext(this);
    window.getLastWindow(context).then((win: window.Window) => {
      win.setWindowBrightness(this.readerBrightness);
    }).catch((err: Error) => {
      console.warn('[ReaderPage] setWindowBrightness failed: ' + JSON.stringify(err));
    });
  }

  /** 滑动跨话只用首尾落点，目录和底栏按钮仍可恢复进度。 */
  private restoreLastPage(cache: CacheManager, landing: ChapterLanding = 'resume'): void {
    const saved = landing === 'resume' ? cache.getPageProgress(this.comicId, this.currentOrder) : 0;
    const target = landing === 'last' ? this.totalImages - 1 :
      (Number.isInteger(saved) && saved >= 0 && saved < this.totalImages ? saved : 0);
    this.currentVisibleIndex = target;
    this.swiperIndex = target;
    this.stripInitialIndex = target;
    this.rebuildPageSpreads(true);
    if (this.readingMode <= 2) {
      return;
    }
    // 直接挂载到目标页，首帧按真实条漫高度对齐。旧章回弹和占位图下标不能回写进度。
    this.pendingStripEnd = landing === 'last';
    this.stripRelocating = true;
    const generation = this.generation;
    const navigation = this.progressNavigationId;
    this.getUIContext().postFrameCallback({
      onFrame: (_time: number): void => {
        if (!this.readerWindowActive || generation !== this.generation || navigation !== this.progressNavigationId) {
          return;
        }
        try {
          if (this.pendingStripEnd) {
            this.placeReaderAtStripEnd();
          } else if (landing !== 'last') {
            this.listScroller.scrollToIndex(target, false, ScrollAlign.START);
          }
        } catch (_error) {
          // 列表重建中仍有 initialIndex 兜底，末图解码后还会再对齐。
        } finally {
          this.getUIContext().postFrameCallback({
            onFrame: (_next: number): void => {
              if (generation === this.generation && navigation === this.progressNavigationId) {
                this.stripRelocating = false;
              }
            },
            onIdle: (_next: number): void => {}
          });
        }
      },
      onIdle: (_time: number): void => {}
    });
  }

  private placeReaderAtStripEnd(): void {
    if (!this.pendingStripEnd || this.isLoading || this.readingMode <= 2 || this.totalImages <= 0) {
      return;
    }
    const lastPage = this.totalImages - 1;
    try {
      this.listScroller.scrollToIndex(lastPage, false, ScrollAlign.END);
      this.currentVisibleIndex = lastPage;
      if (this.readerDecodedImages.has(lastPage)) {
        this.pendingStripEnd = false;
      }
    } catch (_error) {
      // 列表正在解绑，不允许旧回调影响新章节。
    }
  }

  /** 当前页可拖拽的图片本地路径（本地文件或磁盘缓存），供中转站拖拽 */
  private dragImagePath(index: number): string {
    let img = this.imageDataSource.getData(index);
    if (!img) {
      return '';
    }
    if (img.url.startsWith('file://')) {
      return img.url.substring(7);
    }
    return ImageLoader.diskFilePath(img.url);
  }

  /** 拖拽预览（优先用内存 PixelMap 按原图比例渲染；否则系统默认快照，均无白边） */
  private dragPreviewInfo(index: number): DragItemInfo {
    let img = this.imageDataSource.getData(index);
    if (img) {
      let pm = ImageLoader.getCached(img.url);
      if (pm !== null) {
        let info: DragItemInfo = { pixelMap: pm };
        return info;
      }
    }
    let info: DragItemInfo = {};
    return info;
  }

  /** 图片拖拽开始：挂 UDM 图片数据（可拖到中转站/其他应用） */
  private handleImageDragStart(event: DragEvent, index: number): void {
    let path = this.dragImagePath(index);
    if (path.length === 0) {
      return;
    }
    try {
      let uri = fileUri.getUriFromPath(path);
      let record = new unifiedDataChannel.Image();
      record.imageUri = uri;
      let data = new unifiedDataChannel.UnifiedData(record);
      event.setData(data);
    } catch (err) {
      console.warn('[ReaderPage] drag setData failed: ' + JSON.stringify(err));
    }
  }

  private readerDownloadMenu(): MenuElement[] {
    return [
      {
        value: '下载本话',
        enabled: !this.readerDownloadBusy,
        action: (): void => { this.onReaderDownloadAction('current'); }
      },
      {
        value: '下载全部章节',
        enabled: !this.readerDownloadBusy,
        action: (): void => { this.onReaderDownloadAction('all'); }
      },
      {
        value: '下载范围章节',
        enabled: !this.readerDownloadBusy,
        action: (): void => { this.onReaderDownloadAction('range'); }
      },
      {
        value: '导出为文件',
        enabled: !this.readerDownloadBusy && !this.exporting,
        action: (): void => {
          this.resetProgressControl();
          this.sheetKind = 'export';
          this.showSheet = true;
        }
      }
    ];
  }

  private async loadReaderDownloadComic(): Promise<void> {
    if (this.readerDownloadComic !== null) {
      return;
    }
    // 已下载作品优先沿用本地元信息，避免离线阅读时额外请求详情。
    const local = DownloadManager.getInstance().getTasks().find(task => task.comicId === this.comicId);
    if (local !== undefined) {
      const comic = new ComicDetailViewModel();
      comic.id = this.comicId;
      comic.title = local.comicTitle || this.comicTitle;
      comic.coverUrl = local.coverUrl || this.coverUrl;
      comic.description = local.description;
      comic.author = local.author;
      this.readerDownloadComic = comic;
      return;
    }
    const detail = await this.apiService.getComicDetail(this.comicId);
    if (this.readerWindowActive) {
      this.readerDownloadComic = ComicDetailViewModel.fromDetail(detail);
    }
  }

  private async loadReaderDownloadChapters(): Promise<void> {
    if (this.readerDownloadChapters.length > 0) {
      return;
    }
    const docs = await this.apiService.getAllEps(this.comicId);
    const chapters: EpViewModel[] = [];
    const orders = new Set<number>();
    for (const doc of docs) {
      const ep = EpViewModel.fromDoc(doc);
      if (Number.isInteger(ep.order) && ep.order > 0 && !orders.has(ep.order)) {
        orders.add(ep.order);
        chapters.push(ep);
      }
    }
    chapters.sort((a: EpViewModel, b: EpViewModel) => a.order - b.order);
    if (this.readerWindowActive) {
      this.readerDownloadChapters = chapters;
    }
  }

  /** 三项菜单统一入队；当前话在点击时捕获，避免等待接口期间切章后下载错话。 */
  private async onReaderDownloadAction(kind: string): Promise<void> {
    if (this.readerDownloadBusy || this.comicId.length === 0 || !this.readerWindowActive) {
      return;
    }
    const order = this.currentOrder;
    const manager = DownloadManager.getInstance();
    if (kind === 'current') {
      const existing = manager.hasTask(this.comicId, order);
      if (existing !== undefined) {
        if (existing.status === 'failed' || existing.status === 'paused') {
          manager.retryTask(this.comicId, order);
          showImmersiveToast({ message: '已恢复本话下载', duration: 1600 });
        } else {
          showImmersiveToast({
            message: existing.status === 'completed' ? '本话已下载' : '本话已在下载队列', duration: 1600
          });
        }
        return;
      }
    }
    const actionId = ++this.readerDownloadActionId;
    this.readerDownloadBusy = true;
    this.resetProgressControl();
    showImmersiveToast({ message: kind === 'range' ? '正在获取章节…' : '正在准备下载…', duration: 1600 });
    try {
      await Promise.all([
        this.loadReaderDownloadComic(),
        kind === 'current' ? Promise.resolve() : this.loadReaderDownloadChapters()
      ]);
      if (!this.readerWindowActive || actionId !== this.readerDownloadActionId) {
        return;
      }
      if (this.readerDownloadComic === null) {
        throw new Error('漫画信息不可用');
      }
      if (kind === 'current') {
        const ep = this.readerDownloadChapters.find(chapter => chapter.order === order) || new EpViewModel();
        ep.order = order;
        if (ep.title.length === 0) {
          ep.title = '第' + order + '话';
        }
        this.queueReaderChapters([ep]);
      } else if (this.readerDownloadChapters.length === 0) {
        showImmersiveToast({ message: '暂无可下载的章节', duration: 1600 });
      } else if (kind === 'all') {
        this.queueReaderChapters(this.readerDownloadChapters);
      } else if (kind === 'range') {
        this.downloadSelected = [];
        this.sheetKind = 'download';
        this.showSheet = true;
      }
    } catch (err) {
      if (this.readerWindowActive && actionId === this.readerDownloadActionId) {
        console.warn('[ReaderPage] prepare download failed: ' + JSON.stringify(err));
        showImmersiveToast({ message: '获取下载信息失败，请重试', duration: 2000 });
      }
    } finally {
      if (actionId === this.readerDownloadActionId) {
        this.readerDownloadBusy = false;
      }
    }
  }

  private readerChapterDownloaded(order: number): boolean {
    return DownloadManager.getInstance().hasTask(this.comicId, order)?.status === 'completed';
  }

  private queueReaderChapters(chapters: EpViewModel[]): void {
    const comic = this.readerDownloadComic;
    if (comic === null) {
      return;
    }
    const manager = DownloadManager.getInstance();
    const orders = new Set<number>();
    let added = 0;
    let resumed = 0;
    let completed = 0;
    for (const ep of chapters) {
      if (orders.has(ep.order)) {
        continue;
      }
      orders.add(ep.order);
      const existing = manager.hasTask(this.comicId, ep.order);
      if (existing === undefined) {
        manager.addTask(this.comicId, comic.title, comic.coverUrl, comic.description, comic.author, ep.order, ep.title);
        added++;
      } else if (existing.status === 'failed' || existing.status === 'paused') {
        manager.retryTask(this.comicId, ep.order);
        resumed++;
      } else if (existing.status === 'completed') {
        completed++;
      }
    }
    const count = added + resumed;
    showImmersiveToast({
      message: count > 0
        ? (resumed > 0 ? '已添加或恢复 ' + count + ' 话下载' : '已加入 ' + count + ' 话到下载队列')
        : (orders.size > 0 && completed === orders.size ? '所选章节已下载' : '所选章节已在下载队列'),
      duration: 2000
    });
  }

  private startReaderDownloadSelected(): void {
    if (!this.showSheet || this.sheetKind !== 'download' || this.downloadSelected.length === 0) {
      return;
    }
    const chapters = this.readerDownloadChapters.filter(ep => this.downloadSelected.includes(ep.order));
    if (chapters.length === 0) {
      return;
    }
    this.showSheet = false;
    this.queueReaderChapters(chapters);
  }

  /** 收集当前章节全部图片字节（本地文件直读，远程下载） */
  private async collectChapterBytes(): Promise<ArrayBuffer[]> {
    let list = this.imageDataSource.getAll();
    let out: ArrayBuffer[] = [];
    for (let img of list) {
      if (img.url.startsWith('file://')) {
        let path = img.url.substring(7);
        try {
          let stat = fs.statSync(path);
          let buf = new ArrayBuffer(stat.size);
          let file = fs.openSync(path, fs.OpenMode.READ_ONLY);
          fs.readSync(file.fd, buf);
          fs.closeSync(file.fd);
          out.push(buf);
        } catch (err) {
          throw new Error('读取本地图片失败');
        }
      } else {
        out.push(await ImageLoader.downloadBytes([img.url]));
      }
    }
    return out;
  }

  /** 文件名安全化（去掉系统不允许的字符） */
  private safeFileName(name: string): string {
    return name.replace(/[\\/:*?"<>|]/g, '_');
  }

  /** 导出当前章节（PDF / ZIP）→ 系统文件保存对话框（自定义位置 + 作品名） */
  private async doExport(kind: string): Promise<void> {
    if (this.exporting) {
      return;
    }
    this.exporting = true;
    this.showSheet = false;
    showImmersiveToast({ message: '正在导出，请稍候…', duration: 1600 });
    try {
      let bytes = await this.collectChapterBytes();
      let ctx = getContext(this) as common.UIAbilityContext;
      let dir = ctx.cacheDir + '/export';
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir);
      }
      let base = this.safeFileName(this.comicTitle) + '_第' + this.currentOrder + '话';
      let ext = kind === 'pdf' ? '.pdf' : '.zip';
      let tmpPath = dir + '/' + base + ext;
      if (kind === 'pdf') {
        await exportImagesPdf(bytes, tmpPath, this.comicTitle);
      } else {
        await exportImagesZip(bytes, tmpPath, base);
      }
      // 系统保存对话框：用户选择位置，默认文件名为作品名
      let options = new picker.DocumentSaveOptions();
      options.newFileNames = [base + ext];
      options.fileSuffixChoices = kind === 'pdf' ? ['文档|.pdf'] : ['压缩包|.zip'];
      let documentViewPicker = new picker.DocumentViewPicker(ctx);
      let uris = await documentViewPicker.save(options);
      if (uris.length > 0) {
        // 官方文档写法：直接用 picker 返回的 URI 打开写入（READ_WRITE）
        let src = fs.openSync(tmpPath, fs.OpenMode.READ_ONLY);
        let stat = fs.statSync(tmpPath);
        let buf = new ArrayBuffer(stat.size);
        fs.readSync(src.fd, buf);
        fs.closeSync(src);
        let dest = fs.openSync(uris[0], fs.OpenMode.READ_WRITE);
        fs.writeSync(dest.fd, buf);
        fs.closeSync(dest);
        showImmersiveToast({ message: '已保存', duration: 1600 });
      }
    } catch (err) {
      showImmersiveToast({ message: '导出失败：' + (err as Error).message, duration: 2000 });
    } finally {
      this.exporting = false;
    }
  }

  /** 导出选择弹窗 */
  @Builder
  exportSheet() {
    Column({ space: 0 }) {
      Text('')
        .width(36)
        .height(4)
        .borderRadius(2)
        .backgroundColor(COLOR_TEXT_SECONDARY)
        .opacity(0.32)
        .margin({ top: 6, bottom: 4 })
      Text('导出当前章节')
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor(COLOR_TEXT_TITLE)
        .width('100%')
        .padding({ left: 16, right: 16, top: 8, bottom: 10 })
      Row({ space: 12 }) {
        SymbolGlyph($r('sys.symbol.doc_text'))
          .fontSize(22)
          .fontColor([this.appearanceColors.primary])
        Text('导出为 PDF')
          .fontSize(15)
          .fontColor(COLOR_TEXT_TITLE)
      }
      .width('100%')
      .height(52)
      .padding({ left: 16, right: 16 })
      .onClick(() => this.doExport('pdf'))
      Row({ space: 12 }) {
        SymbolGlyph($r('sys.symbol.doc_zipper'))
          .fontSize(22)
          .fontColor([this.appearanceColors.primary])
        Text('导出为图片压缩包（ZIP）')
          .fontSize(15)
          .fontColor(COLOR_TEXT_TITLE)
      }
      .width('100%')
      .height(52)
      .padding({ left: 16, right: 16 })
      .onClick(() => this.doExport('zip'))
    }
    .width('100%')
    .padding({ bottom: this.bottomSafeHeight + 12 })
    .backgroundColor(COLOR_CARD)
    .borderRadius({ topLeft: 20, topRight: 20 })
  }

  /**
   * 发布「当前正在阅读」到 AppStorage（应用接续源端只认这个状态）。
   * 阅读器进入 / 切换话 / 翻页都会调用，保证接续到的是「此刻」的话与页，而不是历史快照。
   * 只写内存态，不落盘；离开阅读器时由 clearCurrentReading 清除。
   */
  private publishCurrentReading(): void {
    try {
      if (this.comicId.length === 0) {
        return;
      }
      let page: number = this.readingMode <= 2 ? this.swiperIndex : this.currentVisibleIndex;
      if (page < 0) {
        page = 0;
      }
      let state: CurrentReadingState = {
        comicId: this.comicId,
        comicTitle: this.comicTitle,
        order: this.currentOrder,
        page: page,
        coverUrl: this.coverUrl,
        timestamp: Date.now()
      };
      AppStorage.setOrCreate(CONTINUATION_READING_KEY, JSON.stringify(state));
      // 通用页面描述符：接续到任意设备都落回阅读器的「当前话 + 当前页」
      publishContinuationRoute(ROUTE_READER, {
        comicId: this.comicId,
        comicTitle: this.comicTitle,
        coverUrl: this.coverUrl,
        order: this.currentOrder,
        page: page
      });
    } catch (err) {
      console.warn('[ReaderPage] publishCurrentReading failed: ' + JSON.stringify(err));
    }
  }

  /**
   * 清除「当前正在阅读」：离开阅读器后不再参与接续。
   * 只在本页状态仍是最新时清除（页栈里可能还压着另一个阅读器实例）。
   *
   * 注意：用 aboutToDisappear 而不是 onPageHide——应用退到后台（正是用户去触发接续的时刻）
   * 也会触发页面隐藏，若在那里清除会导致接续永远拿不到位置。
   */
  private clearCurrentReading(): void {
    try {
      let raw: string = AppStorage.get<string>(CONTINUATION_READING_KEY) ?? '';
      if (raw.length === 0) {
        return;
      }
      let state = JSON.parse(raw) as CurrentReadingState;
      if (state !== null && state !== undefined && state.comicId === this.comicId) {
        AppStorage.setOrCreate(CONTINUATION_READING_KEY, '');
      }
    } catch (err) {
      AppStorage.setOrCreate(CONTINUATION_READING_KEY, '');
    }
  }

  /** 保存当前页级进度（单页模式用 swiperIndex，滚动模式用当前可见页） */
  private persistPageIndex(): void {
    if (this.stripSaveTimer >= 0) {
      clearTimeout(this.stripSaveTimer);
      this.stripSaveTimer = -1;
    }
    const page = this.readingMode <= 2 ? this.swiperIndex : this.currentVisibleIndex;
    if (page < 0 || page >= this.totalImages) {
      return;
    }
    try {
      const cache = CacheManager.getInstanceIfReady();
      if (cache !== null && cache.getEmail() === this.readerAccount) {
        cache.savePageProgress(this.comicId, this.currentOrder, page);
      }
    } catch (_err) {
      console.warn('[ReaderPage] page progress could not be saved');
    }
  }

  private onStripScrollIndex(order: number, start: number): void {
    if (order !== this.currentOrder || this.readingMode <= 2 || this.stripRelocating ||
      this.changingChapter || this.pendingStripEnd || start < 0 || start >= this.totalImages) {
      return;
    }
    // 短尾页上方可能同时露出前一页，列表回报的是首个可见下标，不能覆盖话尾落点。
    if (this.currentVisibleIndex === this.totalImages - 1 && start < this.currentVisibleIndex &&
      this.listScroller.isAtEnd()) {
      return;
    }
    if (this.currentVisibleIndex !== start) {
      this.currentVisibleIndex = start;
      this.publishCurrentReading();
      this.scheduleChapterWarmup();
      if (this.stripSaveTimer >= 0) {
        clearTimeout(this.stripSaveTimer);
      }
      this.stripSaveTimer = setTimeout((): void => {
        this.stripSaveTimer = -1;
        this.persistPageIndex();
      }, 320);
    }
    if (!this.readerDecodedImages.has(start)) {
      this.recheckAutoReadStrip();
    }
  }

  onPageShow(): void {
    this.readerPageVisible = true;
    this.scheduleChapterWarmup();
    this.registerVolumeKeys();
    this.syncReaderSystemBars();
  }

  onPageHide(): void {
    this.readerPageVisible = false;
    this.cancelChapterWarmup();
    if (this.stripSaveTimer >= 0) {
      this.persistPageIndex();
    }
    this.cancelChapterSwipe();
    if (this.autoReading || this.autoReadPaused) {
      this.stopAutoReading();
    }
    if (this.progressMode) {
      this.resetProgressControl();
    }
    this.unregisterVolumeKeys();
    this.cancelReaderControlsTransition();
    this.syncReaderSystemBars();
    this.readerLayoutTransition.clear();
    this.curlController.cancel();
  }

  aboutToDisappear(): void {
    this.cancelChapterWarmup();
    this.chapterCache?.retain([]);
    this.stopAutoReading();
    this.generation++;
    this.readerDownloadActionId++;
    this.downloadMenuVisible = false;
    this.resetProgressControl();
    this.hidePageTip();
    this.progressNavigationId++;
    this.stopObservingReaderInsets();
    this.readingModeChangeId++;
    this.pageLayoutChangeId++;
    this.stripWidthChangeId++;
    this.firstImageChangeId++;
    this.turnEffectChangeId++;
    this.readerStatusChangeId++;
    this.readerLayoutTransition.clear();
    this.curlController.cancel();
    this.cancelPagerAnimation();
    this.pagerLayoutRevision++;
    // 退出阅读器：清除「当前正在阅读」状态（接续不再带走旧位置）
    this.clearCurrentReading();
    // 描述符也清掉（仅当它仍指向本阅读器）；下层页面（详情页/首页）的 onPageShow 会重新发布
    try {
      let st: ContinuationRouteState | null = readContinuationRoute();
      if (st !== null && st.route === ROUTE_READER) {
        clearContinuationRoute();
      }
    } catch (err) {
      clearContinuationRoute();
    }
    // 注销音量键 + 保存页级进度 + 恢复系统亮度与方向
    this.unregisterVolumeKeys();
    this.persistPageIndex();
    let context = getContext(this);
    window.getLastWindow(context).then((win: window.Window) => {
      win.setWindowBrightness(-1);
      win.setPreferredOrientation(window.Orientation.UNSPECIFIED);
    }).catch((err: Error) => {
      console.warn('[ReaderPage] restore window failed: ' + JSON.stringify(err));
    });
  }

  /** 尺寸变化只在单双页边界或分组变化时重定位，不随窗口每一帧重建阅读器。 */
  private rebuildPageSpreads(force: boolean = false): void {
    if (this.pagerAnimating && this.readingMode <= 2) {
      this.pagerRebuildPending = true;
      return;
    }
    const doublePage = useReaderDoublePage(this.readingMode, this.pageLayout,
      this.readerWindowWidth - this.readerLeftInset - this.readerRightInset,
      this.readerWindowHeight);
    const next = buildReaderPageSpreads(this.totalImages, doublePage, this.firstImageSingle, this.widePageIndices);
    const changed = next.length !== this.pageSpreads.length
      || next.some((spread: ReaderPageSpread, index: number): boolean => spread.key !== this.pageSpreads[index].key);
    if ((changed || doublePage !== this.doublePageActive) && this.pageSpreads.length > 0
      && !this.isLoading && this.readingMode <= 2 && this.animationsOn) {
      this.readerLayoutTransition.capture();
    }
    this.doublePageActive = doublePage;
    if (changed) {
      this.pageSpreads = next;
    }
    this.pagerDisplayIndex = readerSpreadIndex(this.pageSpreads, this.swiperIndex);
    if (this.readingMode <= 2 && this.totalImages > 0 && (changed || force)) {
      this.queuePagerRelocation();
    } else if (this.readingMode > 2 || this.totalImages === 0) {
      this.pagerRelocating = false;
    }
  }

  private resetPageSpreads(): void {
    this.pendingStripEnd = false;
    this.cancelChapterSwipe();
    this.stripRelocating = false;
    this.cancelPagerAnimation();
    this.pagerLayoutRevision++;
    this.widePageIndices.clear();
    this.readerImageRatios.clear();
    this.readerDecodedImages.clear();
    this.readerLayoutTransition.clear();
    this.pageSpreads = [];
    this.pagerDisplayIndex = 0;
    this.pagerRelocating = false;
  }

  /** 新分组的原生 index 与真实图片下标分离；过期帧不得回写进度。 */
  private queuePagerRelocation(retry: number = 0): void {
    const revision = ++this.pagerLayoutRevision;
    const generation = this.generation;
    const navigation = this.progressNavigationId;
    this.pagerDisplayIndex = readerSpreadIndex(this.pageSpreads, this.swiperIndex);
    this.pagerRelocating = true;
    if (this.usesReaderCurl()) {
      this.curlRevision++;
      this.pagerRelocating = false;
      return;
    }
    this.getUIContext().postFrameCallback({
      onFrame: (_time: number): void => {
        if (!this.readerWindowActive || this.readingMode > 2 || this.isLoading
          || revision !== this.pagerLayoutRevision || generation !== this.generation || navigation !== this.progressNavigationId) {
          return;
        }
        const target = readerSpreadIndex(this.pageSpreads, this.swiperIndex);
        try {
          this.swiperController.changeIndex(target, false);
          this.pagerDisplayIndex = target;
        } catch (_err) {
          console.warn('[ReaderPage] pager controller is not ready');
          if (retry < 1) {
            this.getUIContext().postFrameCallback({
              onFrame: (_retryTime: number): void => {
                if (this.readerWindowActive && revision === this.pagerLayoutRevision
                  && generation === this.generation && navigation === this.progressNavigationId) {
                  this.queuePagerRelocation(retry + 1);
                }
              },
              onIdle: (_retryTime: number): void => {}
            });
            return;
          }
        }
        this.getUIContext().postFrameCallback({
          onFrame: (_nextTime: number): void => {
            if (this.readerWindowActive && revision === this.pagerLayoutRevision) {
              this.pagerRelocating = false;
            }
          },
          onIdle: (_nextTime: number): void => {}
        });
      },
      onIdle: (_time: number): void => {}
    });
  }

  private cancelPagerAnimation(): void {
    this.pagerAnimating = false;
    this.pagerRebuildPending = false;
    if (this.pagerAnimationTimer >= 0) {
      clearTimeout(this.pagerAnimationTimer);
      this.pagerAnimationTimer = -1;
    }
  }

  private onPagerAnimationStart(manual: boolean = false): void {
    this.pagerAnimating = true;
    if (this.pagerAnimationTimer >= 0) {
      clearTimeout(this.pagerAnimationTimer);
    }
    // 窗口缩放可能取消原生动画，兜底释放待重排状态。
    if (!manual) {
      this.pagerAnimationTimer = setTimeout((): void => this.onPagerAnimationEnd(), 600);
    }
  }

  private onPagerAnimationEnd(): void {
    const pending = this.pagerRebuildPending;
    this.cancelPagerAnimation();
    if (pending && this.readerWindowActive && this.readingMode <= 2) {
      this.rebuildPageSpreads(true);
    }
  }

  private onPagerChange(index: number): void {
    if (this.pagerRelocating || this.isLoading || this.readingMode > 2) {
      return;
    }
    const spread = this.pageSpreads[index];
    if (spread === undefined) {
      return;
    }
    if (index !== this.pagerDisplayIndex) {
      this.cancelChapterSwipe();
    }
    this.pagerDisplayIndex = index;
    this.scheduleChapterWarmup();
    if (this.swiperIndex >= spread.first && this.swiperIndex <= spread.last) {
      return;
    }
    this.swiperIndex = spread.first;
    this.currentVisibleIndex = spread.first;
    this.persistPageIndex();
    this.publishCurrentReading();
  }

  private onReaderImageSize(index: number, url: string, width: number, height: number): void {
    const current = this.imageDataSource.getData(index);
    if (!this.readerWindowActive || current === undefined || current.url !== url
      || !Number.isFinite(width) || !Number.isFinite(height) || width <= 0 || height <= 0) {
      return;
    }
    const ratio = width / height;
    if (this.readerImageRatios.get(index) !== ratio) {
      this.readerImageRatios.set(index, ratio);
    }
    if (this.widePageIndices.has(index) || !isReaderWideImage(width, height)) {
      return;
    }
    this.widePageIndices.add(index);
    this.rebuildPageSpreads();
  }

  private currentReaderPageRange(): string {
    return this.readingMode <= 2
      ? readerPageRange(this.pageSpreads, this.swiperIndex, this.totalImages)
      : this.currentReaderPage() + ' / ' + this.totalImages;
  }

  private async changeReaderStripWidth(value: number): Promise<void> {
    const request = ++this.stripWidthChangeId;
    try {
      const cache = await CacheManager.getInstance();
      if (!this.readerWindowActive || request !== this.stripWidthChangeId) {
        return;
      }
      if (!cache.isReady()) {
        throw new Error('Settings unavailable');
      }
      const width = normalizeReaderStripWidth(String(value));
      cache.saveSetting('reader_strip_width', String(width));
      if (this.stripReaderWidth === width) {
        return;
      }
      const page = this.currentVisibleIndex;
      const generation = this.generation;
      const navigation = this.progressNavigationId;
      this.stripRelocating = this.readingMode > 2;
      this.stripReaderWidth = width;
      this.getUIContext().postFrameCallback({
        onFrame: (_time: number): void => {
          if (this.readerWindowActive && request === this.stripWidthChangeId && generation === this.generation
            && navigation === this.progressNavigationId && this.readingMode > 2) {
            try {
              this.listScroller.scrollToIndex(page, false, ScrollAlign.START);
              this.currentVisibleIndex = page;
            } catch (_err) {
              console.warn('[ReaderPage] strip width position could not be restored');
            }
            this.getUIContext().postFrameCallback({
              onFrame: (_nextTime: number): void => {
                if (request === this.stripWidthChangeId) {
                  this.stripRelocating = false;
                }
              },
              onIdle: (_nextTime: number): void => {}
            });
          } else if (request === this.stripWidthChangeId) {
            this.stripRelocating = false;
          }
        },
        onIdle: (_time: number): void => {}
      });
    } catch (_err) {
      if (this.readerWindowActive && request === this.stripWidthChangeId) {
        showImmersiveToast({ message: '阅读宽度保存失败，请重试', duration: 1600 });
      }
    }
  }

  private usesReaderCurl(): boolean {
    return this.readingMode <= 1 && this.turnEffect === 'curl';
  }

  private isPairedSpread(index: number): boolean {
    const spread = this.pageSpreads[index];
    return spread !== undefined && spread.first !== spread.last;
  }

  private onReaderImageDecoded(index: number, url: string, renderId: number, decoded: boolean): void {
    if (!decoded) {
      if (this.readerDecodedImages.get(index) === renderId) {
        this.readerDecodedImages.delete(index);
      }
      return;
    }
    const current = this.imageDataSource.getData(index);
    if (this.readerWindowActive && current !== undefined && current.url === url) {
      this.readerDecodedImages.set(index, renderId);
      this.scheduleChapterWarmup();
      if (this.pendingStripEnd && index === this.totalImages - 1) {
        const generation = this.generation;
        this.getUIContext().postFrameCallback({
          onFrame: (_time: number): void => {
            if (this.readerWindowActive && generation === this.generation) {
              this.placeReaderAtStripEnd();
            }
          },
          onIdle: (_time: number): void => {}
        });
      }
      if (this.autoReading && this.readingMode > 2 && this.autoReadImageWaitStartedAt >= 0 &&
        (index === this.currentVisibleIndex || index === this.totalImages - 1)) {
        this.scheduleAutoReading(32);
      }
    }
  }

  private isReaderSpreadDecoded(index: number): boolean {
    const spread = this.pageSpreads[index];
    return spread !== undefined && this.readerDecodedImages.has(spread.first) && this.readerDecodedImages.has(spread.last);
  }

  private readerSpreadImageWeight(spreadIndex: number, page: number): number {
    const spread = this.pageSpreads[spreadIndex];
    if (spread === undefined || spread.first === spread.last) {
      return 1;
    }
    const other = page === spread.first ? spread.last : spread.first;
    return this.readerImageRatios.get(page) ?? this.readerImageRatios.get(other) ?? 0.67;
  }

  private readerSpreadMaxWidth(spreadIndex: number): number | undefined {
    if (!this.doublePageActive) {
      return READER_SINGLE_PAGE_MAX_WIDTH;
    }
    const spread = this.pageSpreads[spreadIndex];
    if (spread === undefined || spread.first === spread.last || this.readerViewportHeight <= 0) {
      return undefined;
    }
    return readerTwoPageWidth(this.readerViewportHeight, this.readerSpreadImageWeight(spreadIndex, spread.first),
      this.readerSpreadImageWeight(spreadIndex, spread.last)) + this.readerLeftInset + this.readerRightInset;
  }

  private readerPageBounds(index: number, width: number, height: number): ReaderPaperRect[] {
    const spread = this.pageSpreads[index];
    if (spread === undefined) {
      return [];
    }
    if (spread.first !== spread.last) {
      const pages = readerSpreadPages(spread, this.readingMode === 1);
      return readerPaperPairRects(width, height, this.readerLeftInset, this.readerRightInset,
        this.readerSpreadImageWeight(index, pages[0]), this.readerSpreadImageWeight(index, pages[1]));
    }
    const contentWidth = this.doublePageActive ? width : Math.min(width, READER_SINGLE_PAGE_MAX_WIDTH);
    const leftOffset = (width - contentWidth) / 2;
    const rect = readerPaperImageRect(contentWidth, height, this.readerLeftInset, this.readerRightInset,
      this.readerImageRatios.get(spread.first) ?? 0);
    return [{ left: rect.left + leftOffset, top: rect.top, right: rect.right + leftOffset, bottom: rect.bottom }];
  }

  private async changeTurnEffect(effect: ReaderTurnEffect): Promise<void> {
    const request = ++this.turnEffectChangeId;
    try {
      const cache = await CacheManager.getInstance();
      if (!this.readerWindowActive || request !== this.turnEffectChangeId) {
        return;
      }
      cache.saveSetting('reader_turn_effect', effect);
      this.curlController.cancel();
      this.turnEffect = effect;
      this.rebuildPageSpreads(true);
    } catch (error) {
      if (this.readerWindowActive && request === this.turnEffectChangeId) {
        showImmersiveToast({ message: '保存翻页动效失败，请重试', duration: 1600 });
      }
    }
  }

  private async changePageLayout(layout: ReaderPageLayout): Promise<void> {
    const request = ++this.pageLayoutChangeId;
    try {
      const cache = await CacheManager.getInstance();
      if (!this.readerWindowActive || request !== this.pageLayoutChangeId) {
        return;
      }
      if (!cache.isReady()) {
        throw new Error('Settings unavailable');
      }
      cache.saveSetting('reader_page_layout', layout);
      this.resetProgressControl();
      this.pageLayout = layout;
      this.rebuildPageSpreads(true);
    } catch (_err) {
      if (this.readerWindowActive && request === this.pageLayoutChangeId) {
        showImmersiveToast({ message: '页面布局保存失败，请重试', duration: 1600 });
      }
    }
  }

  private async changeFirstImageSingle(enabled: boolean): Promise<void> {
    const request = ++this.firstImageChangeId;
    const comicId = this.comicId;
    this.firstImageSingle = enabled;
    this.rebuildPageSpreads(true);
    try {
      const cache = await CacheManager.getInstance();
      if (!this.readerWindowActive || request !== this.firstImageChangeId || comicId !== this.comicId) {
        return;
      }
      if (!cache.isReady()) {
        throw new Error('Settings unavailable');
      }
      cache.saveSetting('reader_first_single_' + encodeURIComponent(comicId), enabled ? 'true' : 'false');
      this.committedFirstImageSingle = enabled;
    } catch (_err) {
      if (this.readerWindowActive && request === this.firstImageChangeId && comicId === this.comicId) {
        this.firstImageSingle = this.committedFirstImageSingle;
        this.rebuildPageSpreads(true);
        showImmersiveToast({ message: '配对设置保存失败，请重试', duration: 1600 });
      }
    }
  }

  @Builder
  readerPagerImage(img: ReaderImage, index: number, spreadIndex: number) {
    NetImage({
      src: img.url,
      candidates: img.candidates,
      localPreview: img.localPreview,
      fit: ImageFit.Contain,
      radius: 0,
      fillParent: true,
      darkLoading: true,
      onImageSize: (width: number, height: number): void => this.onReaderImageSize(index, img.url, width, height),
      onImageDecoded: (renderId: number, decoded: boolean): void =>
        this.onReaderImageDecoded(index, img.url, renderId, decoded)
    })
      .layoutWeight(this.readerSpreadImageWeight(spreadIndex, index))
      .height('100%')
      .draggable(true)
      .onDragStart((event: DragEvent) => {
        this.handleImageDragStart(event, index);
        return this.dragPreviewInfo(index);
      })
  }

  @Builder
  readerSpreadContent(spreadIndex: number) {
    Stack() {
      Row({ space: READER_PAGE_GAP }) {
        if (spreadIndex >= 0 && spreadIndex < this.pageSpreads.length) {
          ForEach(readerSpreadPages(this.pageSpreads[spreadIndex], this.readingMode === 1),
            (page: number) => {
              this.readerPagerImage(this.imageDataSource.getData(page), page, spreadIndex)
            }, (page: number): string => page + '_' + this.imageDataSource.getData(page).url)
        }
      }
      .direction(Direction.Ltr)
      .width('100%').height('100%')
      .constraintSize({ maxWidth: this.readerSpreadMaxWidth(spreadIndex) })
      .padding({ left: this.readerLeftInset, right: this.readerRightInset })
    }
    .width('100%').height('100%')
  }

  @Builder
  readerChapterContent() {
    ForEach([this.currentOrder], (order: number) => {
      this.readerPagingContent(order)
    }, (order: number): string => String(order))
  }

  @Builder
  readerPagingContent(order: number) {
    if (this.usesReaderCurl()) {
      ReaderCurlPager({
        index: this.pagerDisplayIndex,
        count: this.pageSpreads.length,
        rtl: this.readingMode === 1,
        revision: this.curlRevision,
        blocked: this.pagerRelocating || this.showSheet || this.downloadMenuVisible || this.progressDragging,
        animationsOn: this.animationsOn,
        maxContentWidth: this.doublePageActive ? 0 : READER_SINGLE_PAGE_MAX_WIDTH,
        controller: this.curlController,
        page: (index: number): void => { this.readerSpreadContent(index); },
        isPaired: (index: number): boolean => this.isPairedSpread(index),
        isSpreadDecoded: (index: number): boolean => this.isReaderSpreadDecoded(index),
        getPageBounds: (index: number, width: number, height: number): ReaderPaperRect[] =>
          this.readerPageBounds(index, width, height),
        onIndexChange: (index: number): void => this.onPagerChange(index),
        onTurnStart: (): void => {
          this.cancelChapterSwipe();
          this.onPagerAnimationStart(true);
        },
        onTurnEnd: (): void => this.onPagerAnimationEnd(),
        onBoundaryTurn: (delta: number): void => this.onReaderBoundaryTurn(delta),
        onContentTouch: (event: TouchEvent): void => this.onReaderContentTouch(event),
        onContentClick: (x: number, width: number): void => this.onReaderPagerClick(x, width)
      })
        .width('100%').height('100%')
        .key('curl_' + this.comicId + '_' + this.currentOrder)
    } else if (this.readingMode <= 2) {
      // ── 平移翻页模式 ──
      Swiper(this.swiperController) {
        ForEach(this.pageSpreads, (spread: ReaderPageSpread, spreadIndex: number) => {
          if (Math.abs(spreadIndex - this.pagerDisplayIndex) <= 1) {
            this.readerSpreadContent(spreadIndex)
          } else {
            Row().width('100%').height('100%')
          }
        }, (spread: ReaderPageSpread): string => spread.key)
      }
      .index(this.pagerDisplayIndex)
      .direction(this.readingMode === 1 ? Direction.Rtl : Direction.Ltr)
      .vertical(this.readingMode === 2)
      .indicator(false)
      .loop(false)
      .width('100%')
      .height('100%')
      .backgroundColor(COLOR_READER_BG)
      .key('swiper_' + this.comicId + '_' + this.currentOrder)
      .disableSwipe(this.pagerRelocating)
      .onAppear((): void => this.queuePagerRelocation())
      .onChange((index: number): void => {
        if (order === this.currentOrder) {
          this.onPagerChange(index);
        }
      })
      .onAnimationStart((): void => {
        if (order === this.currentOrder) {
          this.onPagerAnimationStart();
        }
      })
      .onAnimationEnd((): void => {
        if (order === this.currentOrder) {
          this.onPagerAnimationEnd();
        }
      })
      .onTouch((event: TouchEvent) => this.onReaderBoundaryTouch(event))
      .onClick((event: ClickEvent): void => this.onReaderPagerClick(event.x, Number(event.target.area.width)))
    } else {
      // ── 连续滚动模式（无缝 / 有隙） ──
      Scroll(this.scrollScroller) {
        List({ scroller: this.listScroller, initialIndex: this.stripInitialIndex, space: this.readingMode === 3 ? 8 : 0 }) {
          LazyForEach(this.imageDataSource, (img: ReaderImage, index: number) => {
            ListItem() {
              NetImage({
                src: img.url,
                candidates: img.candidates,
                localPreview: img.localPreview,
                placeholderRatio: img.aspectRatio ?? 0.7,
                onImageSize: (width: number, height: number): void => {
                  if (width > 0 && height > 0) {
                    img.aspectRatio = width / height;
                  }
                },
                fit: ImageFit.Contain,
                radius: 0,
                darkLoading: true,
                onImageDecoded: (renderId: number, decoded: boolean): void =>
                  this.onReaderImageDecoded(index, img.url, renderId, decoded)
              })
                .width('100%')
                .backgroundColor(COLOR_READER_BG)
                .draggable(true)
                .onDragStart((event: DragEvent) => {
                  this.handleImageDragStart(event, index);
                  return this.dragPreviewInfo(index);
                })
            }
            .width('100%')
          }, (img: ReaderImage, index: number) => String(index) + '_' + img.url)
        }
        .listDirection(Axis.Vertical)
        .scrollBar(BarState.Off)
        .cachedCount(4)
        .width('100%')
        .height('100%')
        .constraintSize({ maxWidth: this.stripReaderWidth })
        .onScrollIndex((start: number): void => this.onStripScrollIndex(order, start))
        .onReachEnd((): void => this.recheckAutoReadStrip())
        .nestedScroll({
          scrollForward: NestedScrollMode.PARENT_FIRST,
          scrollBackward: NestedScrollMode.PARENT_FIRST
        })
      }
      .width('100%')
      .height('100%')
      .key('strip_' + this.comicId + '_' + this.currentOrder)
      .scrollable(ScrollDirection.FREE)
      .maxZoomScale(3.0)
      .minZoomScale(1.0)
      .zoomScale(this.zoomScale)
      .enableBouncesZoom(true)
      .edgeEffect(EdgeEffect.None)
      .scrollBar(BarState.Off)
      .onDidZoom((scale: number) => {
        this.zoomScale = scale;
        let zoomed = scale > 1.0;
        if (this.isZoomed !== zoomed) {
          this.cancelChapterSwipe();
          this.isZoomed = zoomed;
        }
      })
      .onTouch((event: TouchEvent) => this.onReaderBoundaryTouch(event))
      .onClick(() => this.onReaderContentClick())
    }
  }

  private readerBottomBarHeight(): number {
    return 60 + Math.max(0, this.readerBottomInset - 7);
  }

  @Builder
  readerProgressPreview() {
    Row() {
      Column() {
        Stack() {
          if (this.progressPreviewSource !== null) {
            Image(this.progressPreviewSource)
              .width('100%').height('100%')
              .objectFit(ImageFit.Contain)
              .draggable(false)
          }
        }
          .width('100%')
          .height(Math.min(136, Math.max(44, this.readerViewportHeight * 0.42)))
          .backgroundColor(COLOR_READER_BG)
        Text(this.pageTipText)
          .width('100%').height(26)
          .textAlign(TextAlign.Center)
          .fontSize(12)
          .fontColor(COLOR_WHITE)
      }
        .width(104)
        .backgroundColor('#1C1C1E')
        .borderRadius(12)
        .clip(true)
    }
      .width('100%')
      .justifyContent(FlexAlign.Center)
      .position({ left: 0, bottom: this.readerBottomBarHeight() + 10 })
      .hitTestBehavior(HitTestMode.None)
      .accessibilityLevel('no-hide-descendants')
      .transition(this.animationsOn ? TransitionEffect.OPACITY.animation({ duration: 120 })
        : TransitionEffect.IDENTITY)
  }

  @Builder
  readerContent() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.isLoading) {
        Column() {
          LoadingProgress()
            .width(48)
            .height(48)
            .color(COLOR_READER_TEXT_MUTED)
          Text('加载图片中...')
            .fontSize(14)
            .fontColor(COLOR_READER_TEXT_MUTED)
            .margin({ top: 12 })
        }
        .width('100%')
        .height('100%')
        .padding({
          top: this.showControls ? this.readerTopInset + 60 : this.readerTopInset,
          bottom: this.showControls ? this.readerBottomInset + 60 : this.readerBottomInset
        })
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor(COLOR_READER_BG)
      } else if (this.errorText.length > 0) {
        Column() {
          Text(this.errorText)
            .fontSize(16)
            .fontColor(this.appearanceColors.primary)
            .margin({ bottom: 16 })
          Button('重试')
            .fontSize(14)
            .backgroundColor(this.appearanceColors.primary)
            .fontColor(this.appearanceColors.onPrimary)
            .borderRadius(20)
            .height(40)
            .padding({ left: 28, right: 28 })
            .onClick(() => this.loadImagesWithCache())
        }
        .width('100%')
        .height('100%')
        .padding({
          top: this.showControls ? this.readerTopInset + 60 : this.readerTopInset,
          bottom: this.showControls ? this.readerBottomInset + 60 : this.readerBottomInset
        })
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor(COLOR_READER_BG)
      } else if (this.totalImages === 0) {
        Column() {
          Text('暂无图片')
            .fontSize(16)
            .fontColor(COLOR_TEXT_HINT)
        }
        .width('100%')
        .height('100%')
        .padding({
          top: this.showControls ? this.readerTopInset + 60 : this.readerTopInset,
          bottom: this.showControls ? this.readerBottomInset + 60 : this.readerBottomInset
        })
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor(COLOR_READER_BG)
      } else {
        ReaderLayoutTransition({
          controller: this.readerLayoutTransition,
          animationsOn: this.animationsOn,
          content: (): void => { this.readerChapterContent(); }
        })
          .width('100%').height('100%')
      }

      if (this.changingChapter && !this.isLoading) {
        Stack() {
          LoadingProgress().width(36).height(36).color(COLOR_READER_TEXT_MUTED)
        }
        .width('100%').height('100%')
        .hitTestBehavior(HitTestMode.Block)
      }
      if (this.showControls && this.progressMode && this.progressDragging) {
        this.readerProgressPreview()
      } else if (this.pageTipVisible) {
        Text(this.pageTipText)
          .fontSize(13)
          .fontColor(Color.White)
          .padding({ left: 16, right: 16, top: 8, bottom: 8 })
          .backgroundColor('#66000000')
          .borderRadius(18)
          .position({ x: '50%', y: '50%' })
          .markAnchor({ x: '50%', y: '50%' })
          .hitTestBehavior(HitTestMode.None)
          .transition(TransitionEffect.OPACITY.animation({ duration: 180 }))
      }
    }
    .width('100%')
    .height('100%')
    .onSizeChange((_oldSize: SizeOptions, size: SizeOptions): void => {
      const height = Number(size.height);
      if (Number.isFinite(height) && height > 0 && height !== this.readerViewportHeight) {
        this.readerViewportHeight = height;
      }
    })
    .backgroundColor(COLOR_READER_BG)
    .bindSheet($$this.showSheet, this.unifiedSheet(), compatibleSheetOptions({
      // 阅读设置使用纯色表面，章节下载沿用详情页的弹窗表面。
      backgroundColor: this.sheetKind === 'settings' ? COLOR_CARD
        : (this.sheetKind === 'download' ? COLOR_BG : undefined),
      blurStyle: this.sheetKind === 'settings' || this.sheetKind === 'download' ? BlurStyle.NONE : undefined,
      borderWidth: this.sheetKind === 'settings' || this.sheetKind === 'download' ? 0 : undefined,
      shadow: this.sheetKind === 'settings' ? { radius: 0, color: Color.Transparent } : undefined,
      detents: [this.sheetKind === 'settings' ? this.readerSettingsSheetHeight() : SheetSize.FIT_CONTENT],
      detentSelection: this.sheetKind === 'settings' ? this.readerSettingsSheetHeight() : undefined,
      preferType: SheetType.BOTTOM,
      width: this.sheetKind === 'settings' ? this.readerSettingsSheetWidth() : undefined,
      showClose: false,
      dragBar: false,
      scrollSizeMode: ScrollSizeMode.CONTINUOUS,
      onHeightDidChange: (height: number): void => {
        this.updateReaderSettingsHeight(height);
      },
      onWillDismiss: (): void => {
        this.showSheet = false;
        this.readerSettingsMeasuredHeight = 0;
      }
    }, this.sheetKind !== 'settings', this.materialStyle, this.readerMaterialLevel))
  }

  /** 底部 TabBar 是普通组件沉浸材质的官方生效范围。 */
  @Builder
  readerWithBottomBar() {
    Tabs({ barPosition: BarPosition.End }) {
      TabContent() {
        this.readerContent()
      }
      .tabBar(this.readerBottomBar())
    }
    .width('100%')
    .height('100%')
    .vertical(false)
    .barMode(BarMode.Fixed)
    .barHeight(this.readerBottomBarHeight())
    .barOverlap(true)
    .barBackgroundColor(Color.Transparent)
    .barBackgroundEffect({ radius: 0, saturation: 1, brightness: 1, color: Color.Transparent })
    .divider(null)
    .fadingEdge(false)
    .scrollable(false)
    .animationDuration(0)
    // 手动避让底部区域，避免原生自动扩展与胶囊底边距叠加。
    .expandSafeArea([], [])
    .onTabBarClick(() => {
      if (!this.showControls) {
        this.toggleControls();
      }
    })
  }

  @Builder
  readerBottomBar() {
    Stack({ alignContent: Alignment.Top }) {
      Stack({ alignContent: Alignment.Center }) {
        Row()
          .width('100%').height(52)
          .borderRadius(26)
          .attributeModifier(new GlassCapsuleMaterial('#1C1C1E', true, this.materialStyle))
          .hitTestBehavior(HitTestMode.None)
          .accessibilityLevel('no-hide-descendants')
        Row()
          .width('100%').height(52)
          .borderRadius(26)
          .backgroundColor(immersiveCapsuleTint(this.readerMaterialLevel, true, '1C1C1E'))
          .hitTestBehavior(HitTestMode.None)
          .accessibilityLevel('no-hide-descendants')
        if (this.progressMode) {
          Row() {
            Slider({
              value: this.progressPage,
              min: 1,
              max: Math.max(2, this.totalImages),
              step: 1,
              direction: Axis.Horizontal,
              reverse: this.readingMode === 1,
              style: SliderStyle.OutSet
            })
              .direction(Direction.Ltr)
              .width('100%')
              .height(44)
              .trackThickness(4)
              .blockSize({ width: 20, height: 20 })
              .trackColor('#4DFFFFFF')
              .selectedColor(this.appearanceColors.primary)
              .blockColor(COLOR_WHITE)
              .showTips(false)
              .enabled(this.totalImages > 1 && !this.isLoading)
              .accessibilityText('阅读页码')
              .onChange((value: number, mode: SliderChangeMode) => {
                this.onProgressChange(value, mode);
              })
              .onTouch((event: TouchEvent) => {
                this.onProgressTouch(event);
              })
          }
          .width('100%')
          .height(52)
          .alignItems(VerticalAlign.Center)
          .padding({ left: 14, right: 14 })
          .transition(this.animationsOn
            ? TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.96, y: 0.96 }))
            : TransitionEffect.IDENTITY)
        } else {
          Row() {
            Button('上一话', { type: ButtonType.Normal })
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(COLOR_WHITE)
              .backgroundColor(Color.Transparent)
              .borderRadius(22)
              .padding({ left: 4, right: 4 })
              .height(44)
              .layoutWeight(1)
              .opacity(this.hasPrevChapter && !this.isLoading ? 1 : 0.38)
              .enabled(this.hasPrevChapter && !this.isLoading)
              .onClick(() => this.goPrevChapter())

            Button({ type: ButtonType.Normal }) {
              Text(this.currentReaderPageRange())
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(COLOR_WHITE)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .backgroundColor(Color.Transparent)
            .borderRadius(22)
            .padding({ left: 4, right: 4 })
            .height(44)
            .layoutWeight(1)
            .enabled(this.totalImages > 1 && !this.isLoading)
            .accessibilityText(this.currentReaderPageRange() + '，点击调整进度')
            .onClick(() => this.openProgressControl())

            Button('下一话', { type: ButtonType.Normal })
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(COLOR_WHITE)
              .backgroundColor(Color.Transparent)
              .borderRadius(22)
              .padding({ left: 4, right: 4 })
              .height(44)
              .layoutWeight(1)
              .opacity(this.hasNextChapter && !this.isLoading ? 1 : 0.38)
              .enabled(this.hasNextChapter && !this.isLoading)
              .onClick(() => this.goNextChapter())
          }
          .width('100%')
          .height(52)
          .alignItems(VerticalAlign.Center)
          .padding({ left: 6, right: 6 })
          .transition(this.animationsOn
            ? TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.96, y: 0.96 }))
            : TransitionEffect.IDENTITY)
        }
      }
      .width('100%')
      .constraintSize({ maxWidth: 360 })
      .height(52)
      .borderRadius(26)
    }
    .width('100%')
    .height(this.readerBottomBarHeight())
    .padding({ left: 12, right: 12, top: 8, bottom: Math.max(0, this.readerBottomInset - 7) })
    .attributeModifier(this.readerBarBackground)
    .opacity(this.showControls ? 1 : 0)
    .hitTestBehavior(this.showControls ? HitTestMode.Default : HitTestMode.None)
    .accessibilityLevel(this.showControls ? 'auto' : 'no-hide-descendants')
  }

  @Builder
  readerInfoCapsule() {
    Stack() {
      Row()
        .width('100%').height(52)
        .borderRadius(26)
        .attributeModifier(new GlassCapsuleMaterial('#1C1C1E', true, this.materialStyle))
        .hitTestBehavior(HitTestMode.None)
        .accessibilityLevel('no-hide-descendants')
      Row()
        .width('100%').height(52)
        .borderRadius(26)
        .backgroundColor(immersiveCapsuleTint(this.readerMaterialLevel, true, '1C1C1E'))
        .hitTestBehavior(HitTestMode.None)
        .accessibilityLevel('no-hide-descendants')
      Row({ space: 4 }) {
        Stack({ alignContent: Alignment.Center }) {
          SymbolGlyph($r('sys.symbol.chevron_left'))
            .fontSize(24)
            .fontColor([COLOR_WHITE])
        }
        .width(40)
        .height(48)
        .accessibilityGroup(true)
        .accessibilityText('返回')
        .onClick(() => this.onBack())
        Column({ space: 2 }) {
          Text('第' + this.currentOrder + '话')
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_WHITE)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
          Text(this.comicTitle)
            .fontSize(13)
            .fontColor('#D9FFFFFF')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .height(52)
      .alignItems(VerticalAlign.Center)
      .padding({ left: 6, right: 14 })
      .borderRadius(26)
    }
    .width('100%').height(52)
    .borderRadius(26)
  }

  @Builder
  readerActionCapsule() {
    Stack() {
      Row()
        .width('100%').height(52)
        .borderRadius(26)
        .attributeModifier(new GlassCapsuleMaterial('#1C1C1E', true, this.materialStyle))
        .hitTestBehavior(HitTestMode.None)
        .accessibilityLevel('no-hide-descendants')
      Row()
        .width('100%').height(52)
        .borderRadius(26)
        .backgroundColor(immersiveCapsuleTint(this.readerMaterialLevel, true, '1C1C1E'))
        .hitTestBehavior(HitTestMode.None)
        .accessibilityLevel('no-hide-descendants')
      Row() {
        Stack({ alignContent: Alignment.Center }) {
          SymbolGlyph($r('sys.symbol.square_and_arrow_down'))
            .fontSize(24)
            .fontColor([COLOR_WHITE])
        }
        .width(48)
        .height(48)
        .accessibilityGroup(true)
        .accessibilityText('下载章节')
        .bindMenu(this.readerDownloadMenu(), compatibleMenuOptions({
          placement: Placement.BottomRight,
          offset: { x: 0, y: 8 },
          showInSubWindow: false,
          onAppear: (): void => {
            this.cancelChapterSwipe();
            if (this.autoReading) {
              this.stopAutoReading(true);
            }
            this.downloadMenuVisible = true;
            this.resetProgressControl();
          },
          onDisappear: (): void => {
            this.downloadMenuVisible = false;
          }
        }, this.materialStyle, this.readerMaterialLevel))
        Stack({ alignContent: Alignment.Center }) {
          SymbolGlyph($r('sys.symbol.gearshape'))
            .fontSize(24)
            .fontColor([COLOR_WHITE])
        }
        .width(48)
        .height(48)
        .accessibilityGroup(true)
        .accessibilityText('阅读设置')
        .onClick(() => this.openReaderSettings())
      }
      .width('100%')
      .height(52)
      .alignItems(VerticalAlign.Center)
      .justifyContent(FlexAlign.Center)
      .padding({ left: 6, right: 6 })
      .borderRadius(26)
    }
    .width('100%').height(52)
    .borderRadius(26)
  }

  /** 材质仅在两个胶囊各自的标题栏范围内绘制，不再创建横贯顶部的标题栏背板。 */
  @Builder
  readerTopBar() {
    Row({ space: 12 }) {
      Navigation() {
      }
      .layoutWeight(1)
      .constraintSize({ maxWidth: 440 })
      .height(52)
      .backgroundColor(Color.Transparent)
      .borderRadius(26)
      .clip(true)
      .mode(NavigationMode.Stack)
      .hideBackButton(true)
      .hideToolBar(true)
      .title({ builder: this.readerInfoCapsule, height: 52 }, {
        barStyle: BarStyle.STACK,
        backgroundColor: Color.Transparent,
        backgroundBlurStyle: BlurStyle.NONE,
        systemMaterial: noImmersiveMaterial()
      })
      .hideTitleBar(false)
      .ignoreLayoutSafeArea([], [])

      Navigation() {
      }
      .width(108)
      .height(52)
      .backgroundColor(Color.Transparent)
      .borderRadius(26)
      .clip(true)
      .mode(NavigationMode.Stack)
      .hideBackButton(true)
      .hideToolBar(true)
      .title({ builder: this.readerActionCapsule, height: 52 }, {
        barStyle: BarStyle.STACK,
        backgroundColor: Color.Transparent,
        backgroundBlurStyle: BlurStyle.NONE,
        systemMaterial: noImmersiveMaterial()
      })
      .hideTitleBar(false)
      .ignoreLayoutSafeArea([], [])
    }
    .width('100%')
    .height(this.readerTopInset + 60)
    .alignItems(VerticalAlign.Center)
    .justifyContent(FlexAlign.SpaceBetween)
    .padding({ left: 12, right: 12, top: this.readerTopInset + 4, bottom: 4 })
    .attributeModifier(this.readerBarBackground)
    .opacity(this.showControls ? 1 : 0)
    .hitTestBehavior(this.showControls ? HitTestMode.Default : HitTestMode.None)
    .accessibilityLevel(this.showControls ? 'auto' : 'no-hide-descendants')
  }

  private onAutoReadButtonTouch(event: TouchEvent): void {
    if (event.type !== TouchType.Down && event.type !== TouchType.Up && event.type !== TouchType.Cancel) {
      return;
    }
    const pressed = event.type === TouchType.Down;
    if (!this.animationsOn) {
      this.autoReadButtonPressed = false;
      return;
    }
    this.getUIContext().animateTo({
      duration: pressed ? 80 : 320,
      curve: pressed ? Curve.EaseOut : READER_AUTO_BUTTON_SPRING
    }, (): void => {
      this.autoReadButtonPressed = pressed;
    });
  }

  @Builder
  autoReadControl() {
    Stack() {
      GlassActionButton({
        label: this.autoReading ? '暂停' : '继续', buttonWidth: 72, buttonHeight: 36, readerMaterial: true,
        onActivate: (): void => this.setAutoReading(!this.autoReading)
      })
    }
    .width(72).height(36)
    .scale({ x: this.autoReadButtonPressed ? 1.06 : 1, y: this.autoReadButtonPressed ? 0.84 : 1 })
    .onTouch((event: TouchEvent): void => this.onAutoReadButtonTouch(event))
    .position({ left: this.readerLeftInset + 12,
      bottom: this.showControls ? this.readerBottomBarHeight() + 8 : this.readerBottomInset + 10 })
  }

  build() {
    Navigation() {
      Stack({ alignContent: Alignment.TopStart }) {
        this.readerWithBottomBar()
        this.readerTopBar()
        if ((this.autoReading || this.autoReadPaused) && !this.showSheet) {
          this.autoReadControl()
        }
        if (this.readerShowStatus && !this.readerControlsFadingOut && this.isImmersiveReading()) {
          Stack({ alignContent: Alignment.BottomEnd }) {
            ReaderStatusIndicator()
          }
          .width('100%')
          .height('100%')
          .padding({ right: this.readerRightInset + 12, bottom: this.readerBottomInset + 8 })
          .hitTestBehavior(HitTestMode.None)
          .transition(this.animationsOn
            ? TransitionEffect.OPACITY.animation({ duration: READER_CONTROLS_FADE_MS, curve: Curve.EaseOut })
            : TransitionEffect.IDENTITY)
        }
      }
      .width('100%')
      .height('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(COLOR_READER_BG)
    .mode(NavigationMode.Stack)
    .titleMode(NavigationTitleMode.Mini)
    .hideBackButton(true)
    .hideToolBar(true)
    // 主导航完全隐藏标题栏；顶部只保留两个限定圆角范围的材质宿主。
    .hideTitleBar(true)
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP])
    .onSizeChange((_oldSize: SizeOptions, size: SizeOptions): void => {
      // Window 尚未就绪时，用当前布局尺寸提供初始值，避免读取物理屏幕高度。
      if (this.readerWindow === undefined) {
        this.updateReaderWindowSize(Number(size.width), Number(size.height), false);
      }
    })
  }

  private openReaderSettings(): void {
    this.cancelChapterSwipe();
    if (this.autoReading) {
      this.stopAutoReading(true);
    }
    this.updateReaderWindowMetrics();
    this.readerSettingsMeasuredHeight = 0;
    this.resetProgressControl();
    this.readerSettingsTab = 0;
    this.sheetKind = 'settings';
    this.showSheet = true;
  }

  /** 底部弹窗统一分发（单 bindSheet 避免多实例互相顶掉） */
  @Builder
  unifiedSheet() {
    if (this.sheetKind === 'settings') {
      this.readerSettingsSheet()
    } else if (this.sheetKind === 'export') {
      this.exportSheet()
    } else if (this.sheetKind === 'download') {
      ChapterDownloadSheet({
        chapters: this.readerDownloadChapters,
        selectedOrders: $downloadSelected,
        isDownloaded: (order: number): boolean => this.readerChapterDownloaded(order),
        onStart: (): void => this.startReaderDownloadSelected()
      })
    }
  }

  private async changeReaderStatus(enabled: boolean): Promise<void> {
    const request = ++this.readerStatusChangeId;
    try {
      const cache = await CacheManager.getInstance();
      if (!this.readerWindowActive || request !== this.readerStatusChangeId) {
        return;
      }
      if (!cache.isReady()) {
        throw new Error('设置存储尚未就绪');
      }
      cache.saveSetting('reader_show_status', enabled ? 'true' : 'false');
      this.readerShowStatus = enabled;
    } catch (_error) {
      if (this.readerWindowActive && request === this.readerStatusChangeId) {
        showImmersiveToast({ message: '显示设置保存失败，请重试', duration: 1600 });
      }
    }
  }

  /** 标题和分栏固定，正文在短窗口内独立滚动。 */
  @Builder
  readerSettingsSheet() {
    Column() {
      Column({ space: 4 }) {
        Text('')
          .width(36)
          .height(4)
          .borderRadius(2)
          .backgroundColor(COLOR_TEXT_SECONDARY)
          .opacity(0.32)
        Text('阅读设置')
          .width('100%')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_TITLE)
        ReaderSettingSegments({
          items: READER_SETTINGS_TABS,
          selected: this.readerSettingsTab,
          groupLabel: '设置分类',
          asTab: true,
          animationsOn: this.animationsOn,
          onSelect: (index: number): void => this.selectReaderSettingsTab(index)
        })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 6, bottom: 8 })

      Swiper(this.readerSettingsController) {
        this.readerSettingsTabContent(0)
        this.readerSettingsTabContent(1)
      }
      .width('100%')
      .layoutWeight(1)
      .indicator(false)
      .loop(false)
      .disableSwipe(true)
      .duration(this.animationsOn ? 220 : 0)
      .curve(Curve.EaseInOut)
      .onAppear((): void => { this.readerSettingsController.changeIndex(this.readerSettingsTab, false); })
      .clip(true)
    }
    .width('100%')
    .height(this.readerSettingsContentHeight())
    .padding({ left: this.readerLeftInset, right: this.readerRightInset })
    .backgroundColor(COLOR_CARD)
    .borderRadius({ topLeft: 20, topRight: 20 })
  }

  private selectReaderSettingsTab(index: number): void {
    if ((index === 0 || index === 1) && index !== this.readerSettingsTab) {
      this.readerSettingsController.changeIndex(index, this.animationsOn);
      this.readerSettingsTab = index;
    }
  }

  @Builder
  readerSettingsTabContent(tab: number) {
    Scroll() {
      Column() {
        if (tab === 0) {
          this.readerReadingSettings()
        } else {
          this.readerDisplaySettings()
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 4, bottom: this.readerBottomInset + 12 })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Auto)
    .edgeEffect(EdgeEffect.Spring)
    .accessibilityLevel(this.readerSettingsTab === tab ? 'auto' : 'no-hide-descendants')
  }

  @Builder
  readerReadingSettings() {
    Column({ space: 4 }) {
      Row({ space: 14 }) {
        Text('阅读模式')
          .fontSize(15)
          .fontColor(COLOR_TEXT_TITLE)
        Column() {
          ReaderSettingSegments({
            items: READER_MODES,
            selected: this.readingMode <= 2 ? 0 : 1,
            groupLabel: '阅读模式',
            animationsOn: this.animationsOn,
            onSelect: (index: number): void => {
              this.switchReadingMode(index === 0 ? this.lastPagedReadingMode : this.lastStripReadingMode);
            }
          })
        }
        .layoutWeight(1)
        .constraintSize({ maxWidth: 240 })
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)

      if (this.readingMode <= 2) {
        ReaderSettingSelect({
          label: '翻页方向',
          options: READER_DIRECTION_OPTIONS,
          selected: this.readingMode,
          onSelect: (index: number): void => { this.switchReadingMode(index); }
        })
        ReaderLayoutOptions({
          layout: this.pageLayout,
          effect: this.turnEffect,
          showTurnEffect: this.readingMode <= 1,
          onEffectChange: (effect: ReaderTurnEffect): void => { this.changeTurnEffect(effect); },
          firstSingle: this.firstImageSingle,
          onLayoutChange: (layout: ReaderPageLayout): void => { this.changePageLayout(layout); },
          onFirstSingleChange: (enabled: boolean): void => { this.changeFirstImageSingle(enabled); }
        })
      } else {
        ReaderSettingToggle({
          label: '页间留缝',
          checked: this.readingMode === 3,
          onChange: (enabled: boolean): void => { this.switchReadingMode(enabled ? 3 : 4); }
        })
      }
      Column() {
        Row({ space: 12 }) {
          Text('自动阅读').fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_TITLE)
            .layoutWeight(1)
          GlassActionButton({
            label: this.autoReading ? '暂停' : this.autoReadPaused ? '继续' : '开始', buttonWidth: 72, buttonHeight: 36, emphasized: true,
            onActivate: (): void => { this.setAutoReading(!this.autoReading); }
          })
        }
        .width('100%').height(44)
        ReaderSettingSelect({
          label: '速度',
          options: READER_AUTO_SPEED_OPTIONS,
          selected: this.autoReadSpeed,
          onSelect: (index: number): void => { this.setAutoReadSpeed(index); }
        })
      }
      .width('100%').padding({ left: 12, right: 12, top: 4, bottom: 4 })
      .borderRadius(16).border({ width: 1, color: COLOR_DIVIDER })
      ReaderSettingToggle({
        label: '音量键翻页',
        checked: this.volumeTurnEnabled,
        onChange: (enabled: boolean): void => { this.toggleVolumeTurn(enabled); }
      })
    }
    .width('100%')
  }

  @Builder
  readerDisplaySettings() {
    Column({ space: 4 }) {
      Row() {
        Text('亮度').fontSize(15).fontColor(COLOR_TEXT_TITLE)
        Text(this.readerBrightness < 0 ? '跟随系统' : Math.round(this.readerBrightness * 100) + '%')
          .fontSize(13).fontColor(COLOR_TEXT_SECONDARY)
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)
      .padding({ top: 6 })
      Slider({
        value: this.readerBrightness < 0 ? 0.5 : this.readerBrightness,
        min: 0.1,
        max: 1.0,
        step: 0.01,
        style: SliderStyle.OutSet
      })
        .width('100%')
        .height(44)
        .trackColor(this.appearanceColors.tint)
        .selectedColor(this.appearanceColors.primary)
        .showTips(false)
        .accessibilityText('阅读亮度')
        .onChange((value: number, mode: SliderChangeMode): void => {
          this.readerBrightness = value;
          if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
            this.applyBrightness();
          }
        })

      ReaderSettingSelect({
        label: '屏幕方向',
        options: READER_ORIENTATION_OPTIONS,
        selected: Math.max(0, READER_ORIENTATIONS.indexOf(this.orientation)),
        onSelect: (index: number): void => {
          this.orientation = READER_ORIENTATIONS[index];
          this.applyOrientation();
        }
      })
      ReaderSettingToggle({
        label: '显示时间和电量',
        checked: this.readerShowStatus,
        onChange: (enabled: boolean): void => { this.changeReaderStatus(enabled); }
      })
      if (this.readingMode > 2 && this.readerWindowWidth >= 600) {
        ReaderWidthOptions({
          contentWidth: this.stripReaderWidth,
          onWidthChange: (width: number): void => { this.changeReaderStripWidth(width); }
        })
      }
    }
    .width('100%')
  }

  private readerSettingsSheetWidth(): Dimension {
    return this.readerWindowWidth > 0 ? Math.min(560, this.readerWindowWidth) : '100%';
  }

  private updateReaderSettingsHeight(height: number): void {
    if (!this.showSheet || this.sheetKind !== 'settings') {
      return;
    }
    const next = this.getUIContext().px2vp(height);
    if (Number.isFinite(next) && next > 0 && Math.abs(this.readerSettingsMeasuredHeight - next) > 0.5) {
      this.readerSettingsMeasuredHeight = next;
    }
  }

  /** 两栏共用一个挡位，内容变化时保持面板高度，由正文承担滚动。 */
  private readerSettingsSheetHeight(): number {
    const height = Math.max(1, this.readerWindowHeight);
    return Math.max(1, Math.min(384 + this.readerBottomInset, height * 0.82, height - this.readerTopInset - 12));
  }

  private readerSettingsContentHeight(): number {
    const requested = this.readerSettingsSheetHeight();
    return this.readerSettingsMeasuredHeight > 0
      ? Math.min(requested, this.readerSettingsMeasuredHeight) : requested;
  }
}
