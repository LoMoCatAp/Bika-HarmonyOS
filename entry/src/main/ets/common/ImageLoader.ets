import { image } from '@kit.ImageKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { BikaHttpClient } from '../network/BikaHttpClient';

/** 磁盘缓存条目 */
interface DiskEntry {
  path: string;
  mtime: number;
  size: number;
}

/**
 * 图片加载器：
 * 1. 用自己的网络栈下载图片字节（UA okhttp/3.8.1，go2778 镜像域名直连），
 *    不再依赖 ArkUI Image 组件的系统网络栈（其 TLS/DNS 行为不可控，导致读图失败）；
 * 2. 字节解码为 PixelMap 供 Image 组件显示；
 * 3. 三级缓存：内存 LRU（160 张）→ 磁盘文件缓存（200MB LRU）→ 网络；
 * 4. 单飞去重 + 多候选 URL 顺序尝试（镜像回退语义）。
 */
export class ImageLoader {
  private static readonly MAX_CACHE: number = 160;
  /** 磁盘缓存上限（字节） */
  private static readonly MAX_DISK_BYTES: number = 200 * 1024 * 1024;
  private static cache: Map<string, PixelMap> = new Map();
  private static order: string[] = [];
  private static pending: Map<string, Promise<PixelMap>> = new Map();
  /** DNS 优化选中的图片直连 IP（空 = 默认系统解析） */
  private static customImageIps: string[] = [];
  /** 磁盘缓存目录 */
  private static diskDir: string = '';
  private static diskReady: boolean = false;
  private static diskBytes: number = 0;
  private static diskEntries: Map<string, number> = new Map();
  private static diskQueue: Promise<void> = Promise.resolve();
  private static cacheRevision: number = 0;

  static setCustomImageIps(ips: string[]): void {
    ImageLoader.customImageIps = ips.slice(0);
  }

