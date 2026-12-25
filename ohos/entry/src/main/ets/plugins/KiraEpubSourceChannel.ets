import { picker, fileShare, fileIo } from '@kit.CoreFileKit';
import { fileManagerService } from '@kit.FileManagerServiceKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { common, UIAbility, Want } from '@kit.AbilityKit';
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

const TAG = 'KiraEpubSource';
const CHANNEL_NAME = 'io.github.caolib.kira/epub_source';
const MAX_BYTES = 128 * 1024 * 1024;
const MAX_INCOMING = 8;
const ORIGINAL_NAME = 'source.epub';
const LIBRARY_DIR_NAME = 'epub_library_v1';
const MAX_PICK_SELECTION = 100;

/**
 * EPUB 来源管理通道（与 Android EpubSourceChannel 语义对齐）：
 * - 手动多选返回一次性 ticket（Uri 存于内存 selection），支持复制暂存或 fileShare 持久化外链。
 * - 持久外链按 SHA-256 + 文件大小校验后再访问或删除；删除走系统回收站（deleteToTrash），移除走 revokePermission。
 * - 外部“用 Kira 打开”通过静态队列暂存 file URI，原生只暴露 stageIncoming 入库副本，不直接信任来源方权限。
 */
export default class KiraEpubSourceChannel implements FlutterPlugin, AbilityAware {
  private static pendingIncoming: string[] = [];
  private static activeChannel: MethodChannel | null = null;

  private channel: MethodChannel | null = null;
  private ability: UIAbility | null = null;
  private selection: Map<string, string> = new Map<string, string>();
  private pickInProgress: boolean = false;

  static isIncomingEpubWant(want: Want): boolean {
    if (want.action !== 'ohos.want.action.viewData') {
      return false;
    }
    const uri: string = want.uri ?? '';
    if (uri.length === 0 || uri.startsWith('http://') || uri.startsWith('https://') || uri.startsWith('kira://')) {
      return false;
    }
    const type: string = (want.type ?? '').toLowerCase();
    if (type === 'application/epub+zip' || type === 'general.epub') {
      return true;
    }
    const cleanUri: string = uri.split('?')[0].split('#')[0].toLowerCase();
    return cleanUri.endsWith('.epub');
  }

  static enqueueIncoming(uri: string | undefined): void {
    if (!uri || uri.length === 0) {
      return;
    }
    if (KiraEpubSourceChannel.pendingIncoming.length >= MAX_INCOMING) {
      return;
    }
    KiraEpubSourceChannel.pendingIncoming.push(uri);
    KiraEpubSourceChannel.activeChannel?.invokeMethod('incomingAvailable', null);
  }

  getUniqueClassName(): string {
    return 'KiraEpubSourceChannel';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
    KiraEpubSourceChannel.activeChannel = this.channel;
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    if (KiraEpubSourceChannel.activeChannel === this.channel) {
      KiraEpubSourceChannel.activeChannel = null;
    }
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.selection.clear();
    this.pickInProgress = false;
  }

  onAttachedToAbility(binding: AbilityPluginBinding): void {
    this.ability = binding.getAbility();
  }

