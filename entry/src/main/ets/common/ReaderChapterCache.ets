import { image } from '@kit.ImageKit';
import { BikaPageDoc } from '../models/Comic';
import { ApiService } from '../network/ApiService';
import { ImageUrlManager } from '../network/ImageUrlManager';
import { CacheManager } from './CacheManager';
import { DownloadManager } from './DownloadManager';
import { ImageLoader } from './ImageLoader';

export interface ReaderImage {
  url: string;
  candidates: string[];
  localPreview?: PixelMap;
  aspectRatio?: number;
}

export interface ReaderChapter {
  images: ReaderImage[];
  newPages?: BikaPageDoc[];
}

/** 每个阅读器独立持有本话和前后各一话。预读只准备图片，已读、历史和接续由阅读器在切换成功后提交。 */
export class ReaderChapterCache {
  private readonly comicId: string;
  private readonly offlineOnly: boolean;
  private readonly chapters: Map<number, Promise<ReaderChapter>> = new Map();
  private readonly warming: Set<number> = new Set();

  constructor(comicId: string, offlineOnly: boolean) {
    this.comicId = comicId;
    this.offlineOnly = offlineOnly;
  }

  retain(orders: number[]): void {
    this.chapters.forEach((_value: Promise<ReaderChapter>, order: number): void => {
      if (!orders.includes(order)) {
        this.chapters.delete(order);
        this.warming.delete(order);
      }
    });
  }

  load(order: number, localDir: string = '', localCount: number = 0): Promise<ReaderChapter> {
    const existing = this.chapters.get(order);
    if (existing !== undefined) {
      return existing;
    }
    const request = this.readChapter(order, localDir, localCount);
    this.chapters.set(order, request);
    request.catch((_error: Error): void => {
      if (this.chapters.get(order) === request) {
        this.chapters.delete(order);
        this.warming.delete(order);
      }
    });
    return request;
  }

  private async readChapter(order: number, dir: string, count: number): Promise<ReaderChapter> {
    const task = DownloadManager.getInstance().hasTask(this.comicId, order);
    if (task?.status === 'completed') {
      dir = task.dir;
      count = task.total;
    }
    const images: ReaderImage[] = [];
    if (dir.length > 0) {
      if (!Number.isInteger(count) || count <= 0) {
        throw new Error('本地章节没有可阅读的图片');
      }
      for (let i = 0; i < count; i++) {
        images.push({ url: 'file://' + dir + '/' + i + '.jpg', candidates: [] });
      }
      return { images };
    }
    if (this.offlineOnly) {
      throw new Error('这话还没下载');
    }

    let docs: BikaPageDoc[] = [];
    try {
      const saved = CacheManager.getInstanceIfReady()?.loadChapterPages(this.comicId, order);
      if (saved) {
        docs = JSON.parse(saved) as BikaPageDoc[];
      }
    } catch (_error) {
      // 缓存损坏时重新取目录。
    }
    const fetched = !this.validPages(docs);
    if (fetched) {
      docs = await ApiService.getInstance().getChapterPages(this.comicId, order);
    }
    if (!this.validPages(docs)) {
      throw new Error('章节暂无可阅读的图片，请稍后重试');
    }
    const manager = ImageUrlManager.getInstance();
    for (const doc of docs) {
      const candidates = manager.buildCandidateUrls(doc.media.fileServer, doc.media.path);
      images.push({ url: candidates[0], candidates });
    }
    return { images, newPages: fetched ? docs : undefined };
  }

  private validPages(docs: BikaPageDoc[]): boolean {
    return Array.isArray(docs) && docs.length > 0 &&
      docs.every((doc: BikaPageDoc): boolean => typeof doc?.media?.path === 'string' && doc.media.path.length > 0);
  }

  /** 只预取入口两张，优先准备落点。串行解码，避免与当前屏幕争抢带宽。 */
  async warm(order: number, fromEnd: boolean, active: () => boolean): Promise<void> {
    if (this.warming.has(order) || !active()) {
      return;
    }
    this.warming.add(order);
    const request = this.load(order);
    try {
      const chapter = await request;
      const images = chapter.images;
      for (let n = 0; n < Math.min(2, images.length); n++) {
        if (!active() || this.chapters.get(order) !== request) {
          return;
        }
        const item = images[fromEnd ? images.length - 1 - n : n];
        if (item.url.startsWith('file://')) {
          if (item.localPreview !== undefined) {
            continue;
          }
          const source = image.createImageSource(item.url.substring(7));
          try {
            item.localPreview = await source.createPixelMap();
          } finally {
            await source.release();
          }
        } else {
          await ImageLoader.load(item.candidates);
        }
      }
    } catch (_error) {
      // 预读失败不打断阅读，实际进入时仍可重试。
    } finally {
      if (this.chapters.get(order) === request) {
        this.warming.delete(order);
      }
    }
  }
}
