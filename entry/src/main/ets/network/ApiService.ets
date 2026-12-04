import { BikaHttpClient, BikaHttpResponse } from './BikaHttpClient';
import { BikaRcpClient } from './BikaRcpClient';
import { BikaSigner } from './BikaSigner';
import { ApiRouteManager } from './ApiRouteManager';
import { Context } from '@kit.AbilityKit';
import { CacheManager } from '../common/CacheManager';
import { ComicDetailStore } from '../common/ComicDetailStore';
import { BIKA_API_HOST, BIKA_API_BASE } from '../common/Constants';
import {
  BikaComicDetail,
  BikaComicSummary,
  BikaEpDoc,
  BikaPageDoc,
  BikaPaged,
  BikaSignInData,
  BikaUserProfile,
  BikaKnightUser,
  BikaComment,
  BikaNotification,
  ComicSearchKind,
  toNum
} from '../models/Comic';

/**
 * 哔咔 API 服务层
 * 封装所有 PicACG API 调用
 *
 * 参考 BIKA (github.com/shizq123/BIKA) 的 BikaDataSource.kt：
 * - 每个请求携带 HMAC-SHA256 签名头
 * - 响应统一信封 { code, message, data }
 * - token 失效（401）时用存储的凭据自动重登一次
 */

/** 响应信封 */
interface BikaEnvelope<T> {
  code: number | string;
  message: string;
  data: T;
  /** 业务错误码（HTTP 400 时服务端放在 error 字段，如 1019） */
  error?: string;
}

/** 服务器错误码 → 中文提示 */
const ERROR_MESSAGES: Record<string, string> = {
  '1000': '请求头不合法',
  '1004': '账号或密码错误，请检查后重试',
  '1005': '登录已过期，请重新登录',
  '1007': '数据不存在或已被删除',
  '1008': '该邮箱已被注册',
  '1009': '用户名已被占用',
  '1014': '该漫画暂时无法查看（审核中）',
  '1019': '等级不足或评论权限受限，无法发表评论',
  '1031': '等级不足，无法发表评论'
};

/** 列表页结果 */
export interface ComicsPageResult {
  comics: BikaComicSummary[];
  pages: number;
}

interface SearchCategoryDocument {
  title?: string;
}

export interface UserActivityPage<T> {
  items: T[];
  pages: number;
}

/** 评论分页结果 */
export interface CommentPageResult {
  docs: BikaComment[];
  pages: number;
}

/** 注册请求体 */
interface RegisterBody {
  email: string;
  name: string;
  password: string;
  birthday: string;
  gender: string;
  question1: string;
  question2: string;
  question3: string;
  answer1: string;
  answer2: string;
  answer3: string;
}

export class ApiService {
  private static instance: ApiService | null = null;

  private token: string = '';
  private email: string = '';
  private password: string = '';
  /** 401 自动重登的单飞 Promise（并发 401 只触发一次重登） */
  private reloginPromise: Promise<boolean> | null = null;

  /** 应用 AbilityContext（仅主进程由 EntryAbility 注入；卡片进程为 null） */
  private static appContext: Context | null = null;
  /** 登录态是否已完成「读取凭据 + 首次有效性判定」 */
  private authResolved: boolean = false;
  private authMutationId: number = 0;
  /** 首次登录态判定单飞 Promise */
  private authResolvePromise: Promise<void> | null = null;
  /** 退出登录后的清理钩子（卡片内存态等）。
   *  由 EntryAbility 注册，避免 ApiService → WidgetData 的循环依赖。 */
  private static logoutCleanupHook: (() => void) | null = null;

  /** 使用系统代理（规则模式 VPN：Clash/v2rayN 等开启系统代理后生效） */
  private static useSystemProxyFlag: boolean = false;

  static setUseSystemProxy(on: boolean): void {
    ApiService.useSystemProxyFlag = on;
  }

  static isProxyMode(): boolean {
    return ApiService.useSystemProxyFlag;
  }

  /** 频控熔断截止时间戳：服务端返回 too many request 后进入全局冷却，避免反复重试延长封锁 */
  private static rateLimitUntil: number = 0;
  /** 连续触发频控的档位（0=未触发；每次触发 +1，任一请求成功后清零） */
  private static rateLimitLevel: number = 0;
  /** 频控冷却时长档位表：90s → 5min → 10min → 30min → 60min。
   *  实测哔咔封锁窗口可达 30 分钟以上，且窗口内每次重试都会续期，
   *  因此连续触发时逐档加码，最终等待足够长让窗口自然过期。 */
  private static readonly RATE_LIMIT_COOLDOWN_STEPS: number[] = [
    90 * 1000,
    5 * 60 * 1000,
    10 * 60 * 1000,
    30 * 60 * 1000,
    60 * 60 * 1000
  ];

  /** 当前频控熔断剩余秒数（UI 倒计时用） */
  static getRateLimitRemainSec(): number {
    let remain = Math.ceil((ApiService.rateLimitUntil - Date.now()) / 1000);
    return remain > 0 ? remain : 0;
  }

  /** 上次真正发出 API 请求的时间戳。
   *  实测哔咔对同一出口 IP 按「低频窗口」限流：窗口内第 2 个请求起返回 1023。
   *  sign-in 前据此等待，保证登录请求是窗口内第 1 个请求。 */
  private static lastApiRequestAt: number = 0;
  /** sign-in 冷窗口时长：与上一次 API 请求的最小间隔 */
  private static readonly SIGNIN_COOLDOWN_MS: number = 60 * 1000;

