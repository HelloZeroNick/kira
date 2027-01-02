/*
 * 挖孔安全区通道，对应 Dart 的 lib/utils/cutout_safe_area.dart。
 *
 * flutter_ohos 计算 viewPadding 时只读 TYPE_SYSTEM 避让区，不读 TYPE_CUTOUT，
 * 挖孔在 Flutter 侧完全不可见（横屏时左右恒为 0）。本通道单独读取挖孔避让区，
 * 并在旋转、折展、窗口尺寸变化后重新推送，由 Dart 并入根 MediaQuery。
 * 原生侧统一做 160ms 收敛防抖：仅挖孔/窗口尺寸/窗口状态变化（含窗口重试
 * 晚到的挖孔变化）才递增 generation，供阅读页刷新安全区快照；纯
 * TYPE_SYSTEM 变化（如工具栏显隐切换状态栏）只更新四边挖孔值，不动 generation。
 *
 * 只上报「系统避让带没盖住」的那部分挖孔，避免角落挖孔与状态栏重复让位。
 * 避让区始终如实上报：铺不铺由页面自己决定（与 Android 的 displayCutout
 * 语义一致——inset 照常上报，是否画进挖孔区是页面的事）。
 */
import {
  AbilityAware,
  AbilityPluginBinding,
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { window } from '@kit.ArkUI';
import Log from '@ohos/flutter_ohos/src/main/ets/util/Log';

const TAG = 'KiraCutoutChannel';
const CHANNEL = 'io.github.caolib.kira/cutout';
/** 旋转/折展时避让区与引擎 metrics 分帧到达，静默该时长后再收敛重读（ms）。 */
const CONVERGE_DELAY_MS = 160;
/** 窗口未就绪时的退避重试（次数 / 间隔 ms）。 */
const MAX_WINDOW_RETRY = 5;
const WINDOW_RETRY_DELAY_MS = 200;

export default class KiraCutoutChannel implements FlutterPlugin, AbilityAware {
  private channel: MethodChannel | null = null;
  private context: common.UIAbilityContext | null = null;
  private win: window.Window | null = null;
  private attaching: boolean = false;
  private listening: boolean = false;
  private lastSignature: string = '';
  private convergeTimer: number = -1;
  private convergePending: boolean = false;
  private generation: number = 0;
  private retryTimer: number = -1;
  private retryCount: number = 0;

  getUniqueClassName(): string {
    return 'KiraCutoutChannel';
  }

  onAttachedToAbility(binding: AbilityPluginBinding): void {
    // 插件类里 getContext() 不保证拿得到 UIAbilityContext，这里显式注入。
    this.context = binding.getAbility().context as common.UIAbilityContext;
  }

  onDetachedFromAbility(): void {
    this.context = null;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL);
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    this.stopListening();
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.win = null;
  }

  async onMethodCall(call: MethodCall, result: MethodResult): Promise<void> {
    switch (call.method) {
      case 'refresh':
        await this.refresh(result);
        break;
      default:
        result.notImplemented();
        break;
    }
  }

  /** 重新读取一次挖孔避让区并立即回给 Dart（同时推给已注册的监听方并递增代次）。 */
  private async refresh(result: MethodResult): Promise<void> {
    const insets = await this.readAndEmit(false);
    result.success(insets);
  }

  private async readAndEmit(fromRetry: boolean): Promise<Record<string, number>> {
    const w = await this.ensureWindow();
    if (w == null) {
      // 窗口尚未创建（首帧前的调用）：退避重试几次，别把避让区永久留在 0。
      this.scheduleWindowRetry();
      return fromRetry ? this.computeInsets() : this.emit(false);
    }
    this.retryCount = 0;
    this.startListening(w);
    // 首拉立即下发并递增代次；退避重试仅在晚到的挖孔签名变化时递增代次。
    return this.emit(!fromRetry, fromRetry);
  }

  private scheduleWindowRetry(): void {
    if (this.retryTimer >= 0 || this.retryCount >= MAX_WINDOW_RETRY) {
      return;
    }
    this.retryCount += 1;
    this.retryTimer = setTimeout(() => {
      this.retryTimer = -1;
      this.readAndEmit(true).catch((error: BusinessError) => {
        Log.w(TAG, `retry read failed: ${error.code} ${error.message}`);
      });
    }, WINDOW_RETRY_DELAY_MS);
  }

  private async ensureWindow(): Promise<window.Window | null> {
    if (this.win != null) {
      return this.win;
    }
    if (this.attaching) {
      return null;
    }
    this.attaching = true;
    try {
      const ctx = this.context;
      this.win = ctx != null
        ? await window.getLastWindow(ctx)
        : await window.getLastWindow(getContext() as common.UIAbilityContext);
      return this.win;
    } catch (error) {
      const e = error as BusinessError;
      Log.w(TAG, `getLastWindow failed: ${e.code} ${e.message}`);
      return null;
    } finally {
      this.attaching = false;
    }
  }

  private startListening(w: window.Window): void {
    if (this.listening) {
      return;
    }
    this.listening = true;
    try {
      w.on('avoidAreaChange', this.onAvoidAreaChange);
      w.on('windowSizeChange', this.onWindowSizeChange);
      // 旋转会触发窗口状态变化，部分机型此时不为 TYPE_CUTOUT 单独推
      // avoidAreaChange，这里补一个重读触发源。
      w.on('windowStatusChange', this.onWindowStatusChange);
    } catch (error) {
      // 半装状态会让下一次注册撞上重复监听，整组回滚后等下轮重试。
      const e = error as BusinessError;
      Log.w(TAG, `listen failed: ${e.code} ${e.message}`);
      this.detachListeners(w);
      this.listening = false;
    }
  }

  private detachListeners(w: window.Window): void {
    try {
      w.off('avoidAreaChange', this.onAvoidAreaChange);
      w.off('windowSizeChange', this.onWindowSizeChange);
      w.off('windowStatusChange', this.onWindowStatusChange);
    } catch (error) {
      const e = error as BusinessError;
      Log.w(TAG, `detach listeners failed: ${e.code} ${e.message}`);
    }
  }

  private stopListening(): void {
    if (this.convergeTimer >= 0) {
      clearTimeout(this.convergeTimer);
      this.convergeTimer = -1;
    }
    this.convergePending = false;
    if (this.retryTimer >= 0) {
      clearTimeout(this.retryTimer);
      this.retryTimer = -1;
    }
    const w = this.win;
    if (!this.listening || w == null) {
      return;
    }
    this.listening = false;
    this.detachListeners(w);
  }

  private onAvoidAreaChange = (data: window.AvoidAreaOptions): void => {
    this.scheduleConverge(data.type === window.AvoidAreaType.TYPE_CUTOUT);
  };

  private onWindowSizeChange = (): void => {
    this.scheduleConverge(true);
  };

  private onWindowStatusChange = (): void => {
    this.scheduleConverge(true);
  };

  private scheduleConverge(forceGeneration: boolean): void {
    if (forceGeneration) {
      this.convergePending = true;
    }
    // 同尺寸工具栏显隐只触发 TYPE_SYSTEM：仍重读四边挖孔（去重带可能变），
    // 但不递增 generation，避免阅读页把工具栏 inset 误写进正文快照。
    if (this.convergeTimer >= 0) {
      clearTimeout(this.convergeTimer);
    }
    this.convergeTimer = setTimeout(() => {
      this.convergeTimer = -1;
      const bumpGeneration = this.convergePending;
      this.convergePending = false;
      this.emit(bumpGeneration);
    }, CONVERGE_DELAY_MS);
  }

  /** 计算并推送当前挖孔避让区与收敛代次；无变化且不强制代次时不重复下发。 */
  private emit(bumpGeneration: boolean = false,
    bumpOnSignatureChange: boolean = false): Record<string, number> {
    const insets = this.computeInsets();
    const signature = `${insets['left']}|${insets['top']}|${insets['right']}|${insets['bottom']}`;
    const signatureChanged = signature !== this.lastSignature;
    if (!signatureChanged && !bumpGeneration) {
      return insets;
    }
    this.lastSignature = signature;
    if (bumpGeneration || (bumpOnSignatureChange && signatureChanged)) {
      this.generation += 1;
    }
    const payload: Record<string, number> = {
      'left': insets['left'],
      'top': insets['top'],
      'right': insets['right'],
      'bottom': insets['bottom'],
      'generation': this.generation,
    };
    this.channel?.invokeMethod('onCutoutInsets', payload, {
      success: (): void => {},
      error: (code: string, message: string): void => {
        Log.w(TAG, `push cutout insets failed: ${code} ${message}`);
      },
      notImplemented: (): void => {},
    });
    return insets;
  }

  /**
   * 挖孔避让区（物理像素）。先算出系统避让带作为「已经让过位」的区域，
   * 挖孔矩形整段落在任一带内时不计该边，避免角落挖孔额外挤出侧边距。
   */
  private computeInsets(): Record<string, number> {
    const zero: Record<string, number> = { 'left': 0, 'top': 0, 'right': 0, 'bottom': 0 };
    const w = this.win;
    if (w == null) {
      return zero;
    }
    let sys: window.AvoidArea | null = null;
    let cut: window.AvoidArea | null = null;
    let winWidth = 0;
    let winHeight = 0;
    try {
      sys = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      cut = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
      const rect = w.getWindowProperties().windowRect;
      winWidth = rect.width;
      winHeight = rect.height;
    } catch (error) {
      const e = error as BusinessError;
      Log.w(TAG, `read avoid area failed: ${e.code} ${e.message}`);
      return zero;
    }
    if (cut == null) {
      return zero;
    }
    const sysLeft = sys != null ? KiraCutoutChannel.leadingInset(sys.leftRect, true) : 0;
    const sysTop = sys != null ? KiraCutoutChannel.leadingInset(sys.topRect, false) : 0;
    const sysRight = sys != null
      ? KiraCutoutChannel.trailingInset(sys.rightRect, winWidth, true) : 0;
    const sysBottom = sys != null
      ? KiraCutoutChannel.trailingInset(sys.bottomRect, winHeight, false) : 0;

    let left = 0;
    let top = 0;
    let right = 0;
    let bottom = 0;
    if (cut.topRect.height > 0 &&
      !KiraCutoutChannel.insideSideBands(cut.topRect, winWidth, sysLeft, sysRight)) {
      top = KiraCutoutChannel.leadingInset(cut.topRect, false);
    }
    if (cut.leftRect.width > 0 &&
      !KiraCutoutChannel.insideVerticalBands(cut.leftRect, winHeight, sysTop, sysBottom)) {
      left = KiraCutoutChannel.leadingInset(cut.leftRect, true);
    }
    if (cut.rightRect.width > 0 &&
      !KiraCutoutChannel.insideVerticalBands(cut.rightRect, winHeight, sysTop, sysBottom)) {
      right = KiraCutoutChannel.trailingInset(cut.rightRect, winWidth, true);
    }
    if (cut.bottomRect.height > 0 &&
      !KiraCutoutChannel.insideSideBands(cut.bottomRect, winWidth, sysLeft, sysRight)) {
      bottom = KiraCutoutChannel.trailingInset(cut.bottomRect, winHeight, false);
    }
    const insets: Record<string, number> = {
      'left': left,
      'top': top,
      'right': right,
      'bottom': bottom,
    };
    return insets;
  }

  /** 矩形是否整段落在顶部带 [0, top] 或底部带 [winHeight - bottom, winHeight] 内。 */
  private static insideVerticalBands(rect: window.Rect, winHeight: number,
    top: number, bottom: number): boolean {
    if (rect.height <= 0) {
      return false;
    }
    if (top > 0 && rect.top >= 0 && rect.top + rect.height <= top) {
      return true;
    }
    if (bottom > 0 && rect.top + rect.height <= winHeight &&
      rect.top >= winHeight - bottom) {
      return true;
    }
    return false;
  }

  /** 矩形是否整段落在左侧带 [0, left] 或右侧带 [winWidth - right, winWidth] 内。 */
  private static insideSideBands(rect: window.Rect, winWidth: number,
    left: number, right: number): boolean {
    if (rect.width <= 0) {
      return false;
    }
    if (left > 0 && rect.left >= 0 && rect.left + rect.width <= left) {
      return true;
    }
    if (right > 0 && rect.left + rect.width <= winWidth &&
      rect.left >= winWidth - right) {
      return true;
    }
    return false;
  }

  /** 左/上边安全距离：矩形贴窗口左/上缘，取「近侧坐标 + 尺寸」。 */
  private static leadingInset(rect: window.Rect, horizontal: boolean): number {
    if (horizontal) {
      return rect.width > 0 ? rect.left + rect.width : 0;
    }
    return rect.height > 0 ? rect.top + rect.height : 0;
  }

  /** 右/下边安全距离：从窗口远侧缘量起。 */
  private static trailingInset(rect: window.Rect, winSize: number, horizontal: boolean): number {
    if (horizontal) {
      return rect.width > 0 ? winSize - rect.left : 0;
    }
    return rect.height > 0 ? winSize - rect.top : 0;
  }
}