  onDetachedFromAbility(): void {
    this.ability = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'pick':
        this.handlePick(result);
        break;
      case 'discardSelection':
        this.handleDiscardSelection(call, result);
        break;
      case 'stageSelection':
        this.handleStageSelection(call, result);
        break;
      case 'linkSelection':
        this.handleLinkSelection(call, result);
        break;
      case 'incomingCount':
        result.success(KiraEpubSourceChannel.pendingIncoming.length);
        break;
      case 'stageIncoming':
        this.handleStageIncoming(call, result);
        break;
      case 'stage':
      case 'verify':
      case 'delete':
        this.handleAccess(call, result);
        break;
      case 'release':
        this.handleRelease(call, result);
        break;
      default:
        result.notImplemented();
    }
  }

  private handlePick(result: MethodResult): void {
    if (this.pickInProgress || this.selection.size > 0) {
      result.error('source_busy', '', null);
      return;
    }
    const context = this.ability?.context;
    if (!context) {
      result.error('source_unavailable', '', null);
      return;
    }
    this.pickInProgress = true;
    this.runPicker(context, result)
      .catch((err: BusinessError): void => {
        Log.w(TAG, `pick failed: ${err.code} ${err.message}`);
        result.error('source_unavailable', '', null);
      });
  }

  private async runPicker(context: common.UIAbilityContext, result: MethodResult): Promise<void> {
    try {
      const options: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
      options.maxSelectNumber = MAX_PICK_SELECTION;
      options.fileSuffixFilters = ['.epub'];
      const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
      const uris: Array<string> = await documentPicker.select(options);
      const files: Array<Map<string, string>> = [];
      for (const uri of uris) {
        if (typeof uri !== 'string' || uri.length === 0) {
          continue;
        }
        const ticket: string = util.generateRandomUUID(true);
        this.selection.set(ticket, uri);
        const item: Map<string, string> = new Map<string, string>();
        item.set('name', displayNameFromUri(uri));
        item.set('ticket', ticket);
        files.push(item);
      }
      result.success(files);
    } finally {
      this.pickInProgress = false;
    }
  }

  private handleDiscardSelection(call: MethodCall, result: MethodResult): void {
    const args: Object | undefined = call.args as Object | undefined;
    if (args instanceof Array) {
      const list: Array<Object> = args as Array<Object>;
      for (let i: number = 0; i < list.length; i++) {
        const item: Object = list[i];
        if (typeof item === 'string') {
          this.selection.delete(item as string);
        }
      }
    }
    result.success(null);
  }

  private handleStageSelection(call: MethodCall, result: MethodResult): void {
    const ticket: string = (call.argument('ticket') as string) ?? '';
    const uri: string | undefined = this.selection.get(ticket);
    this.selection.delete(ticket);
    if (!uri) {
      result.error('source_unavailable', '', null);
      return;
    }
    this.stageUri(uri, call)
      .then((): void => result.success(null))
      .catch((err: BusinessError): void => replyIoError(TAG, result, 'stageSelection', err));
  }

  private handleLinkSelection(call: MethodCall, result: MethodResult): void {
    const ticket: string = (call.args as string) ?? '';
    const uri: string | undefined = this.selection.get(ticket);
    this.selection.delete(ticket);
    if (!uri) {
      result.error('source_unavailable', '', null);
      return;
    }
    this.persistLink(uri)
      .then((token: string): void => result.success(token))
      .catch((err: BusinessError): void => replyIoError(TAG, result, 'linkSelection', err, 'source_unavailable'));
  }

  private handleStageIncoming(call: MethodCall, result: MethodResult): void {
    const queue: string[] = KiraEpubSourceChannel.pendingIncoming;
    if (queue.length === 0) {
      result.success(null);
      return;
    }
    const uri: string = queue.shift()!;
    const name: string = displayNameFromUri(uri);
    // 校验来源方确实临时授予了读权限，再写入暂存副本。
    this.stageUri(uri, call)
      .then((): void => result.success(name))
      .catch((err: BusinessError): void => replyIoError(TAG, result, 'stageIncoming', err));
  }

  private handleAccess(call: MethodCall, result: MethodResult): void {
    const uri: string = (call.argument('token') as string) ?? '';
    if (uri.length === 0) {
      result.error('source_unavailable', '', null);
      return;
    }
    this.accessPersisted(call.method, uri, call)
      .then((): void => result.success(null))
      .catch((err: BusinessError): void => replyIoError(TAG, result, call.method, err));
  }

  private handleRelease(call: MethodCall, result: MethodResult): void {
    const uri: string = (call.argument('token') as string) ?? '';
    if (uri.length === 0) {
      result.success(null);
      return;
    }
    this.releasePersisted(uri)
      .then((): void => result.success(null))
      .catch((err: BusinessError): void => replyIoError(TAG, result, 'release', err));
  }

  private async persistLink(uri: string): Promise<string> {
    requireReadableUri(uri);
    const readPolicy: fileShare.PolicyInfo = {
      uri: uri,
      operationMode: fileShare.OperationMode.READ_MODE,
    };
    const policies: Array<fileShare.PolicyInfo> = [readPolicy];
    try {
      await fileShare.persistPermission(policies);
    } catch (err) {
      throw toSourceError(err, 'source_unavailable');
    }
    if (!(await hasPersistedPermission(uri, fileShare.OperationMode.READ_MODE))) {
      throw new SourceError('source_unavailable');
    }
    try {
      await fileShare.activatePermission(policies);
    } catch (err) {
      const error = err as BusinessError;
      Log.w(TAG, `activatePermission on link: ${error.code} ${error.message}`);
    }
    return uri;
  }

  private async releasePersisted(uri: string): Promise<void> {
    const modes: number[] = [];
    if (await hasPersistedPermission(uri, fileShare.OperationMode.READ_MODE)) {
      modes.push(fileShare.OperationMode.READ_MODE);
    }
    if (await hasPersistedPermission(uri, fileShare.OperationMode.WRITE_MODE)) {
      modes.push(fileShare.OperationMode.WRITE_MODE);
    }
    if (modes.length === 0) {
      return;
    }
    let combined: number = 0;
    for (const mode of modes) {
      combined |= mode;
    }
    const policies: Array<fileShare.PolicyInfo> = [{ uri: uri, operationMode: combined }];
    try {
      await fileShare.deactivatePermission(policies);
    } catch (err) {
      // 未处于激活态时 deactivate 会失败，继续 revoke 即可。
    }
    try {
      await fileShare.revokePermission(policies);
    } catch (err) {
      throw toSourceError(err as BusinessError, 'source_io');
    }
  }

  private async accessPersisted(method: string, uri: string, call: MethodCall): Promise<void> {
    if (!(await hasPersistedPermission(uri, fileShare.OperationMode.READ_MODE))) {
      throw new SourceError('source_unavailable');
    }
    const activatePolicies: Array<fileShare.PolicyInfo> = [
      { uri: uri, operationMode: fileShare.OperationMode.READ_MODE },
    ];
    try {
      await fileShare.activatePermission(activatePolicies);
    } catch (err) {
      // 已激活时重激活失败不影响读取；真正权限是否有效由后续 open 校验。
    }

    if (method === 'stage') {
      await this.stageUri(uri, call);
      return;
    }
    if (method === 'verify') {
      await verifyUriDigest(uri, call);
      return;
    }
    // delete：先确认持久写权限并核对 SHA-256 + size，再移入回收站。
    if (!(await hasPersistedPermission(uri, fileShare.OperationMode.WRITE_MODE))) {
      throw new SourceError('source_delete_denied');
    }
    await verifyUriDigest(uri, call);
    try {
      await fileManagerService.deleteToTrash(uri);
    } catch (err) {
      const error = err as BusinessError;
      if (error.code === 1014000002) {
        throw new SourceError('source_unavailable');
      }
      throw new SourceError('source_delete_denied');
    }
  }

  private async stageUri(uri: string, call: MethodCall): Promise<void> {
    const rawPath: string = (call.argument('path') as string) ?? '';
    const rawLimit: number = (call.argument('limit') as number) ?? 0;
    const limit: number = rawLimit > MAX_BYTES ? MAX_BYTES : rawLimit;
    const parts: string[] = rawPath.split('/');
    if (parts.length < 3) {
      throw new SourceError('source_io');
    }
    const fileName: string = parts[parts.length - 1];
    const dirName: string = parts[parts.length - 2];
    const rootName: string = parts[parts.length - 3];
    if (limit <= 0 || fileName !== ORIGINAL_NAME || !dirName.startsWith('.import-') ||
      rootName !== LIBRARY_DIR_NAME || existsFile(rawPath)) {
      throw new SourceError('source_io');
    }

    const input: fileIo.File = openReadFile(uri);
    let output: fileIo.File | null = null;
    try {
      output = fileIo.openSync(rawPath, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.READ_WRITE);
      let total: number = 0;
      const buffer: ArrayBuffer = new ArrayBuffer(256 * 1024);
      while (true) {
        // 不传 offset 以保持从当前文件位置顺序读取。
        const count: number = fileIo.readSync(input.fd, buffer, { length: buffer.byteLength });
        if (count <= 0) {
          break;
        }
        total += count;
        if (total > limit) {
          throw new SourceError('source_too_large');
        }
        fileIo.writeSync(output.fd, buffer, { length: count });
      }
    } catch (err) {
      if (err instanceof SourceError) {
        throw new SourceError((err as SourceError).code);
      }
      throw toSourceError(err as BusinessError, 'source_io');
    } finally {
      closeQuietly(input);
      if (output) {
        closeQuietly(output);
      }
    }
  }
}