  /** 最近一次请求的传输通道信息（诊断：h3 / h3-fail / ip-x） */
  static lastTransport: string = 'none';


  static getInstance(): ApiService {
    if (!ApiService.instance) {
      ApiService.instance = new ApiService();
    }
    return ApiService.instance;
  }

  static destroyInstance(): void {
    if (ApiService.instance) {
      ApiService.instance = null;
    }
  }

  /**
   * 注入应用 AbilityContext（EntryAbility.onCreate 调用）。
   * 仅用于「同步句柄尚未就绪」时的异步凭据恢复；卡片进程不会走到这里。
   */
  static setAppContext(ctx: Context): void {
    ApiService.appContext = ctx;
    ComicDetailStore.initialize(ctx.filesDir);
  }

  /**
   * 注册退出登录后的清理钩子（当前用于 WidgetData.resetMemo()）。
   * 由 EntryAbility 在启动时注册；logout() 按钩子调用，避免循环 import。
   */
  static registerLogoutCleanup(hook: () => void): void {
    ApiService.logoutCleanupHook = hook;
  }

  /** 写 AppStorage 布尔值：卡片等非 UI 进程没有 AppStorage，异常一律忽略 */
  private static setAppStorageBool(key: string, value: boolean): void {
    try {
      AppStorage.setOrCreate(key, value);
    } catch (err) {
      // 非 UI 进程：AppStorage 不可用，忽略
    }
  }

  private constructor() {
    if (ApiService.appContext === null) {
      // 独立卡片进程只接收调用方注入的安全 Token，不加载密码、不写凭据。
      return;
    }
    // ① 优先走「同步已就绪」的偏好库：EntryAbility.onCreate 已 CacheManager.initSync(context)，
    //    凭据在任何 UI 首帧之前就绪，isLoggedIn 初值不再依赖异步回调（修复冷启动先显示未登录）。
    let ready: CacheManager | null = CacheManager.getInstanceIfReady();
    if (ready !== null) {
      try {
        this.applyCredentials(ready);
      } catch (_err) {
        console.info('[BikaAuth] secure credentials temporarily unavailable');
      }
      return;
    }
    // ② 卡片等非 UI 进程：没有有效 context，绝不调用无参 getInstance()（其全局
    //    getContext() 会抛异常并打印「恢复凭据失败」）。令牌由调用方 syncToken() 显式注入。
    let ctx: Context | null = ApiService.appContext;
    if (ctx === null) {
      console.info('[ApiService] 无应用 context，跳过凭据恢复（卡片/非 UI 进程）');
      return;
    }
    // ③ 兜底：同步句柄尚未就绪（ApiService 早于 initSync 被创建）时保留异步恢复。
    CacheManager.getInstance(ctx).then((cache: CacheManager) => {
      let self: ApiService | null = ApiService.instance;
      if (self === null) {
        return;
      }
      self.applyCredentials(cache);
    }).catch((err: Error) => {
      // 不复用旧措辞「恢复凭据失败」，避免卡片进程日志噪声；后续可由 resolveAuthState() 复检
      console.info('[BikaAuth] 凭据恢复延后: ' + JSON.stringify(err));
    });
  }

  /** 从同步可用的偏好库读入凭据（不打印任何令牌内容） */
  private applyCredentials(cache: CacheManager): void {
    const saved = cache.getAuthCredentials();
    this.token = saved.tokenInvalid ? '' : saved.token;
    this.email = saved.email;
    this.password = saved.password;
  }

  /** 取偏好库：优先同步已就绪的句柄，其次用注入的 AbilityContext 异步打开 */
  private async obtainCache(): Promise<CacheManager | null> {
    let ready: CacheManager | null = CacheManager.getInstanceIfReady();
    if (ready !== null) {
      return ready;
    }
    let ctx: Context | null = ApiService.appContext;
    if (ctx === null) {
      return null;
    }
    try {
      return await CacheManager.getInstance(ctx);
    } catch (err) {
      return null;
    }
  }

  /** 登录态是否已完成首次判定（供 UI 判断能否渲染确定性的未登录态） */
  isAuthResolved(): boolean {
    return this.authResolved;
  }

  /**
   * 首次登录态判定（单飞）。
   *
   * 同步初值已由 EntryAbility.onCreate（CacheManager.initSync + getToken）给出，
   * 这里保留原「异步凭据恢复」路径并做有效性复检：
   *  - 令牌存在且未被服务端标记失效 → 已登录；
   *  - 令牌缺失 / 已被 401、1005 标记失效 → 未登录，并把 isLoggedIn 置回 false；
   *  - IO / 网络异常不改判（异常不等同于令牌失效），保留同步初值。
   * 安全存储暂不可访问时保持未确定，回前台重试，避免误弹登录门。
   */
  async resolveAuthState(): Promise<void> {
    if (this.authResolved) {
      return;
    }
    if (this.authResolvePromise === null) {
      this.authResolvePromise = this.doResolveAuthState();
    }
    try {
      await this.authResolvePromise;
    } finally {
      this.authResolvePromise = null;
    }
  }