  /** 初始化磁盘缓存目录（EntryAbility 注入应用上下文） */
  static initDiskCache(ctx: common.UIAbilityContext): void {
    try {
      let dir = ctx.cacheDir + '/imgcache';
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir);
      }
      ImageLoader.diskDir = dir;
      ImageLoader.diskReady = true;
      ImageLoader.diskQueue = ImageLoader.indexDisk(ImageLoader.cacheRevision);
    } catch (err) {
      console.warn('[ImageLoader] initDiskCache failed: ' + JSON.stringify(err));
    }
  }

  private static hashOf(url: string): string {
    let h = 5381;
    for (let i = 0; i < url.length; i++) {
      h = ((h << 5) + h + url.charCodeAt(i)) >>> 0;
    }
    return h.toString(16);
  }

  private static diskPath(url: string): string {
    return ImageLoader.diskDir + '/' + ImageLoader.hashOf(url);
  }

  /** 图片是否已有磁盘缓存文件（拖拽分享用） */
  static diskFilePath(url: string): string {
    if (!ImageLoader.diskReady || url.length === 0) {
      return '';
    }
    let path = ImageLoader.diskPath(url);
    try {
      return fs.accessSync(path) ? path : '';
    } catch (err) {
      return '';
    }
  }

  /** 启动时异步建立一次索引，之后按新增文件维护容量，避免每张图片落盘都遍历缓存目录。 */
  private static async indexDisk(revision: number): Promise<void> {
    try {
      const entries: DiskEntry[] = [];
      for (const name of await fs.listFile(ImageLoader.diskDir)) {
        if (revision !== ImageLoader.cacheRevision) {
          return;
        }
        const path = ImageLoader.diskDir + '/' + name;
        try {
          const stat = await fs.stat(path);
          entries.push({ path, mtime: stat.mtime, size: stat.size });
        } catch (_error) {
          // 文件可能已被系统清理。
        }
      }
      if (revision !== ImageLoader.cacheRevision) {
        return;
      }
      entries.sort((a: DiskEntry, b: DiskEntry): number => a.mtime - b.mtime);
      ImageLoader.diskEntries.clear();
      ImageLoader.diskBytes = 0;
      for (const entry of entries) {
        ImageLoader.diskEntries.set(entry.path, entry.size);
        ImageLoader.diskBytes += entry.size;
      }
      await ImageLoader.trimDisk(revision);
    } catch (_error) {
      // 缓存不可用不影响正常加载。
    }
  }

  private static async trimDisk(revision: number): Promise<void> {
    for (const path of ImageLoader.diskEntries.keys()) {
      if (revision !== ImageLoader.cacheRevision || ImageLoader.diskBytes <= ImageLoader.MAX_DISK_BYTES) {
        break;
      }
      ImageLoader.diskBytes -= ImageLoader.diskEntries.get(path) ?? 0;
      ImageLoader.diskEntries.delete(path);
      try {
        await fs.unlink(path);
      } catch (_error) {
        // 已被系统清理时继续淘汰。
      }
    }
  }

  private static async readDisk(url: string): Promise<ArrayBuffer | null> {
    if (!ImageLoader.diskReady) {
      return null;
    }
    try {
      const file = await fs.open(ImageLoader.diskPath(url), fs.OpenMode.READ_ONLY);
      try {
        const stat = await fs.stat(file.fd);
        const bytes = new ArrayBuffer(stat.size);
        return stat.size > 0 && await fs.read(file.fd, bytes) === stat.size ? bytes : null;
      } finally {
        await fs.close(file);
      }
    } catch (_error) {
      return null;
    }
  }

  /** 解码通过才缓存，写入和淘汰串行执行，不等待磁盘操作就可以出图。 */
  private static writeDisk(url: string, bytes: ArrayBuffer, revision: number): void {
    if (!ImageLoader.diskReady || bytes.byteLength > ImageLoader.MAX_DISK_BYTES) {
      return;
    }
    const path = ImageLoader.diskPath(url);
    ImageLoader.diskQueue = ImageLoader.diskQueue.then(async (): Promise<void> => {
      if (revision !== ImageLoader.cacheRevision) {
        return;
      }
      const file = await fs.open(path, fs.OpenMode.WRITE_ONLY | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      let written: number = 0;
      try {
        written = await fs.write(file.fd, bytes);
      } finally {
        await fs.close(file);
      }
      if (revision !== ImageLoader.cacheRevision || written !== bytes.byteLength) {
        await fs.unlink(path);
        return;
      }
      ImageLoader.diskBytes -= ImageLoader.diskEntries.get(path) ?? 0;
      ImageLoader.diskEntries.delete(path);
      ImageLoader.diskEntries.set(path, written);
      ImageLoader.diskBytes += written;
      await ImageLoader.trimDisk(revision);
    }).catch((_error: Error): void => {
      // 磁盘缓存失败不影响显示。
    });
  }

  /** 磁盘缓存占用字节数 */
  static diskCacheBytes(): number {
    if (!ImageLoader.diskReady) {
      return 0;
    }
    try {
      let files = fs.listFileSync(ImageLoader.diskDir);
      let total = 0;
      for (let name of files) {
        total += fs.statSync(ImageLoader.diskDir + '/' + name).size;
      }
      return total;
    } catch (err) {
      return 0;
    }
  }

  static getCustomImageIps(): string[] {
    return ImageLoader.customImageIps.slice(0);
  }

  /** 生成图片 URL 的 IP 直连变体（保留路径，SNI/Host 指回原域名） */
  private static ipVariants(url: string): string[] {
    if (ImageLoader.customImageIps.length === 0) {
      return [];
    }
    let schemeIdx = url.indexOf('://');
    if (schemeIdx < 0) {
      return [];
    }
    let hostStart = schemeIdx + 3;
    let pathIdx = url.indexOf('/', hostStart);
    if (pathIdx < 0) {
      return [];
    }
    let path = url.substring(pathIdx);
    let out: string[] = [];
    for (let ip of ImageLoader.customImageIps) {
      out.push('https://' + ip + path);
    }
    return out;
  }

  private static hostOf(url: string): string {
    let schemeIdx = url.indexOf('://');
    if (schemeIdx < 0) {
      return '';
    }
    let hostStart = schemeIdx + 3;
    let pathIdx = url.indexOf('/', hostStart);
    return pathIdx < 0 ? url.substring(hostStart) : url.substring(hostStart, pathIdx);
  }

  /** 同步取缓存（供组件首帧使用） */
  static getCached(url: string): PixelMap | null {
    const pm = ImageLoader.cache.get(url);
    if (pm !== undefined) {
      ImageLoader.touch(url);
    }
    return pm ?? null;
  }

  static cachedCandidate(urls: string[]): PixelMap | null {
    for (const url of urls) {
      const pm = ImageLoader.getCached(url);
      if (pm !== null) {
        return pm;
      }
    }
    return null;
  }

  private static async decode(bytes: ArrayBuffer): Promise<PixelMap> {
    const source = image.createImageSource(bytes);
    try {
      return await source.createPixelMap();
    } finally {
      await source.release();
    }
  }

  private static async loadOne(url: string, revision: number): Promise<PixelMap> {
    const bytes = await ImageLoader.readDisk(url);
    if (bytes !== null) {
      try {
        return await ImageLoader.decode(bytes);
      } catch (_error) {
        // 损坏的缓存由本次成功的网络结果替换。
      }
    }
    return ImageLoader.download(url, revision);
  }

  /** 按候选顺序加载，全部失败抛最后一个错误 */
  static async load(urls: string[]): Promise<PixelMap> {
    const cached = ImageLoader.cachedCandidate(urls);
    if (cached !== null) {
      return cached;
    }
    const revision = ImageLoader.cacheRevision;
    // 镜像已落盘时先解码本地文件，避免每次都重新等原站超时。
    const local = urls.find((url: string): boolean => !!url && ImageLoader.diskEntries.has(ImageLoader.diskPath(url)));
    const candidates = local !== undefined && local !== urls[0]
      ? [local].concat(urls.filter((url: string): boolean => url !== local)) : urls;
    let lastErr: Error = new Error('no valid url');
    for (const url of candidates) {
      if (!url || revision !== ImageLoader.cacheRevision) {
        continue;
      }
      const ready = ImageLoader.getCached(url);
      if (ready !== null) {
        return ready;
      }
      // 预读、页面和滑条共享磁盘解码及网络请求。主站失败时所有等待者都能继续尝试镜像。
      let task = ImageLoader.pending.get(url);
      if (task === undefined) {
        task = ImageLoader.loadOne(url, revision);
        ImageLoader.pending.set(url, task);
      }
      try {
        const pm = await task;
        if (revision === ImageLoader.cacheRevision && !ImageLoader.cache.has(url)) {
          ImageLoader.put(url, pm);
        }
        return pm;
      } catch (err) {
        lastErr = err as Error;
      } finally {
        if (ImageLoader.pending.get(url) === task) {
          ImageLoader.pending.delete(url);
        }
      }
    }
    throw lastErr;
  }

  /** 下载原始字节（供下载器写本地文件；含镜像回退与自定义 DNS 直连变体） */
  /** 是否代理模式（规则模式 VPN 系统代理） */
  static proxyMode(): boolean {
    return AppStorage.get<boolean>('bika_use_proxy') ?? false;
  }

  static async downloadBytes(urls: string[]): Promise<ArrayBuffer> {
    let lastErr: Error = new Error('no valid url');
    for (let url of urls) {
      if (!url || url.length === 0) {
        continue;
      }
      // 代理模式：域名直发，由系统代理分流（不走 IP 直连）
      if (ImageLoader.proxyMode()) {
        try {
          let headers: Record<string, string> = { 'User-Agent': 'okhttp/3.8.1' };
          return await BikaHttpClient.downloadBinaryViaProxy(url, headers);
        } catch (err) {
          lastErr = err as Error;
          console.warn('[ImageLoader] proxy downloadBytes failed ' + url + ': ' + lastErr.message);
        }
        continue;
      }
      let host = ImageLoader.hostOf(url);
      let variants = ImageLoader.ipVariants(url);
      let candidates: string[] = [url].concat(variants);
      for (let candidate of candidates) {
        let isIpDirect = candidate !== url;
        try {
          let headers: Record<string, string> = { 'User-Agent': 'okhttp/3.8.1' };
          if (isIpDirect && host.length > 0) {
            headers['Host'] = host;
          }
          return await BikaHttpClient.downloadBinary(candidate, headers, isIpDirect ? host : '');
        } catch (err) {
          lastErr = err as Error;
          console.warn('[ImageLoader] downloadBytes failed ' + candidate + ': ' + lastErr.message);
        }
      }
    }
    throw lastErr;
  }

  /** 下载并解码为 PixelMap（含自定义 DNS 直连变体） */
  private static async download(url: string, revision: number): Promise<PixelMap> {
    // 代理模式：域名直发，由系统代理分流
    if (ImageLoader.proxyMode()) {
      let headers: Record<string, string> = { 'User-Agent': 'okhttp/3.8.1' };
      let bytes = await BikaHttpClient.downloadBinaryViaProxy(url, headers);
      const pm = await ImageLoader.decode(bytes);
      ImageLoader.writeDisk(url, bytes, revision);
      return pm;
    }
    let host = ImageLoader.hostOf(url);
    let variants = ImageLoader.ipVariants(url);
    let candidates: string[] = [url].concat(variants);
    let lastErr: Error = new Error('download failed');
    for (let candidate of candidates) {
      let isIpDirect = candidate !== url;
      try {
        let headers: Record<string, string> = { 'User-Agent': 'okhttp/3.8.1' };
        if (isIpDirect && host.length > 0) {
          headers['Host'] = host;
        }
        let bytes = await BikaHttpClient.downloadBinary(candidate, headers, isIpDirect ? host : '');
        const pm = await ImageLoader.decode(bytes);
        ImageLoader.writeDisk(url, bytes, revision);
        return pm;
      } catch (err) {
        lastErr = err as Error;
      }
    }
    throw lastErr;
  }

  private static put(url: string, pm: PixelMap): void {
    ImageLoader.cache.set(url, pm);
    ImageLoader.order.push(url);
    if (ImageLoader.order.length > ImageLoader.MAX_CACHE) {
      let oldest = ImageLoader.order.shift();
      if (oldest !== undefined) {
        ImageLoader.cache.delete(oldest);
      }
    }
  }

  private static touch(url: string): void {
    let idx = ImageLoader.order.indexOf(url);
    if (idx >= 0) {
      ImageLoader.order.splice(idx, 1);
    }
    ImageLoader.order.push(url);
  }

  /** 当前内存缓存张数 */
  static cachedCount(): number {
    return ImageLoader.cache.size;
  }

  /** 清空内存 + 磁盘图片缓存 */
  static clearCache(): void {
    ImageLoader.cacheRevision++;
    ImageLoader.pending.clear();
    ImageLoader.diskEntries.clear();
    ImageLoader.diskBytes = 0;
    ImageLoader.cache.clear();
    ImageLoader.order = [];
    if (ImageLoader.diskReady) {
      try {
        let files = fs.listFileSync(ImageLoader.diskDir);
        for (let name of files) {
          fs.unlinkSync(ImageLoader.diskDir + '/' + name);
        }
      } catch (err) {
        console.warn('[ImageLoader] clearDisk failed');
      }
    }
  }
}