class SourceError extends Error {
  code: string;

  constructor(code: string) {
    super(code);
    this.code = code;
    this.name = 'SourceError';
  }
}

async function hasPersistedPermission(uri: string, mode: number): Promise<boolean> {
  const policies: Array<fileShare.PolicyInfo> = [{ uri: uri, operationMode: mode }];
  try {
    const results: Array<boolean> = await fileShare.checkPersistentPermission(policies);
    return results.length > 0 && results[0];
  } catch (err) {
    return false;
  }
}

function openReadFile(uri: string): fileIo.File {
  try {
    return fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
  } catch (err) {
    throw new SourceError('source_unavailable');
  }
}

function requireReadableUri(uri: string): void {
  const file: fileIo.File = openReadFile(uri);
  closeQuietly(file);
}

function existsFile(path: string): boolean {
  try {
    fileIo.statSync(path);
    return true;
  } catch (err) {
    return false;
  }
}

function closeQuietly(file: fileIo.File): void {
  try {
    fileIo.closeSync(file);
  } catch (err) {
    // 关闭失败不掩盖主流程结果。
  }
}

async function verifyUriDigest(uri: string, call: MethodCall): Promise<void> {
  const size: number = (call.argument('size') as number) ?? 0;
  const digest: string = (call.argument('digest') as string) ?? '';
  if (size < 1 || size > MAX_BYTES || digest.length === 0) {
    throw new SourceError('source_changed');
  }
  const input: fileIo.File = openReadFile(uri);
  try {
    const md: cryptoFramework.Md = cryptoFramework.createMd('SHA256');
    let total: number = 0;
    const buffer: ArrayBuffer = new ArrayBuffer(256 * 1024);
    while (true) {
      const count: number = fileIo.readSync(input.fd, buffer, { length: buffer.byteLength });
      if (count <= 0) {
        break;
      }
      total += count;
      if (total > size) {
        throw new SourceError('source_changed');
      }
      const chunk: ArrayBuffer = buffer.slice(0, count);
      const blob: cryptoFramework.DataBlob = { data: new Uint8Array(chunk) };
      await md.update(blob);
    }
    const resultBlob: cryptoFramework.DataBlob = await md.digest();
    const hex: string = bytesToHex(resultBlob.data);
    if (total !== size || hex !== digest.toLowerCase()) {
      throw new SourceError('source_changed');
    }
  } catch (err) {
    if (err instanceof SourceError) {
      throw new SourceError((err as SourceError).code);
    }
    throw toSourceError(err as BusinessError, 'source_io');
  } finally {
    closeQuietly(input);
  }
}