  private async doResolveAuthState(): Promise<void> {
    try {
      let cache: CacheManager | null = await this.obtainCache();
      if (cache !== null) {
        // 异步凭据恢复：同步路径已就绪时为幂等复核，同步路径失败时是兜底来源
        this.applyCredentials(cache);
        // 首次有效性判定：令牌存在，且未被服务端判定失效
        let valid: boolean = this.token.length > 0 && !cache.isTokenInvalid();
        if (!valid) {
          this.token = '';
        }
        ApiService.setAppStorageBool('isLoggedIn', valid);
        this.authResolved = true;
      }
    } catch (err) {
      console.info('[BikaAuth] 凭据复检跳过: ' + JSON.stringify(err));
    } finally {
      ApiService.setAppStorageBool('auth_resolved', this.authResolved);
      let logged: boolean = false;
      try {
        logged = AppStorage.get<boolean>('isLoggedIn') === true;
      } catch (err) {
        logged = this.token.length > 0;
      }
      console.info('[BikaAuth] auth resolved, isLoggedIn=' + (logged ? 'true' : 'false'));
    }
  }

  /**
   * 服务端明确拒绝令牌（HTTP 401 / 业务码 1005）且无法自动重登时的收尾：
   * 清空内存令牌、落盘「失效标记」（供下次冷启动同步判定），并把 isLoggedIn 置回 false。
   * 不打印令牌等敏感内容。
   */
  private handleTokenRejected(): void {
    if (this.token.length === 0 && this.authResolved) {
      return;
    }
    this.token = '';
    if (ApiService.appContext === null) {
      // 卡片请求失败只影响本进程，不清除主应用的有效登录态。
      return;
    }
    let cache: CacheManager | null = CacheManager.getInstanceIfReady();
    if (cache !== null) {
      try {
        cache.markTokenInvalid();
      } catch (_err) {
        console.warn('[BikaAuth] rejected-token persistence deferred');
      }
    }
    this.authResolved = true;
    ApiService.setAppStorageBool('isLoggedIn', false);
    ApiService.setAppStorageBool('auth_resolved', true);
    console.info('[BikaAuth] 令牌已失效，登录态置回未登录');
  }

  // ═══════════════ 认证 ═══════════════

  getToken(): string {
    return this.token;
  }

  /**
   * 同步登录令牌到本实例（可覆盖、可传空串清空）。
   *
   * 卡片进程（FormExtensionAbility）里全局 getContext() 不可用，ApiService 构造函数
   * 按「无有效 context 不恢复凭据」处理，this.token 一直为空、所有请求都拿不到数据，
   * 因此卡片侧每次取数前都应调用本方法，把当前账号令牌同步进来。
   *
   * 必须是「同步」而非「仅填空」：旧实现在 token 非空时直接忽略，
   * 结果是退出登录 / 换号后卡片进程一直持有上一账号的令牌。
   * 传空串（未登录）即清空，保证后续请求不会带着旧凭据发出。
   */
  syncToken(token: string): void {
    this.token = token;
  }

  /**
   * 旧方法名，保留作兼容转发。
   * 行为已改为等价于 syncToken：每次调用都覆盖（含传空串清空），不再只填空。
   */
  injectToken(token: string): void {
    this.syncToken(token);
  }

  /** 清空内存中的令牌（退出登录 / 卡片进程发现未登录时调用） */
  clearToken(): void {
    this.token = '';
  }

  isLoggedIn(): boolean {
    return this.token.length > 0;
  }

  /**
   * 登录
   * POST auth/sign-in，body: {"email","password"}（明文，与 BIKA 客户端一致）
   * @returns token
   */
  async signIn(email: string, password: string): Promise<string> {
    const mutation = ++this.authMutationId;
    // 冷窗口等待：保证 sign-in 是哔咔低频窗口内第 1 个请求（否则必撞 1023）
    let wait = ApiService.lastApiRequestAt + ApiService.SIGNIN_COOLDOWN_MS - Date.now();
    if (wait > 0) {
      console.info('[ApiService] sign-in 冷窗口等待 ' + Math.ceil(wait / 1000) + 's');
      await this.sleep(wait);
    }
    let body = JSON.stringify({ email: email, password: password });
    let data = await this.request<BikaSignInData>('auth/sign-in', 'POST', body, false);
    if (!data || !data.token) {
      throw new Error('登录响应异常：未返回 token');
    }
    let cache = await CacheManager.getInstance();
    if (mutation !== this.authMutationId) {
      throw new Error('登录操作已取消');
    }
    cache.saveAuth(email, password, data.token);
    this.token = data.token;
    this.email = email;
    this.password = password;
    this.authResolved = true;
    ApiService.setAppStorageBool('isLoggedIn', true);
    ApiService.setAppStorageBool('auth_resolved', true);
    return this.token;
  }

  /**
   * 退出登录
   */
  async logout(): Promise<void> {
    this.authMutationId++;
    let cache = await CacheManager.getInstance();
    cache.clearAuth();
    this.token = '';
    this.email = '';
    this.password = '';
    // 清空卡片离线降级会读到的历史 / 进度 / 卡片缓存快照，
    // 否则退出登录后桌面仍显示上一账号的作品名、进度、封面与收藏。
    // 只删与账号阅读数据相关的键，其它用户设置保持不变。
    cache.clearWidgetUserData();
    // 主应用进程内缓存的最近阅读内存态（WidgetData.memoReadInfo）也要清掉，
    // 否则登出后卡片仍可能拿到上一账号的作品信息。通过钩子调用，
    // 避免 ApiService → WidgetData 的循环依赖；未注册时静默跳过。
    let cleanup: (() => void) | null = ApiService.logoutCleanupHook;
    if (cleanup !== null) {
      try {
        cleanup();
      } catch (err) {
        console.warn('[ApiService] logout cleanup failed: ' + JSON.stringify(err));
      }
    }
    this.authResolved = true;
    ApiService.setAppStorageBool('isLoggedIn', false);
    ApiService.setAppStorageBool('auth_resolved', true);
  }

