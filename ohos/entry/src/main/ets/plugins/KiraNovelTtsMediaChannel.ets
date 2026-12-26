import { avSession } from '@kit.AVSessionKit';
import { audio } from '@kit.AudioKit';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import {
  AbilityAware,
  AbilityPluginBinding,
  FlutterPlugin,
  FlutterPluginBinding,
  Log,
  MethodCall,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';
import { UIAbility } from '@kit.AbilityKit';
import KiraVolumeChannel from './KiraVolumeChannel';

const TAG = 'KiraNovelTtsMedia';
const CHANNEL_NAME = 'io.github.caolib.kira/novel_tts_media';
const SESSION_TAG = 'kira_novel_tts';
const ASSET_ID = 'kira_novel_tts';
const DEFAULT_TITLE = '轻小说听书';
const MIN_OUTPUT_DEVICE_CHANGE_API = 20;

/**
 * 小说听书媒体控制通道（与 Android NovelTtsMediaChannel 语义对齐）。
 * - Dart -> ArkTS：update({title, subtitle, playing}) / stop
 * - ArkTS -> Dart：method='action'，参数 play/pause/stop/next/previous/noisy
 * 只负责 AVSession 播控卡片与系统控制回调；声音播放与 audioPlayback 长时任务
 * 由 audioplayers_ohos 在播放/暂停时驱动。
 */
export default class KiraNovelTtsMediaChannel implements FlutterPlugin, AbilityAware {
  private channel: MethodChannel | null = null;
  private ability: UIAbility | null = null;
  private session: avSession.AVSession | null = null;
  private playing: boolean = false;
  private lastTitle: string = '';
  private lastSubtitle: string = '';
  private updateQueue: Promise<void> = Promise.resolve();
  private listeningDeviceChange: boolean = false;

  private readonly deviceChangedCallback = (event: audio.CurrentOutputDeviceChangedEvent): void => {
    if (!this.playing) {
      return;
    }
    // 耳机拔出或蓝牙断开后切回扬声器：对应 Android ACTION_AUDIO_BECOMING_NOISY -> noisy 暂停。
    if (event.changeReason === audio.AudioStreamDeviceChangeReason.REASON_OLD_DEVICE_UNAVAILABLE) {
      this.dispatchAction('noisy');
    }
  };

  getUniqueClassName(): string {
    return 'KiraNovelTtsMediaChannel';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    const messenger = binding.getBinaryMessenger();
    this.channel = new MethodChannel(messenger, CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.releaseSession()
      .catch((err: BusinessError): void => {
        Log.e(TAG, `releaseSession on detach failed: ${err.code} ${err.message}`);
      });
    this.ability = null;
  }

  onAttachedToAbility(binding: AbilityPluginBinding): void {
    this.ability = binding.getAbility();
  }

  onDetachedFromAbility(): void {
    this.releaseSession()
      .catch((err: BusinessError): void => {
        Log.e(TAG, `releaseSession on ability detach failed: ${err.code} ${err.message}`);
      });
    this.ability = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'update':
        this.handleUpdate(call, result);
        break;
      case 'stop':
        this.releaseSession()
          .then((): void => result.success(null))
          .catch((err: BusinessError): void => {
            Log.e(TAG, `stop failed: ${err.code} ${err.message}`);
            result.success(null);
          });
        break;
      default:
        result.notImplemented();
    }
  }

  private handleUpdate(call: MethodCall, result: MethodResult): void {
    const rawTitle: string = (call.argument('title') as string) ?? '';
    const trimmedTitle: string = rawTitle.trim();
    const title: string = trimmedTitle.length > 0 ? trimmedTitle : DEFAULT_TITLE;
    const subtitle: string = (call.argument('subtitle') as string) ?? '';
    const playing: boolean = (call.argument('playing') as boolean) ?? false;

    this.enqueueUpdate(() => this.applyUpdate(title, subtitle, playing))
      .then((): void => result.success(null))
      .catch((err: BusinessError): void => {
        Log.e(TAG, `update failed: ${err.code} ${err.message}`);
        result.error('TTS_MEDIA_START_FAILED', err.message, null);
      });
  }

  private async applyUpdate(title: string, subtitle: string, playing: boolean): Promise<void> {
    this.playing = playing;
    if (!this.session) {
      await this.createSession();
    }
    const session: avSession.AVSession | null = this.session;
    if (!session) {
      throw new Error('AVSession is unavailable');
    }

    if (title !== this.lastTitle || subtitle !== this.lastSubtitle) {
      this.lastTitle = title;
      this.lastSubtitle = subtitle;
      const metadata: avSession.AVMetadata = {
        assetId: ASSET_ID,
        title: title,
        artist: subtitle,
        subtitle: subtitle,
      };
      try {
        await session.setAVMetadata(metadata);
      } catch (err) {
        // 元数据异常不阻断播放状态上报，避免播控中心状态卡在旧状态。
        const error = err as BusinessError;
        Log.e(TAG, `setAVMetadata failed: ${error.code} ${error.message}`);
      }
    }

    await this.pushPlaybackState(session, playing);
  }

  private enqueueUpdate(task: () => Promise<void>): Promise<void> {
    const next: Promise<void> = this.updateQueue.then(task, task);
    this.updateQueue = next.catch((): void => {});
    return next;
  }

  private async pushPlaybackState(session: avSession.AVSession, playing: boolean): Promise<void> {
    // 只上报 state（对齐官方听书示例），避免 speed:0 干扰系统对播放状态的判定。
    const playbackState: avSession.AVPlaybackState = {
      state: playing
        ? avSession.PlaybackState.PLAYBACK_STATE_PLAY
        : avSession.PlaybackState.PLAYBACK_STATE_PAUSE,
    };
    try {
      await session.setAVPlaybackState(playbackState);
    } catch (err) {
      const error = err as BusinessError;
      Log.e(TAG, `setAVPlaybackState failed: ${error.code} ${error.message}`);
      throw new Error(`${error.code}: ${error.message}`);
    }
  }

  private async createSession(): Promise<void> {
    const context = this.ability?.context;
    if (!context) {
      throw new Error('UIAbility context is unavailable');
    }
    try {
      const session: avSession.AVSession = await avSession.createAVSession(context, SESSION_TAG, 'audio');
      session.on('play', (): void => this.handleSystemCommand('play'));
      session.on('pause', (): void => this.handleSystemCommand('pause'));
      session.on('stop', (): void => this.handleSystemCommand('stop'));
      session.on('playNext', (): void => this.handleSystemCommand('playNext'));
      session.on('playPrevious', (): void => this.handleSystemCommand('playPrevious'));
      this.session = session;
      this.playing = false;
      this.lastTitle = '';
      this.lastSubtitle = '';
      this.registerDeviceListener();
      await session.activate();
      KiraVolumeChannel.setAudioSessionActive(true);
    } catch (err) {
      const error = err as BusinessError;
      Log.e(TAG, `createSession failed: ${error.code} ${error.message}`);
      throw new Error(`${error.code}: ${error.message}`);
    }
  }

  private handleSystemCommand(command: 'play' | 'pause' | 'stop' | 'playNext' | 'playPrevious'): void {
    if (command === 'play' || command === 'pause') {
      // 播控中心只按 AVSession 上报的 state 决定发 play 还是 pause；先乐观同步图标，再驱动 Dart 播放器。
      const playing: boolean = command === 'play';
      this.playing = playing;
      this.enqueueUpdate(async (): Promise<void> => {
        const session: avSession.AVSession | null = this.session;
        if (session) {
          await this.pushPlaybackState(session, playing);
        }
      }).catch((err: BusinessError): void => {
        Log.e(TAG, `optimistic state failed: ${err.code} ${err.message}`);
      });
    } else if (command === 'stop') {
      this.playing = false;
    }
    switch (command) {
      case 'playNext':
        this.dispatchAction('next');
        break;
      case 'playPrevious':
        this.dispatchAction('previous');
        break;
      default:
        this.dispatchAction(command);
        break;
    }
  }

  private async releaseSession(): Promise<void> {
    KiraVolumeChannel.setAudioSessionActive(false);
    this.playing = false;
    this.lastTitle = '';
    this.lastSubtitle = '';
    this.unregisterDeviceListener();
    const session: avSession.AVSession | null = this.session;
    this.session = null;
    if (!session) {
      return;
    }
    try {
      session.off('play');
      session.off('pause');
      session.off('stop');
      session.off('playNext');
      session.off('playPrevious');
      await session.deactivate();
      await session.destroy();
    } catch (err) {
      const error = err as BusinessError;
      Log.e(TAG, `deactivate/destroy session failed: ${error.code} ${error.message}`);
    }
  }

  private registerDeviceListener(): void {
    if (this.listeningDeviceChange || deviceInfo.sdkApiVersion < MIN_OUTPUT_DEVICE_CHANGE_API) {
      return;
    }
    try {
      const sessionManager: audio.AudioSessionManager = audio.getAudioManager().getSessionManager();
      sessionManager.on('currentOutputDeviceChanged', this.deviceChangedCallback);
      this.listeningDeviceChange = true;
    } catch (err) {
      const error = err as BusinessError;
      Log.e(TAG, `register currentOutputDeviceChanged failed: ${error.code} ${error.message}`);
    }
  }

  private unregisterDeviceListener(): void {
    if (!this.listeningDeviceChange) {
      return;
    }
    this.listeningDeviceChange = false;
    try {
      const sessionManager: audio.AudioSessionManager = audio.getAudioManager().getSessionManager();
      sessionManager.off('currentOutputDeviceChanged', this.deviceChangedCallback);
    } catch (err) {
      const error = err as BusinessError;
      Log.e(TAG, `unregister currentOutputDeviceChanged failed: ${error.code} ${error.message}`);
    }
  }

  private dispatchAction(action: string): void {
    const channel: MethodChannel | null = this.channel;
    if (!channel) {
      return;
    }
    channel.invokeMethod('action', action);
  }
}