function bytesToHex(bytes: Uint8Array): string {
  let out: string = '';
  for (let i: number = 0; i < bytes.length; i++) {
    out += bytes[i].toString(16).padStart(2, '0');
  }
  return out;
}

function displayNameFromUri(uri: string): string {
  const clean: string = uri.split('?')[0].split('#')[0];
  const slash: number = clean.lastIndexOf('/');
  const last: string = slash >= 0 ? clean.substring(slash + 1) : clean;
  try {
    const decoded: string = decodeURIComponent(last);
    return decoded.length > 0 ? decoded : 'EPUB.epub';
  } catch (err) {
    return last.length > 0 ? last : 'EPUB.epub';
  }
}

function toSourceError(err: BusinessError, fallback: string): SourceError {
  if (err instanceof SourceError) {
    return err as SourceError;
  }
  const wrapped = err as BusinessError;
  if (wrapped.code === 13900002 || wrapped.code === 13900012) {
    return new SourceError('source_unavailable');
  }
  return new SourceError(fallback);
}

function replyIoError(tag: string, result: MethodResult, method: string, err: BusinessError, fallback: string = 'source_io'): void {
  const code: string = err instanceof SourceError
    ? (err as SourceError).code
    : toSourceError(err, fallback).code;
  Log.w(tag, `${method}: ${code}`);
  result.error(code, '', null);
}