  /**
   * 401 时用存储的凭据重登（单飞：并发调用共享同一次重登）
   * @returns 是否重登成功
   */
  private ensureRelogin(): Promise<boolean> {
    if (ApiService.appContext === null) {
      return Promise.resolve(false);
    }
    if (!this.reloginPromise) {
      const mutation = this.authMutationId;
      const email = this.email;
      const password = this.password;
      this.reloginPromise = (async (): Promise<boolean> => {
        try {
          if (email.length === 0 || password.length === 0) {
            return false;
          }
          console.info('[ApiService] token 失效，自动重新登录');
          let body = JSON.stringify({ email: email, password: password });
          let data = await this.request<BikaSignInData>('auth/sign-in', 'POST', body, false);
          if (data && data.token) {
            let cache = await CacheManager.getInstance();
            if (mutation !== this.authMutationId || email !== this.email || password !== this.password) {
              return false;
            }
            try {
              cache.saveAuth(email, password, data.token);
            } catch (_err) {
              // 服务端已登录成功时继续使用内存新令牌；旧安全凭据保留供下次自动重登。
              console.warn('[BikaAuth] renewed-token persistence deferred');
            }
            this.token = data.token;
            return true;
          }
          return false;
        } catch (err) {
          console.error(`[ApiService] 自动重登失败: ${JSON.stringify(err)}`);
          return false;
        } finally {
          this.reloginPromise = null;
        }
      })();
    }
    return this.reloginPromise;
  }

  // ═══════════════ 业务接口 ═══════════════

  /**
   * 获取用户资料
   * GET users/profile → data.user
   */
  async getUserProfile(): Promise<BikaUserProfile> {
    let data = await this.request<Record<string, Object>>('users/profile', 'GET', null, true);
    return data['user'] as BikaUserProfile;
  }

  /**
   * 获取分类列表
   * GET categories → data.categories
   */
  async getCategories(): Promise<string[]> {
    const data = await this.request<Record<string, Object>>('categories', 'GET', null, true);
    const categories = data?.['categories'];
    if (!Array.isArray(categories)) {
      return [];
    }
    const names = (categories as (SearchCategoryDocument | string)[])
      .map((category: SearchCategoryDocument | string): string => {
        const name = typeof category === 'string' ? category : category?.title;
        return typeof name === 'string' ? name.trim() : '';
      });
    return Array.from(new Set<string>(names.filter((name: string): boolean => name.length > 0)));
  }

  // ═══════════════ 服务端结构兜底 ═══════════════
  // 服务端偶发缺字段（历史上频道整列空白同源）：data 缺失、字段缺失或类型不符时
  // 一律返回空列表，绝不抛 TypeError 让调用方 catch 后渲染空白。

  /** 安全取数组字段：data 缺失、字段缺失或不是数组时返回空数组 */
  private static pickArray(data: Record<string, Object> | null | undefined, key: string): BikaComicSummary[] {
    if (data === undefined || data === null) {
      return [];
    }
    let v = data[key];
    if (v === undefined || v === null) {
      return [];
    }
    if (!Array.isArray(v)) {
      return [];
    }
    return v as BikaComicSummary[];
  }

  /** 安全解析 data.comics 分页对象（docs/pages），结构异常时返回空页 */
  private static pickPage(data: Record<string, Object> | null | undefined): ComicsPageResult {
    if (data === undefined || data === null) {
      return { comics: [], pages: 1 };
    }
    let v = data['comics'];
    if (v === undefined || v === null) {
      return { comics: [], pages: 1 };
    }
    let paged = v as BikaPaged<BikaComicSummary>;
    let docs = paged.docs;
    if (docs === undefined || docs === null || !Array.isArray(docs)) {
      docs = [];
    }
    return { comics: docs, pages: toNum(paged.pages) };
  }

  /**
   * 详情页相关推荐（BIKA getRecommendations）
   * GET comics/{id}/recommendation → data.comics[]
   */
  async getRecommendationsFor(comicId: string): Promise<BikaComicSummary[]> {
    let data = await this.request<Record<string, Object>>('comics/' + comicId + '/recommendation', 'GET', null, true);
    return ApiService.pickArray(data, 'comics');
  }

  /**
   * 骑士榜（BIKA getKnightLeaderboard）
   * GET comics/knight-leaderboard → data.users[]
   */
  async getKnightLeaderboard(): Promise<BikaKnightUser[]> {
    let data = await this.request<Record<string, Object>>('comics/knight-leaderboard', 'GET', null, true);
    let users = data['users'] as BikaKnightUser[];
    return users || [];
  }

  /**
   * 漫画评论（BIKA getComments）
   * GET comics/{id}/comments?page= → data.comments{docs,pages}
   */
  async getComicComments(comicId: string, page: number): Promise<CommentPageResult> {
    const data = await this.request<Record<string, Object>>(
      'comics/' + comicId + '/comments?page=' + page, 'GET', null, true);
    return ApiService.pickCommentPage(data);
  }

  private static pickCommentPage(data: Record<string, Object>): CommentPageResult {
    const result = ApiService.pickUserActivity<BikaComment>(data, 'comments');
    return { docs: result.items, pages: Math.max(1, result.pages) };
  }

