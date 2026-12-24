import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import test from 'node:test';
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

const require = createRequire(import.meta.url);
const studio = process.env.DEVECO_STUDIO_HOME || path.join(process.env.ProgramFiles || 'C:\\Program Files', 'Huawei', 'DevEco Studio');
const ts = require(path.join(process.env.DEVECO_SDK_HOME || path.join(studio, 'sdk'),
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const root = process.env.BIKA_PROJECT_ROOT || fileURLToPath(new URL('../', import.meta.url));
function subject(file, globals) {
  const source = fs.readFileSync(path.join(root, 'entry/src/main/ets/common', file + '.ets'), 'utf8')
    .replace(/^import .*;\r?\n/gm, '');
  const context = vm.createContext({ exports: {}, ...globals, console: { warn() {}, error() {} } });
  vm.runInContext(ts.transpileModule(source, {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
  }).outputText, context);
  return context.exports[file];
}

const docs = id => Array.from({ length: 5 }, (_, n) => ({ media: { fileServer: 'host', path: id + '/' + n } }));
function chapterHarness(offline = false) {
  const calls = [], images = [], tasks = new Map(), saved = new Map();
  const api = { async getChapterPages(_, id) { calls.push(id); return docs(id); } };
  const Cache = subject('ReaderChapterCache', {
    ApiService: { getInstance: () => api },
    CacheManager: { getInstanceIfReady: () => ({ loadChapterPages: (_, id) => saved.get(id) }) },
    DownloadManager: { getInstance: () => ({ hasTask: (_, id) => tasks.get(id) }) },
    ImageUrlManager: { getInstance: () => ({ buildCandidateUrls: (_, file) => [file] }) },
    ImageLoader: { load: async urls => images.push(urls[0]) },
    image: { createImageSource: path => ({
      createPixelMap: async () => { images.push(path); return { path }; }, release: async () => {}
    }) }
  });
  return { cache: new Cache('book', offline), calls, images, tasks, saved, api };
}

test('only the two entry images warm up, and returning reuses the directory without marking a read', async () => {
  const { cache, calls, images, saved } = chapterHarness();
  await cache.warm(2, true, () => true);
  await cache.warm(4, false, () => true);
  assert.deepEqual(images, ['2/4', '2/3', '4/0', '4/1']);
  const first = await cache.load(2);
  assert.equal(await cache.load(2), first);
  assert.equal(saved.size, 0);
  assert.deepEqual(calls, [2, 4]);
  cache.retain([1, 2, 3]);
  await cache.load(4);
  assert.deepEqual(calls, [2, 4, 4]);
  await cache.warm(2, false, () => true);
  assert.deepEqual(images.slice(-2), ['2/0', '2/1']);
});

test('an active prefetch is reused; leaving the chapter prevents stale image requests', async () => {
  const { cache, api, images, calls } = chapterHarness();
  let finish;
  api.getChapterPages = (_, id) => { calls.push(id); return new Promise(resolve => { finish = resolve; }); };
  const warming = cache.warm(4, false, () => true);
  const opening = cache.load(4);
  assert.equal(opening, cache.load(4));
  cache.retain([]);
  finish(docs(4));
  await warming;
  assert.equal((await opening).images.length, 5);
  assert.deepEqual(calls, [4]);
  assert.equal(images.length, 0);
});

test('downloaded chapters warm up locally; offline misses never request a remote directory', async () => {
  const { cache, tasks, images, calls } = chapterHarness(true);
  tasks.set(7, { status: 'completed', dir: '/offline/7', total: 1 });
  await cache.warm(7, true, () => true);
  assert.equal((await cache.load(7)).images[0].localPreview.path, '/offline/7/0.jpg');
  await cache.warm(7, true, () => true);
  assert.deepEqual(images, ['/offline/7/0.jpg']);
  await assert.rejects(cache.load(3), /还没下载/);
  assert.deepEqual(calls, []);
});

test('a failed prefetch can be retried and malformed persisted entries are replaced', async () => {
  const { cache, api, saved } = chapterHarness();
  let calls = 0;
  api.getChapterPages = async () => { if (++calls === 1) throw Error('offline'); return docs(1); };
  saved.set(1, '[{}]');
  saved.set(2, JSON.stringify(docs(2)));
  await cache.warm(1, false, () => true);
  assert.equal((await cache.load(1)).images.length, 5);
  assert.equal((await cache.load(2)).newPages, undefined);
  assert.equal(calls, 2);
});

function loaderHarness() {
  const files = new Map(), downloads = [], decoded = [], operations = [];
  const fileApi = {
    OpenMode: { READ_ONLY: 0, CREATE: 1, WRITE_ONLY: 2, TRUNC: 4 },
    accessSync: () => true, listFile: async () => { operations.push('list'); return Array.from(files.keys()).map(key => key.split('/').at(-1)); },
    open: async (file, mode) => {
      if (!mode && !files.has(file)) throw Error('missing');
      return { fd: file };
    },
    stat: async fd => ({ size: files.get(fd).byteLength, mtime: 1 }),
    read: async (fd, buffer) => { new Uint8Array(buffer).set(new Uint8Array(files.get(fd))); return buffer.byteLength; },
    write: async (fd, buffer) => { files.set(fd, buffer); return buffer.byteLength; },
    close: async () => {}, unlink: async fd => files.delete(fd),
    listFileSync: () => [], unlinkSync: () => {}
  };
  const http = { downloadBinary: async url => {
    downloads.push(url);
    if (url === 'broken') throw Error('broken');
    return new Uint8Array([10, 20, 30]).buffer;
  } };
  const Loader = subject('ImageLoader', {
    fs: fileApi, AppStorage: { get: () => false }, BikaHttpClient: http,
    image: { createImageSource: bytes => ({
      createPixelMap: async () => { decoded.push(bytes); return { bytes }; }, release: async () => {}
    }) }
  });
  Loader.initDiskCache({ cacheDir: '/cache' });
  return { Loader, files, downloads, decoded, operations, http };
}

test('concurrent page, preview and prefetch share a failed primary, successful mirror and disk decode', async () => {
  const { Loader, files, downloads, decoded, operations } = loaderHarness();
  const get = () => Loader.load(['broken','mirror']);
  const [a,b,c] = await Promise.all([get(),get(),get()]);
  assert.equal(a,b);
  assert.equal(a,c);
  assert.equal(await get(),a);
  assert.deepEqual(downloads,['broken','mirror']);
  await Loader.diskQueue;
  assert.equal(files.size, 1);
  Loader.cache.clear();
  const [x,y] = await Promise.all([get(),get()]);
  assert.equal(x,y);
  assert.equal(decoded.length, 2);
  assert.equal(downloads.length, 2);
  assert.deepEqual(operations, ['list']);
});

test('cache eviction maintains a byte budget without scanning on each write', async () => {
  const { Loader, files, operations } = loaderHarness();
  Loader.MAX_DISK_BYTES = 6;
  for (const url of ['1','2','3','4']) await Loader.load([url]);
  await Loader.diskQueue;
  assert.equal(files.size, 2);
  assert.equal(Loader.diskBytes, 6);
  assert.deepEqual(operations, ['list']);
  assert.equal(files.has(Loader.diskPath('4')), true);
});

test('completing an old image request cannot refill a cleared cache', async () => {
  const { Loader, http, files } = loaderHarness();
  let finish;
  http.downloadBinary = () => new Promise(resolve => { finish = resolve; });
  const request = Loader.load(['old']);
  await new Promise(resolve => setImmediate(resolve));
  Loader.clearCache();
  finish(new ArrayBuffer(3));
  await request;
  await Loader.diskQueue;
  assert.equal(Loader.cachedCount(), 0);
  assert.equal(files.size, 0);
});

test('entering a chapter saves the landing and read history in one flush; other settings stay synchronous', () => {
  const Cache = subject('CacheManager', {});
  const cache = new Cache();
  let sync = 0, asyncCount = 0;
  const values = new Map([['chapter_updates_book', JSON.stringify({epsCount: 6, chapters:[{order:3,id:'a'},{order:4,id:'b'}]})]]);
  cache.prefs = {
    putSync: (k,v) => values.set(k,v), getSync: (k,d) => values.get(k) ?? d, getAllSync: () => ({}),
    flushSync: () => sync++, flush: async () => { asyncCount++; }
  };
  cache.saveReaderVisit('book','title',3,'',9,'pages');
  assert.equal(cache.getPageProgress('book',3), 9);
  assert.equal(cache.getReadProgress('book'), 3);
  assert.deepEqual(Array.from(cache.getReadChapters('book')), [3]);
  assert.equal(cache.loadChapterPages('book',3),'pages');
  assert.equal(asyncCount,1);
  assert.equal(sync,0);
  cache.saveSetting('setting','value');
  assert.equal(sync,1);
});
