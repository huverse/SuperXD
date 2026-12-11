import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { huks } from '@kit.UniversalKeystoreKit';
import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
  StandardMethodCodec,
} from '@ohos/flutter_ohos';

const TAG = 'SuperXdSecureStorage';
const CHANNEL_NAME = 'plugins.it_nomads.com/flutter_secure_storage';
const DEFAULT_NAMESPACE = 'FlutterSecureStorage';
const DEFAULT_PREFIX = 'sxd_default';
const CIPHER_PREFIX = 'huks_gcm_v1:';
const PLAINTEXT_SENTINEL = 'p:';
const NONCE_BYTES = 12;
const AE_TAG_BYTES = 16;

interface ResolvedScope {
  namespace: string;
  keyPrefix: string;
  resetOnError: boolean;
}

/**
 * Namespace-isolated hardware-backed secure storage plugin for HarmonyOS
 * (`plugins.it_nomads.com/flutter_secure_storage`).
 *
 * Replaces upstream `FlutterSecureStorageOhosPlugin` (which cached a single
 * preferences file and failed to refresh key prefixes in `readAll`/`deleteAll`)
 * with:
 * - Dedicated Preferences file per namespace (`superxd_credentials`,
 *   `superxd_zhuli`, `superxd_pangguai`, `superxd_social`, `superxd_account`,
 *   etc.) under ApplicationContext.
 * - Dedicated hardware-backed HUKS AES-256-GCM key per namespace (bound to this
 *   device, never exported outside HUKS).
 * - Strict `startsWith(prefix + '_')` key scoping and AAD binding to
 *   `namespace:prefixedKey` so concurrent vaults can never overwrite or wipe
 *   each other.
 */
export class SuperXdSecureStoragePlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private appContext: common.Context | null = null;
  private readonly base64: util.Base64Helper = new util.Base64Helper();
  private readonly encoder: util.TextEncoder = new util.TextEncoder();
  private readonly decoder: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
  private readonly keyInitLocks: Map<string, Promise<void>> = new Map();
  private random: cryptoFramework.Random | null = null;

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.appContext = binding.getApplicationContext();
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME, StandardMethodCodec.INSTANCE);
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.appContext = null;
    this.keyInitLocks.clear();
    this.random = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method === 'getPlatformVersion') {
      result.success('HarmonyOS HUKS SecureStorage');
      return;
    }
    if (call.method === 'isProtectedDataAvailable') {
      result.success(null);
      return;
    }
    const ctx = this.appContext;
    if (ctx === null) {
      result.error('NOT_INITIALIZED', 'SuperXdSecureStorage is not initialized', null);
      return;
    }
    const args = call.args as Map<string, Object> | null;
    const scope = this.resolveScope(args);

    switch (call.method) {
      case 'write': {
        const rawKey = this.readStringArg(args, 'key');
        const value = this.readNullableStringArg(args, 'value');
        if (rawKey.length === 0 || value === null) {
          result.error('INVALID_ARGS', 'Missing key or value', null);
          return;
        }
        this.writeValue(ctx, scope, rawKey, value).then(() => {
          result.success(null);
        }).catch((err: Error) => {
          this.replyError(ctx, scope, result, 'WRITE_ERROR', err);
        });
        break;
      }
      case 'read': {
        const rawKey = this.readStringArg(args, 'key');
        if (rawKey.length === 0) {
          result.success(null);
          return;
        }
        this.readValue(ctx, scope, rawKey).then((val: string | null) => {
          result.success(val);
        }).catch((err: Error) => {
          this.replyError(ctx, scope, result, 'READ_ERROR', err);
        });
        break;
      }
      case 'containsKey': {
        const rawKey = this.readStringArg(args, 'key');
        if (rawKey.length === 0) {
          result.success(false);
          return;
        }
        try {
          const store = this.openStore(ctx, scope.namespace);
          result.success(store.hasSync(this.prefixedKey(scope, rawKey)));
        } catch (err) {
          this.replyError(ctx, scope, result, 'CONTAINS_KEY_ERROR', err as Error);
        }
        break;
      }
      case 'readAll': {
        this.readAllValues(ctx, scope).then((all: Map<string, string>) => {
          result.success(all);
        }).catch((err: Error) => {
          this.replyError(ctx, scope, result, 'READ_ALL_ERROR', err);
        });
        break;
      }
      case 'delete': {
        const rawKey = this.readStringArg(args, 'key');
        if (rawKey.length === 0) {
          result.success(null);
          return;
        }
        this.deleteValue(ctx, scope, rawKey).then(() => {
          result.success(null);
        }).catch((err: Error) => {
          this.replyError(ctx, scope, result, 'DELETE_ERROR', err);
        });
        break;
      }
      case 'deleteAll': {
        this.deleteAllValues(ctx, scope).then(() => {
          result.success(null);
        }).catch((err: Error) => {
          this.replyError(ctx, scope, result, 'DELETE_ALL_ERROR', err);
        });
        break;
      }
      case 'checkUpgradeStatus': {
        const status = new Map<string, Object>();
        status.set('state', 'noMigrationNeeded');
        status.set('reason', 'freshInstall');
        result.success(status);
        break;
      }
      default:
        result.notImplemented();
        break;
    }
  }

  private resolveScope(args: Map<string, Object> | null): ResolvedScope {
    let namespace = DEFAULT_NAMESPACE;
    let keyPrefix = '';
    let resetOnError = false;
    if (args !== null && args instanceof Map) {
      const options = args.get('options') as Map<string, Object> | null | undefined;
      if (options !== null && options !== undefined && options instanceof Map) {
        const rawPrefs = options.get('sharedPreferencesName');
        const rawStorageNs = options.get('storageNamespace');
        const candidateNs = typeof rawPrefs === 'string' && rawPrefs.trim().length > 0
          ? rawPrefs.trim()
          : (typeof rawStorageNs === 'string' && rawStorageNs.trim().length > 0 ? rawStorageNs.trim() : '');
        if (candidateNs.length > 0) {
          namespace = this.sanitizeToken(candidateNs, DEFAULT_NAMESPACE);
        }

        const rawPrefix = options.get('preferencesKeyPrefix');
        if (typeof rawPrefix === 'string' && rawPrefix.trim().length > 0) {
          keyPrefix = this.sanitizeToken(rawPrefix.trim(), DEFAULT_PREFIX);
        }

        const rawReset = options.get('resetOnError');
        if (typeof rawReset === 'boolean') {
          resetOnError = rawReset;
        } else if (typeof rawReset === 'string') {
          resetOnError = rawReset.toLowerCase() === 'true';
        }
      }
    }
    if (keyPrefix.length === 0) {
      keyPrefix = `sxd_ns_${namespace}`;
    }
    return { namespace, keyPrefix, resetOnError };
  }

  private sanitizeToken(raw: string, fallback: string): string {
    const cleaned = raw.replace(/[^A-Za-z0-9._-]/g, '_');
    return cleaned.length > 0 ? cleaned : fallback;
  }

  private readStringArg(args: Map<string, Object> | null, key: string): string {
    if (args === null || !(args instanceof Map)) {
      return '';
    }
    const v = args.get(key);
    return typeof v === 'string' ? v : '';
  }

  private readNullableStringArg(args: Map<string, Object> | null, key: string): string | null {
    if (args === null || !(args instanceof Map)) {
      return null;
    }
    const v = args.get(key);
    return typeof v === 'string' ? v : null;
  }

  private openStore(ctx: common.Context, namespace: string): preferences.Preferences {
    return preferences.getPreferencesSync(ctx, { name: namespace });
  }

  private prefixedKey(scope: ResolvedScope, rawKey: string): string {
    return `${scope.keyPrefix}_${rawKey}`;
  }

  private keyAliasFor(namespace: string): string {
    return `com.superxd.superxd.vault.${namespace}`;
  }

  private async ensureKey(alias: string): Promise<void> {
    const existingLock = this.keyInitLocks.get(alias);
    if (existingLock !== undefined) {
      await existingLock;
      return;
    }
    const promise = this.ensureKeyInternal(alias);
    this.keyInitLocks.set(alias, promise);
    try {
      await promise;
    } finally {
      if (this.keyInitLocks.get(alias) === promise) {
        this.keyInitLocks.delete(alias);
      }
    }
  }

  private async ensureKeyInternal(alias: string): Promise<void> {
    const emptyOpts: huks.HuksOptions = { properties: [] };
    let exists = false;
    try {
      exists = await huks.isKeyItemExist(alias, emptyOpts);
    } catch (_) {
      exists = false;
    }
    if (exists) {
      return;
    }
    const genProperties: Array<huks.HuksParam> = [
      { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
      { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256 },
      {
        tag: huks.HuksTag.HUKS_TAG_PURPOSE,
        value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT | huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT,
      },
      { tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE, value: huks.HuksCipherMode.HUKS_MODE_GCM },
      { tag: huks.HuksTag.HUKS_TAG_PADDING, value: huks.HuksKeyPadding.HUKS_PADDING_NONE },
    ];
    await huks.generateKeyItem(alias, { properties: genProperties });
  }

  private generateNonce(): Uint8Array {
    if (this.random === null) {
      this.random = cryptoFramework.createRandom();
    }
    const blob = this.random.generateRandomSync(NONCE_BYTES);
    return blob.data;
  }

  private encodeUtf8(text: string): Uint8Array {
    return this.encoder.encodeInto(text);
  }

  private decodeUtf8(bytes: Uint8Array): string {
    return this.decoder.decodeToString(bytes);
  }

  private async encrypt(namespace: string, storedKey: string, plaintext: string): Promise<string> {
    const alias = this.keyAliasFor(namespace);
    await this.ensureKey(alias);
    const nonce = this.generateNonce();
    const aad = this.encodeUtf8(`${namespace}:${storedKey}`);
    const plainBytes = this.encodeUtf8(PLAINTEXT_SENTINEL + plaintext);
    const props: Array<huks.HuksParam> = [
      { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
      { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT },
      { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256 },
      { tag: huks.HuksTag.HUKS_TAG_PADDING, value: huks.HuksKeyPadding.HUKS_PADDING_NONE },
      { tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE, value: huks.HuksCipherMode.HUKS_MODE_GCM },
      { tag: huks.HuksTag.HUKS_TAG_NONCE, value: nonce },
      { tag: huks.HuksTag.HUKS_TAG_ASSOCIATED_DATA, value: aad },
    ];
    const session = await huks.initSession(alias, { properties: props });
    try {
      const finished = await huks.finishSession(session.handle, { properties: props, inData: plainBytes });
      const out = finished.outData;
      if (out === undefined || out.length <= AE_TAG_BYTES) {
        throw new Error('HUKS encrypt returned empty ciphertext');
      }
      const combined = new Uint8Array(NONCE_BYTES + out.length);
      combined.set(nonce, 0);
      combined.set(out, NONCE_BYTES);
      return CIPHER_PREFIX + this.base64.encodeToStringSync(combined);
    } catch (err) {
      try {
        await huks.abortSession(session.handle, { properties: [] });
      } catch (_) {
      }
      throw err as Error;
    }
  }

  private async decrypt(namespace: string, storedKey: string, rawValue: string): Promise<string> {
    if (!rawValue.startsWith(CIPHER_PREFIX)) {
      throw new Error('Unsupported ciphertext format');
    }
    const alias = this.keyAliasFor(namespace);
    const combined = this.base64.decodeSync(rawValue.substring(CIPHER_PREFIX.length));
    if (combined.length <= NONCE_BYTES + AE_TAG_BYTES) {
      throw new Error('Ciphertext payload too short');
    }
    const nonce = combined.slice(0, NONCE_BYTES);
    const cipherEnd = combined.length - AE_TAG_BYTES;
    const cipherBytes = combined.slice(NONCE_BYTES, cipherEnd);
    const aeTag = combined.slice(cipherEnd);
    const aad = this.encodeUtf8(`${namespace}:${storedKey}`);
    const props: Array<huks.HuksParam> = [
      { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
      { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT },
      { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256 },
      { tag: huks.HuksTag.HUKS_TAG_PADDING, value: huks.HuksKeyPadding.HUKS_PADDING_NONE },
      { tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE, value: huks.HuksCipherMode.HUKS_MODE_GCM },
      { tag: huks.HuksTag.HUKS_TAG_NONCE, value: nonce },
      { tag: huks.HuksTag.HUKS_TAG_ASSOCIATED_DATA, value: aad },
      { tag: huks.HuksTag.HUKS_TAG_AE_TAG, value: aeTag },
    ];
    const session = await huks.initSession(alias, { properties: props });
    try {
      const finished = await huks.finishSession(session.handle, { properties: props, inData: cipherBytes });
      const out = finished.outData;
      if (out === undefined) {
        throw new Error('HUKS decrypt returned empty plaintext');
      }
      const decoded = this.decodeUtf8(out);
      if (!decoded.startsWith(PLAINTEXT_SENTINEL)) {
        throw new Error('Invalid plaintext sentinel');
      }
      return decoded.substring(PLAINTEXT_SENTINEL.length);
    } catch (err) {
      try {
        await huks.abortSession(session.handle, { properties: [] });
      } catch (_) {
      }
      throw err as Error;
    }
  }

  private async writeValue(ctx: common.Context, scope: ResolvedScope, rawKey: string, value: string): Promise<void> {
    const storedKey = this.prefixedKey(scope, rawKey);
    const encrypted = await this.encrypt(scope.namespace, storedKey, value);
    const store = this.openStore(ctx, scope.namespace);
    await store.put(storedKey, encrypted);
    await store.flush();
  }

  private async readValue(ctx: common.Context, scope: ResolvedScope, rawKey: string): Promise<string | null> {
    const storedKey = this.prefixedKey(scope, rawKey);
    const store = this.openStore(ctx, scope.namespace);
    if (!store.hasSync(storedKey)) {
      return null;
    }
    const raw = store.getSync(storedKey, '');
    if (typeof raw !== 'string' || raw.length === 0) {
      return null;
    }
    return await this.decrypt(scope.namespace, storedKey, raw);
  }

  private async readAllValues(ctx: common.Context, scope: ResolvedScope): Promise<Map<string, string>> {
    const out = new Map<string, string>();
    const store = this.openStore(ctx, scope.namespace);
    const allObj = store.getAllSync() as Record<string, Object>;
    const prefixWithSep = `${scope.keyPrefix}_`;
    const keys = Object.keys(allObj);
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i];
      if (!k.startsWith(prefixWithSep)) {
        continue;
      }
      const raw = allObj[k];
      if (typeof raw !== 'string' || raw.length === 0) {
        continue;
      }
      const originalKey = k.substring(prefixWithSep.length);
      const plaintext = await this.decrypt(scope.namespace, k, raw);
      out.set(originalKey, plaintext);
    }
    return out;
  }

  private async deleteValue(ctx: common.Context, scope: ResolvedScope, rawKey: string): Promise<void> {
    const storedKey = this.prefixedKey(scope, rawKey);
    const store = this.openStore(ctx, scope.namespace);
    if (store.hasSync(storedKey)) {
      await store.delete(storedKey);
      await store.flush();
    }
  }

  private async deleteAllValues(ctx: common.Context, scope: ResolvedScope): Promise<void> {
    const store = this.openStore(ctx, scope.namespace);
    const allObj = store.getAllSync() as Record<string, Object>;
    const prefixWithSep = `${scope.keyPrefix}_`;
    const keys = Object.keys(allObj);
    let deleted = false;
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i];
      if (k.startsWith(prefixWithSep)) {
        store.deleteSync(k);
        deleted = true;
      }
    }
    if (deleted) {
      await store.flush();
    }
  }

  private replyError(
    ctx: common.Context,
    scope: ResolvedScope,
    result: MethodResult,
    code: string,
    err: Error,
  ): void {
    hilog.warn(0x0000, TAG, '%{public}s ns=%{public}s msg=%{public}s', code, scope.namespace, err?.message ?? String(err));
    if (scope.resetOnError) {
      this.deleteAllValues(ctx, scope).then(() => {
        result.success('Data has been reset');
      }).catch((resetErr: Error) => {
        result.error('RESET_ERROR', `resetOnError deleteAll failed: ${resetErr?.message ?? String(resetErr)}`, null);
      });
      return;
    }
    result.error(code, err?.message ?? String(err), err?.stack ?? null);
  }
}