  /**
   * 注册新账号
   * POST auth/register，body: email/name/password/birthday/gender/question1-3/answer1-3
   */
  async register(email: string, password: string, name: string, birthday: string, gender: string,
    questions: string[], answers: string[]): Promise<void> {
    let bodyObj: RegisterBody = {
      email: email,
      name: name,
      password: password,
      birthday: birthday,
      gender: gender,
      question1: questions[0],
      question2: questions[1],
      question3: questions[2],
      answer1: answers[0],
      answer2: answers[1],
      answer3: answers[2]
    };
    await this.request<Record<string, Object>>('auth/register', 'POST', JSON.stringify(bodyObj), false);
  }

  /**
   * 修改密码
   * PUT users/password，body: {old_password, password}
   */
  async changePassword(oldPassword: string, newPassword: string): Promise<void> {
    await this.request<Record<string, Object>>(
      'users/password', 'PUT', JSON.stringify({ old_password: oldPassword, password: newPassword }), true);
  }

  /**
   * 更新个人签名（仅 slogan，与 bika 一致）
   * PUT users/profile
   */
  async updateProfile(slogan: string): Promise<void> {
    await this.request<Record<string, Object>>(
      'users/profile', 'PUT', JSON.stringify({ slogan: slogan }), true);
  }

  /** 更新头像，提交裁切后的 JPEG Data URL。 */
  async updateAvatar(avatar: string): Promise<void> {
    await this.request<Record<string, Object>>(
      'users/avatar', 'PUT', JSON.stringify({ avatar: avatar }), true);
  }

  /**
   * 签到（BIKA punchIn）
   * POST users/punch-in
   */
  async punchIn(): Promise<void> {
    // 签到接口无请求体（BIKA punchIn 同款）
    await this.request<Record<string, Object>>('users/punch-in', 'POST', null, true);
  }

  /**
   * 搜索关键词推荐（BIKA getKeywords）
   * GET keywords → data.keywords[]
   */
  async getKeywords(): Promise<string[]> {
    let data = await this.request<Record<string, Object>>('keywords', 'GET', null, true);
    if (data === null || data === undefined || !Array.isArray(data['keywords'])) {
      return [];
    }
    const keywords = data['keywords'] as string[];
    return Array.from(new Set<string>(keywords.filter((value: string): boolean => typeof value === 'string')
      .map((value: string): string => value.trim()).filter((value: string): boolean => value.length > 0)));
  }

  /**
   * 高级搜索（BIKA advancedSearch）
   * POST comics/advanced-search?page=，body: {"keyword","sort","categories":[]}
   */
  async advancedSearch(keyword: string, sort: string, page: number, categories: string[] = []): Promise<ComicsPageResult> {
    let body = JSON.stringify({ keyword: keyword, sort: sort, categories: categories });
    let data = await this.request<Record<string, Object>>(
      'comics/advanced-search?page=' + page, 'POST', body, true);
    return ApiService.pickPage(data);
  }

  /** 作者入口与手动输入共用高级搜索，标签和分类使用各自筛选。 */
  async searchComics(keyword: string, sort: string, page: number, kind: ComicSearchKind = 'keyword'): Promise<ComicsPageResult> {
    const value = keyword.trim();
    if (value.length === 0) {
      return { comics: [], pages: 0 };
    }
    if (kind === 'keyword' || kind === 'author') {
      // 参考客户端的作者点击也走 advancedSearch；a=作者名 对部分作者无法得到可展示结果。
      return this.advancedSearch(value, sort, page);
    }
    if (kind === 'category') {
      return this.getComics(value, sort, page);
    }
    const filter = kind === 'translator' ? 'ct' : kind === 'creator' ? 'ca' : 't';
    const data = await this.request<Record<string, Object>>(
      'comics?page=' + page + '&s=' + encodeURIComponent(sort) + '&' + filter + '=' + encodeURIComponent(value),
      'GET', null, true);
    return ApiService.pickPage(data);
  }

  /**
   * 我的收藏（BIKA getFavouriteComics）
   * GET users/favourite?page=&s= → data.comics.paged
   */
  async getFavourites(sort: string, page: number): Promise<ComicsPageResult> {
    let data = await this.request<Record<string, Object>>(
      'users/favourite?page=' + page + '&s=' + encodeURIComponent(sort), 'GET', null, true);
    return ApiService.pickPage(data);
  }

  /**
   * 通知列表（BIKA getNotifications）
   * GET users/notifications?page= → data.notifications
   */
  async getNotifications(page: number): Promise<UserActivityPage<BikaNotification>> {
    const data = await this.request<Record<string, Object>>(
      'users/notifications?page=' + page, 'GET', null, true);
    return ApiService.pickUserActivity<BikaNotification>(data, 'notifications');
  }

  /**
   * 我的评论
   * GET users/my-comments?page= → data.comments
   */
  async getMyComments(page: number): Promise<UserActivityPage<BikaComment>> {
    const data = await this.request<Record<string, Object>>(
      'users/my-comments?page=' + page, 'GET', null, true);
    return ApiService.pickUserActivity<BikaComment>(data, 'comments');
  }

  private static pickUserActivity<T>(data: Record<string, Object>, field: string): UserActivityPage<T> {
    const result = data?.[field] as BikaPaged<T> | undefined;
    const docs = result?.docs;
    return { items: docs !== undefined && Array.isArray(docs) ? docs : [], pages: toNum(result?.pages) };
  }

  /**
   * 评论点赞 / 取消点赞
   * POST comments/{id}/like
   */
  async toggleCommentLike(commentId: string): Promise<boolean | undefined> {
    const data = await this.request<Record<string, Object>>(
      'comments/' + encodeURIComponent(commentId) + '/like', 'POST', JSON.stringify({}), true);
    const action = data?.['action'];
    return action === 'like' ? true : action === 'unlike' ? false : undefined;
  }

  async reportComment(commentId: string): Promise<void> {
    await this.request<Record<string, Object>>(
      'comments/' + encodeURIComponent(commentId) + '/report', 'POST', null, true);
  }

  /** 返回子回复与分页信息。 */
  async getCommentChildren(commentId: string, page: number): Promise<CommentPageResult> {
    const data = await this.request<Record<string, Object>>(
      'comments/' + encodeURIComponent(commentId) + '/childrens?page=' + page, 'GET', null, true);
    return ApiService.pickCommentPage(data);
  }

  /**
   * 发表漫画评论
   * POST comics/{id}/comments，body: {"content": "..."}
   */
  async postComicComment(comicId: string, content: string): Promise<void> {
    await this.request<Record<string, Object>>(
      'comics/' + comicId + '/comments', 'POST', JSON.stringify({ content: content }), true);
  }

  /**
   * 回复某条评论
   * POST comments/{commentId}，body: {"content": "..."}
   */
  async replyToComment(commentId: string, content: string): Promise<void> {
    await this.request<Record<string, Object>>(
      'comments/' + commentId, 'POST', JSON.stringify({ content: content }), true);
  }

  /**
   * 排行榜（BIKA getLeaderboard）
   * GET comics/leaderboard?tt=H24|D7|D30&ct=VC → data.comics[]
   */
  async getLeaderboard(tt: string): Promise<BikaComicSummary[]> {
    let data = await this.request<Record<string, Object>>(
      'comics/leaderboard?tt=' + tt + '&ct=VC', 'GET', null, true);
    return ApiService.pickArray(data, 'comics');
  }

  /**
   * 随机本子（BIKA getRandomComics）
   * GET comics/random → data.comics[]
   */
  async getRandomComics(): Promise<BikaComicSummary[]> {
    let data = await this.request<Record<string, Object>>('comics/random', 'GET', null, true);
    return ApiService.pickArray(data, 'comics');
  }

  /**
   * 首页「推荐」分区（BIKA ToCollections）
   * GET collections → 第一个合集的 comics[]
   */
  async getCollections(): Promise<BikaComicSummary[]> {
    let data = await this.request<Record<string, Object>>('collections', 'GET', null, true);
    if (data === undefined || data === null) {
      return [];
    }
    let list = data['collections'];
    if (list === undefined || list === null || !Array.isArray(list)) {
      return [];
    }
    let rows = list as Record<string, Object>[];
    if (rows.length === 0) {
      return [];
    }
    let first = rows[0];
    if (first === undefined || first === null) {
      return [];
    }
    let comics = first['comics'];
    if (comics === undefined || comics === null || !Array.isArray(comics)) {
      return [];
    }
    return comics as BikaComicSummary[];
  }

  /**
   * 分页获取分类下的漫画列表
   * GET comics?page=&c=&s=
   * @param category 分类名（空串表示全部）
   * @param sort 排序：dd最新/da最旧/ld最多爱心/vd最多观看
   */
  async getComics(category: string, sort: string, page: number): Promise<ComicsPageResult> {
    let query = `page=${page}&s=${encodeURIComponent(sort)}`;
    if (category && category.length > 0) {
      query += `&c=${encodeURIComponent(category)}`;
    }
    // 分页对象在 data.comics 下（与 advancedSearch 同构）
    console.info('[ApiService][getComics] ' + query);
    let data = await this.request<Record<string, Object>>(`comics?${query}`, 'GET', null, true);
    return ApiService.pickPage(data);
  }

  /**
   * 获取漫画详情
   * GET comics/{id}
   */
  async getComicDetail(comicId: string): Promise<BikaComicDetail> {
    let data = await this.request<Record<string, Object>>(`comics/${comicId}`, 'GET', null, true);
    const detail = data ? data['comic'] as BikaComicDetail : undefined;
    if (!detail || detail._id !== comicId || typeof detail.title !== 'string' || !detail.title.trim()) {
      throw new Error('作品详情返回内容异常，请稍后重试');
    }
    ComicDetailStore.saveDetail(comicId, detail);
    return detail;
  }

  /**
   * 获取全部章节列表（自动翻页）
   * GET comics/{id}/eps?page=
   */
  async getAllEps(comicId: string): Promise<BikaEpDoc[]> {
    let all: BikaEpDoc[] = [];
    let page = 1;
    let pages = 1;
    do {
      let data = await this.request<Record<string, Object>>(
        `comics/${comicId}/eps?page=${page}`, 'GET', null, true);
      let eps = data ? data['eps'] as BikaPaged<BikaEpDoc> : undefined;
      if (!eps || !Array.isArray(eps.docs) || !Number.isInteger(Number(eps.pages)) || Number(eps.pages) < 0) {
        throw new Error('章节目录返回内容异常，请稍后重试');
      }
      if (eps.docs.some((doc: BikaEpDoc): boolean => !doc || typeof doc._id !== 'string' || !doc._id
        || !Number.isInteger(Number(doc.order)) || Number(doc.order) <= 0)) {
        throw new Error('章节目录返回内容异常，请稍后重试');
      }
      all = all.concat(eps.docs);
      pages = Number(eps.pages);
      page++;
    } while (page <= pages);
    ComicDetailStore.saveChapters(comicId, all);
    return all;
  }

  /**
   * 切换点赞状态（BIKA toggleComicLike）
   * POST comics/{id}/like
   */
  async toggleLike(comicId: string): Promise<void> {
    await this.request<Record<string, Object>>(
      'comics/' + comicId + '/like', 'POST', JSON.stringify({}), true);
  }

  /**
   * 切换收藏状态
   * POST comics/{id}/favourite，body: {"action":"favourite"|"un_favourite"}
   */
  async toggleFavourite(comicId: string, isFavourited: boolean): Promise<void> {
    let action = isFavourited ? 'un_favourite' : 'favourite';
    await this.request<Record<string, Object>>(
      `comics/${comicId}/favourite`, 'POST', JSON.stringify({ action: action }), true);
  }

  /**
   * 获取某章全部图片（自动翻页）
   * GET comics/{id}/order/{order}/pages?page=
   * @param order 1 起始的话数
   */
  async getChapterPages(comicId: string, order: number): Promise<BikaPageDoc[]> {
    let all: BikaPageDoc[] = [];
    let page = 1;
    let pages = 1;
    do {
      let data = await this.request<Record<string, Object>>(
        `comics/${comicId}/order/${order}/pages?page=${page}`, 'GET', null, true);
      let pagesData = data['pages'] as BikaPaged<BikaPageDoc>;
      if (pagesData && pagesData.docs) {
        all = all.concat(pagesData.docs);
        pages = toNum(pagesData.pages);
      } else {
        break;
      }
      page++;
    } while (page <= pages);
    return all;
  }

  // ═══════════════ 核心请求 ═══════════════

  /**
   * 发起带签名的 API 请求并解信封：
   * - 签名头与 BIKA BikaSignatureAuth 逐字段一致（Host 头指回真实域名）
   * - 一次请求内按 IP 池顺序逐个直连尝试
   * - 连接失败整体重试一次
   * - 401 时 TokenAuthenticator 语义：重登一次并重放请求（sign-in 自身不重登）
   * @param path 请求路径（GET 需含查询串）
   * @param method GET | POST | PUT
   * @param body JSON 字符串或 null
   * @param allowRelogin 401 时是否自动重登重试（sign-in 本身禁止）
   */
  private async request<T>(
    path: string,
    method: string,
    body: string | null,
    allowRelogin: boolean
  ): Promise<T> {
    const authMutation = this.authMutationId;
    // 默认直连池立即可用；init 引导后台异步刷新（非阻塞）
    ApiRouteManager.getInstance().ensureInitialized();

    // 频控熔断：冷却期内不再发请求，避免反复重试延长服务端封锁
    if (ApiService.rateLimitUntil > Date.now()) {
      let remain = ApiService.getRateLimitRemainSec();
      let unit = remain >= 60 ? Math.ceil(remain / 60) + ' 分钟' : remain + ' 秒';
      throw new Error('服务器请求过于频繁，请等约 ' + unit + ' 后再试（开关飞行模式更换 IP 可立即恢复）');
    }

    let lastErr: Error | null = null;
    for (let attempt = 0; attempt < 2; attempt++) {
      const requestToken = this.token;
      // 记录真实发请求时间（sign-in 冷窗口依据）
      ApiService.lastApiRequestAt = Date.now();
      let headers = await BikaSigner.buildHeaders(path, method, requestToken);
      if (allowRelogin && authMutation !== this.authMutationId) {
        throw new Error('登录状态已变化，请重试');
      }
      // 只记录方法与路径，便于定位请求；time / nonce / signature 属签名敏感信息，禁止打印
      console.debug('[ApiService] ' + method + ' ' + path);

      let resp: BikaHttpResponse | null = null;
      let candidates = ApiRouteManager.getInstance().getCandidates();

      // ── 系统代理通道：域名直发，由系统代理按域名分流（规则模式 VPN） ──
      if (ApiService.useSystemProxyFlag) {
        try {
          let r = await BikaHttpClient.requestViaSystemProxy(BIKA_API_BASE + '/' + path, method, headers, body || '');
          resp = { responseCode: r.responseCode, body: r.body };
          ApiService.lastTransport = 'proxy';
        } catch (err) {
          lastErr = err as Error;
          ApiService.lastTransport = 'proxy-fail(' + lastErr.message + ')';
          console.warn('[ApiService] 系统代理通道失败: ' + lastErr.message + '，回退直连');
        }
      }

      // ── 首选通道：rcp（域名 URL + 静态 DNS 映射直连 IP + 独立 TLS 栈，
      //     与 BIKA okhttp 完全同构：SNI/Host/证书校验全自动） ──
      if (resp === null && !ApiService.useSystemProxyFlag) {
        try {
          let r = await BikaRcpClient.request(BIKA_API_BASE + '/' + path, method, headers, body || '');
          resp = { responseCode: r.responseCode, body: r.body };
          ApiService.lastTransport = 'rcp';
        } catch (err) {
          lastErr = err as Error;
          ApiService.lastTransport = 'rcp-fail(' + lastErr.message + ')';
          console.warn('[ApiService] rcp 通道失败: ' + lastErr.message + '，回退 http 模块直连');
        }
      }

      // ── 回退通道：IP 直连 + 真实域名 SNI + Host 头 + HTTP/2 ──
      if (resp === null) {
        // 直连 IP 时必须携带真实域名 Host（BIKA okhttp URL=域名时的同款效果）
        headers['Host'] = BIKA_API_HOST;
        for (let ip of candidates) {
          let url = 'https://' + ip + '/' + path;
          try {
            if (method === 'GET') {
              resp = await BikaHttpClient.get(url, headers, 1, BIKA_API_HOST);
            } else if (method === 'PUT') {
              resp = await BikaHttpClient.put(url, body || '', headers, 1, BIKA_API_HOST);
            } else {
              resp = await BikaHttpClient.post(url, body || '', headers, 1, BIKA_API_HOST);
            }
            ApiService.lastTransport = 'ip-' + ip;
            break;
          } catch (err) {
            lastErr = err as Error;
            ApiService.lastTransport = 'ip-fail(' + ip + ':' + lastErr.message + ')';
            console.warn('[ApiService] 直连 ' + ip + ' 失败: ' + lastErr.message + '，尝试下一个');
          }
        }
      }
      if (resp === null) {
        // 候选池全部失败，才允许触发一次「最后手段」的明文引导
        ApiRouteManager.getInstance().notifyCandidatesExhausted();
        // 双通道均失败：整体重试一次
        continue;
      }

      // HTTP 401：TokenAuthenticator 语义 —— 重登一次并重放（sign-in 自身不重登）
      if (allowRelogin && authMutation !== this.authMutationId) {
        throw new Error('登录状态已变化，请重试');
      }
      if (resp.responseCode === 401 && allowRelogin) {
        if (attempt === 0) {
          if (requestToken !== this.token && this.token.length > 0) {
            continue;
          }
          const ok = await this.ensureRelogin();
          if (authMutation !== this.authMutationId) {
            throw new Error('登录状态已变化，请重试');
          }
          if (ok) {
            continue;
          }
        }
        // 服务端明确拒绝且无法自动重登：令牌失效，登录态置回未登录并落盘失效标记
        this.handleTokenRejected();
        throw new Error(ERROR_MESSAGES['1005']);
      }

      if (resp.body.length === 0) {
        throw new Error('服务端无响应 (HTTP ' + resp.responseCode + ')');
      }

      let envelope: BikaEnvelope<T>;
      try {
        envelope = JSON.parse(resp.body) as BikaEnvelope<T>;
      } catch {
        console.error('[ApiService] 响应解析失败 path=' + path + ' HTTP=' + resp.responseCode + ' body=' + resp.body.substring(0, 200));
        throw new Error('服务端响应解析失败 (HTTP ' + resp.responseCode + ')');
      }

      // 代理/错误页可能返回合法 JSON，但并不是哔咔信封；不能把无效状态码显示成 NaN。
      if (!envelope || Array.isArray(envelope) || (typeof envelope.code !== 'number' && typeof envelope.code !== 'string')
        || String(envelope.code).trim().length === 0 || !Number.isFinite(Number(envelope.code))) {
        throw new Error('服务器返回内容异常，请检查网络后重试 (HTTP ' + resp.responseCode + ')');
      }
      let code = Number(envelope.code);
      if ((code === 401 || code === 1005) && allowRelogin) {
        if (attempt === 0) {
          if (requestToken !== this.token && this.token.length > 0) {
            continue;
          }
          const ok = await this.ensureRelogin();
          if (authMutation !== this.authMutationId) {
            throw new Error('登录状态已变化，请重试');
          }
          if (ok) {
            continue;
          }
        }
        this.handleTokenRejected();
        throw new Error(ERROR_MESSAGES['1005']);
      }
      if (code !== 200) {
        let msg = envelope.message || '';
        if (msg.toLowerCase().indexOf('too many') >= 0) {
          // 服务端限流：进入全局熔断，档位逐次递增（窗口内重试只会续期封锁）
          ApiService.rateLimitLevel++;
          if (path.indexOf('auth/sign-in') >= 0 && ApiService.rateLimitLevel < 2) {
            // 登录接口频控更严（防爆破），直接跳到 10 分钟档，避免连点续期
            ApiService.rateLimitLevel = 2;
          }
          let stepIdx = Math.min(ApiService.rateLimitLevel - 1, ApiService.RATE_LIMIT_COOLDOWN_STEPS.length - 1);
          let cooldown = ApiService.RATE_LIMIT_COOLDOWN_STEPS[stepIdx];
          ApiService.rateLimitUntil = Date.now() + cooldown;
          console.warn('[ApiService] 触发频控熔断 档位=' + ApiService.rateLimitLevel +
            ' 冷却=' + (cooldown / 60000) + 'min path=' + path + ' message=' + msg);
          throw new Error('服务器请求过于频繁，请等约 ' + Math.round(cooldown / 60000) +
            ' 分钟后再试（开关飞行模式更换 IP 可立即恢复）[' + ApiService.lastTransport + ']');
        }
        console.error('[ApiService] 请求失败 path=' + path + ' code=' + envelope.code + ' message=' + envelope.message);
        let key = String(envelope.code);
        let friendly = ERROR_MESSAGES[key];
        if (!friendly && envelope.error && envelope.error.length > 0) {
          friendly = ERROR_MESSAGES[String(envelope.error)];
        }
        if (friendly) {
          throw new Error(friendly);
        }
        throw new Error(envelope.message || ('请求失败 (' + code + ')'));
      }

      // 请求成功：清零频控退避档位
      ApiService.rateLimitLevel = 0;
      return envelope.data;
    }

    // 所有 IP 均不可达：家庭宽带直连 IP 即可访问；开 VPN 反而会因机房 IP 被哔咔拉黑而失败
    throw lastErr !== null
      ? new Error('无法连接哔咔服务器：请先关闭手机上的 VPN/加速器（含全局模式），用家庭宽带或手机流量直连后重试 [' + ApiService.lastTransport + ']')
      : new Error('网络连接失败，请检查网络后重试 [' + ApiService.lastTransport + ']');
  }

  private sleep(ms: number): Promise<void> {
    return new Promise<void>(resolve => setTimeout(resolve, ms));
  }
}
