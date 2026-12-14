import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { deviceInfo } from '@kit.BasicServicesKit';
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

// Legacy upstream `flutter_secure_storage_ohos` storage constants (pre-HUKS migration).
const LEGACY_DATA_PREFS = 'FlutterSecureStorage';
const LEGACY_KEY_PREFS = 'FlutterSecureKeyStorage';
const LEGACY_RSA_PREFS = 'FlutterSecureRSAKeyStorage';
const LEGACY_KEY_PREFIX = 'VGhpcyBpcyB0aGUgcHJlZml4IGZvciBhIHNlY3VyZSBzdG9yYWdlCg';
const LEGACY_PREFIX_WITH_SEP = `${LEGACY_KEY_PREFIX}_`;
const LEGACY_ALG_KEY_MARKER = 'FlutterSecureSAlgorithmKey';
const LEGACY_ALG_STORAGE_MARKER = 'FlutterSecureSAlgorithmStorage';
const LEGACY_RSA_PUB_KEY = 'e8cM5mqNRf85XYNjoJiFAj7B9ZBU1co7nsz1Wt3R0wV7ovlwcpkzCRq';
const LEGACY_RSA_PRI_KEY =
  'Mcem8fwdn4IhqqCmHCc+5vnRjoWlYvTSGNl1/5UN2hLo5uJdb60A4Eo+P8J8pvAfG9ibI2pUeazCaPjk0Dg7r1FI4jv8tF4bgQqKOe7h0BKfN';
const LEGACY_AES_GCM_SLOT = 'VGhpcyBpcyB0aGUga2V5IGZvcihBIHNlY3XyZZBzdG9yYWdlIEFFUyBLZXkK';
const LEGACY_AES_CBC_SLOT = 'VGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK';
const LEGACY_KEY_ALG_OAEP = 'RSA_ECB_OAEPwithSHA_256andMGF1Padding';
const LEGACY_KEY_ALG_PKCS1 = 'RSA_ECB_PKCS1Padding';
const LEGACY_STORAGE_ALG_GCM = 'AES_GCM_NoPadding';
const LEGACY_STORAGE_ALG_CBC = 'AES_CBC_PKCS7Padding';
const LEGACY_GCM_IV_BYTES = 12;
const LEGACY_GCM_TAG_BYTES = 16;
const LEGACY_CBC_IV_BYTES = 16;

const META_PREFS = 'superxd_secure_storage_meta';
const META_MIGRATION_DONE = 'legacy_migration_v1_done';
const META_UNMIGRATED_KEYS = 'legacy_unmigrated_keys';
const META_UNMIGRATED_COUNT = 'legacy_unmigrated_count';
const META_LEGACY_DELETED_STATE_NS = 'legacy_deleted_state_namespaces';
const META_DISCARDED_PREFIX = 'discarded_count_';

interface ResolvedScope {
  namespace: string;
  keyPrefix: string;
  resetOnError: boolean;
}

// A failed destination write is recoverable. It must not trigger resetOnError.
class PendingMigrationError extends Error {}

interface LegacyEntry {
  storedKey: string;
  rawKey: string;
  encodedValue: string;
}

interface LegacyCipherPair {
  keyAlg: string;
  storageAlg: string;
  symKey: cryptoFramework.SymKey;
}

interface LegacyCipherResolution {
  pair: LegacyCipherPair | null;
  errorReason: string;
  details: string;
}

export interface LegacyClassification {
  targetNamespace: string | null;
  ambiguous: boolean;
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
 *   `superxd_chaoxing`, `superxd_pdd`, `superxd_panache`, etc.) under
 *   ApplicationContext.
 * - Dedicated hardware-backed HUKS AES-256-GCM key per namespace (bound to this
 *   device, never exported outside HUKS).
 * - Strict `startsWith(prefix + '_')` key scoping and AAD binding to
 *   `namespace:prefixedKey` so concurrent vaults can never overwrite or wipe
 *   each other.
 * - Automatic, crash-safe one-shot upgrade migration from legacy upstream
 *   `FlutterSecureStorage` (RSA-OAEP/PKCS1 + AES-GCM/CBC) into each target
 *   HUKS namespace, with deterministic JSON schema discrimination for collided
 *   keys (`state`: `superxd_zhuli` vs `superxd_pangguai`) and honest read-only
 *   `checkUpgradeStatus` reporting aligned with `SecureStorageUpgradeStatus`.
 */
export class SuperXdSecureStoragePlugin implements FlutterPlugin, MethodCallHandler {
  private static migrationPromise: Promise<Set<string>> | null = null;
  private static migrationChecked: boolean = false;

  private channel: MethodChannel | null = null;
  private appContext: common.Context | null = null;
  private readonly base64: util.Base64Helper = new util.Base64Helper();
  private readonly encoder: util.TextEncoder = new util.TextEncoder();
  private readonly decoder: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
  // 前台和无界面引擎各有插件实例。首写必须共用初始化任务，任一实例解绑都不能撤掉另一份的锁。
  private static readonly keyInitLocks: Map<string, Promise<void>> = new Map();
  private random: cryptoFramework.Random | null = null;

  /**
   * Classifies a legacy key strictly by key name when ownership does not
   * require inspecting plaintext (every vault key except the collided `state`).
   */
  static classifyLegacyKeyByName(rawKey: string): LegacyClassification {
    if (rawKey.startsWith('remembered_')) {
      return { targetNamespace: 'superxd_credentials', ambiguous: false };
    }
    if (rawKey.startsWith('password_') || rawKey.startsWith('cookies_')) {
      return { targetNamespace: 'superxd_chaoxing', ambiguous: false };
    }
    if (rawKey === 'session' || rawKey === 'station_linked' || rawKey === 'owner_tails') {
      return { targetNamespace: 'superxd_pdd', ambiguous: false };
    }
    if (rawKey === 'custom_server') {
      return { targetNamespace: 'superxd_panache', ambiguous: false };
    }
    if (rawKey === 'app_account' || rawKey.startsWith('account.')) {
      return { targetNamespace: 'superxd_account', ambiguous: false };
    }
    if (
      rawKey === 'legacyOwner' ||
      rawKey === 'identity' ||
      rawKey.startsWith('identity.') ||
      rawKey === 'nearby'
    ) {
      return { targetNamespace: 'superxd_social', ambiguous: false };
    }
    if (rawKey === 'state') {
      return { targetNamespace: null, ambiguous: true };
    }
    return { targetNamespace: DEFAULT_NAMESPACE, ambiguous: false };
  }

  /**
   * Returns a privacy-safe category label for diagnostics; never returns the
   * raw key (which may embed user phone numbers such as `password_<phone>`).
   */
  static keyCategoryOf(rawKey: string): string {
    if (rawKey.startsWith('remembered_')) {
      return 'remembered';
    }
    if (rawKey.startsWith('password_')) {
      return 'chaoxing_password';
    }
    if (rawKey.startsWith('cookies_')) {
      return 'chaoxing_cookies';
    }
    if (rawKey === 'session' || rawKey === 'station_linked' || rawKey === 'owner_tails') {
      return 'pdd';
    }
    if (rawKey === 'custom_server') {
      return 'panache';
    }
    if (rawKey === 'app_account' || rawKey.startsWith('account.')) {
      return 'account';
    }
    if (
      rawKey === 'legacyOwner' ||
      rawKey === 'identity' ||
      rawKey.startsWith('identity.') ||
      rawKey === 'nearby'
    ) {
      return 'social';
    }
    if (rawKey === 'state') {
      return 'state';
    }
    return 'other';
  }

  /**
   * Classifies a decrypted legacy entry `(rawKey, plaintext)` into its owning
   * isolated HUKS namespace.
   *
   * - Collided key `state` is discriminated deterministically by payload schema:
   *   `superxd_zhuli` stores `{ device: string, active, accounts }`, whereas
   *   `superxd_pangguai` stores `{ active, accounts }` without `device`.
   * - If `state` does not match either schema, returns `{ targetNamespace: null, ambiguous: true }`
   *   so it is never silently assigned to the wrong vault or dropped.
   * - Unknown non-collided keys fall back to `DEFAULT_NAMESPACE` under HUKS so
   *   default-option callers never lose data either.
   */
  static classifyLegacyEntry(rawKey: string, plaintext: string): LegacyClassification {
    const byName = SuperXdSecureStoragePlugin.classifyLegacyKeyByName(rawKey);
    if (!byName.ambiguous) {
      return byName;
    }
    if (rawKey === 'state') {
      try {
        const parsed = JSON.parse(plaintext) as Record<string, Object> | null;
        if (parsed !== null && typeof parsed === 'object' && !Array.isArray(parsed)) {
          const hasDevice = typeof parsed['device'] === 'string';
          const hasAccounts = Array.isArray(parsed['accounts']);
          if (hasDevice) {
            return { targetNamespace: 'superxd_zhuli', ambiguous: false };
          }
          if (hasAccounts) {
            return { targetNamespace: 'superxd_pangguai', ambiguous: false };
          }
        }
      } catch (_) {
      }
      return { targetNamespace: null, ambiguous: true };
    }
    return { targetNamespace: DEFAULT_NAMESPACE, ambiguous: false };
  }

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
        this.containsKeyValue(ctx, scope, rawKey).then((present: boolean) => {
          result.success(present);
        }).catch((err: Error) => {
          this.replyError(ctx, scope, result, 'CONTAINS_KEY_ERROR', err);
        });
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
        this.checkUpgradeStatus(ctx, scope).then((status: Map<string, Object>) => {
          result.success(status);
        }).catch((err: Error) => {
          result.success(this.buildUpgradeStatus(
            'unknown',
            'none',
            0,
            false,
            'Upgrade status could not be determined',
          ));
        });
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
      keyPrefix = this.defaultPrefixFor(namespace);
    }
    return { namespace, keyPrefix, resetOnError };
  }

  private defaultPrefixFor(namespace: string): string {
    return `sxd_ns_${namespace}`;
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

  // ==================== Legacy Upgrade Migration ====================

  private async ensureLegacyMigrated(ctx: common.Context, scope?: ResolvedScope, rawKey?: string): Promise<void> {
    if (SuperXdSecureStoragePlugin.migrationChecked) return;
    const task = SuperXdSecureStoragePlugin.migrationPromise ?? this.runLegacyMigration(ctx);
    SuperXdSecureStoragePlugin.migrationPromise = task;
    try {
      const pending = await task;
      // 只拦截本轮未落盘的条目，仍允许删除或以新凭据覆盖。
      if (scope && pending.size > 0) {
        const prefix = scope.namespace + ':';
        for (const key of pending) {
          if (rawKey === undefined ? key.startsWith(prefix) : key === prefix + rawKey) {
            throw new PendingMigrationError('legacy migration pending');
          }
        }
      }
    } finally {
      if (SuperXdSecureStoragePlugin.migrationPromise === task) {
        SuperXdSecureStoragePlugin.migrationPromise = null;
      }
    }
  }

  private collectLegacyEntries(ctx: common.Context): Array<LegacyEntry> {
    const out: Array<LegacyEntry> = [];
    try {
      const legacyStore = this.openStore(ctx, LEGACY_DATA_PREFS);
      const allObj = legacyStore.getAllSync() as Record<string, Object>;
      const keys = Object.keys(allObj);
      for (let i = 0; i < keys.length; i++) {
        const k = keys[i];
        if (!k.startsWith(LEGACY_PREFIX_WITH_SEP)) {
          continue;
        }
        const val = allObj[k];
        if (typeof val !== 'string') {
          continue;
        }
        const rawKey = k.substring(LEGACY_PREFIX_WITH_SEP.length);
        if (rawKey.length === 0) {
          continue;
        }
        out.push({ storedKey: k, rawKey, encodedValue: val });
      }
    } catch (err) {
      // 读取失败不能作为迁移完成的证据，尤其不能因此清掉已删除标记。
      hilog.warn(0x0000, TAG, 'collectLegacyEntries failed errType=%{public}s', this.errorKind(err as Object));
      throw err as Error;
    }
    return out;
  }

  private isKnownLegacyKeyAlg(alg: string): boolean {
    return alg === LEGACY_KEY_ALG_OAEP || alg === LEGACY_KEY_ALG_PKCS1;
  }

  private isKnownLegacyStorageAlg(alg: string): boolean {
    return alg === LEGACY_STORAGE_ALG_GCM || alg === LEGACY_STORAGE_ALG_CBC;
  }

  private rsaCipherSpecFor(keyAlg: string): string {
    return keyAlg === LEGACY_KEY_ALG_PKCS1
      ? 'RSA2048|PKCS1'
      : 'RSA2048|PKCS1_OAEP|SHA256|MGF1_SHA1';
  }

  private wrappedAesSlotFor(storageAlg: string): string {
    return storageAlg === LEGACY_STORAGE_ALG_CBC ? LEGACY_AES_CBC_SLOT : LEGACY_AES_GCM_SLOT;
  }

  /**
   * Read-only lookup and unwrap of legacy RSA+AES key material.
   * Never generates or writes keys to Preferences.
   */
  private resolveLegacyCipher(ctx: common.Context): LegacyCipherResolution {
    const legacyStore = this.openStore(ctx, LEGACY_DATA_PREFS);
    const savedKeyMarker = legacyStore.getSync(LEGACY_ALG_KEY_MARKER, '');
    const savedStorageMarker = legacyStore.getSync(LEGACY_ALG_STORAGE_MARKER, '');
    const hasKeyMarker = typeof savedKeyMarker === 'string' && savedKeyMarker.length > 0;
    const hasStorageMarker = typeof savedStorageMarker === 'string' && savedStorageMarker.length > 0;

    if (hasKeyMarker && !this.isKnownLegacyKeyAlg(savedKeyMarker as string)) {
      return {
        pair: null,
        errorReason: 'removedCipher',
        details: `Unrecognised legacy key algorithm marker: ${savedKeyMarker as string}`,
      };
    }
    if (hasStorageMarker && !this.isKnownLegacyStorageAlg(savedStorageMarker as string)) {
      return {
        pair: null,
        errorReason: 'removedCipher',
        details: `Unrecognised legacy storage algorithm marker: ${savedStorageMarker as string}`,
      };
    }

    const rsaPrefs = this.openStore(ctx, LEGACY_RSA_PREFS);
    const rawPri = rsaPrefs.getSync(LEGACY_RSA_PRI_KEY, '');
    if (typeof rawPri !== 'string' || rawPri.length === 0) {
      return {
        pair: null,
        errorReason: 'missingKeyMaterial',
        details: 'Legacy RSA private key is missing from FlutterSecureRSAKeyStorage.',
      };
    }

    let priKey: cryptoFramework.PriKey;
    try {
      const priBytes = this.base64.decodeSync(rawPri);
      const asyGen = cryptoFramework.createAsyKeyGenerator('RSA2048');
      const keyPair = asyGen.convertKeySync(null, { data: priBytes });
      priKey = keyPair.priKey;
    } catch (err) {
      return {
        pair: null,
        errorReason: 'decryptFailed',
        details: `Failed to load legacy RSA private key: ${(err as Error)?.message ?? String(err)}`,
      };
    }

    const candidates: Array<Array<string>> = [];
    if (hasKeyMarker && hasStorageMarker) {
      candidates.push([savedKeyMarker as string, savedStorageMarker as string]);
    } else if (hasKeyMarker) {
      candidates.push([savedKeyMarker as string, LEGACY_STORAGE_ALG_GCM]);
      candidates.push([savedKeyMarker as string, LEGACY_STORAGE_ALG_CBC]);
    } else if (hasStorageMarker) {
      candidates.push([LEGACY_KEY_ALG_OAEP, savedStorageMarker as string]);
      candidates.push([LEGACY_KEY_ALG_PKCS1, savedStorageMarker as string]);
    } else {
      // Upstream flutter_secure_storage_ohos defaults to OAEP+GCM on v11 and PKCS1+CBC on older builds
      // without always writing algorithm markers before the first re-encryption/deleteAll.
      candidates.push([LEGACY_KEY_ALG_OAEP, LEGACY_STORAGE_ALG_GCM]);
      candidates.push([LEGACY_KEY_ALG_PKCS1, LEGACY_STORAGE_ALG_CBC]);
      candidates.push([LEGACY_KEY_ALG_OAEP, LEGACY_STORAGE_ALG_CBC]);
      candidates.push([LEGACY_KEY_ALG_PKCS1, LEGACY_STORAGE_ALG_GCM]);
    }

    const keyPrefs = this.openStore(ctx, LEGACY_KEY_PREFS);
    let sawWrappedSlot = false;
    let lastErr = '';
    for (let i = 0; i < candidates.length; i++) {
      const keyAlg = candidates[i][0];
      const storageAlg = candidates[i][1];
      const slot = this.wrappedAesSlotFor(storageAlg);
      const rawWrapped = keyPrefs.getSync(slot, '');
      if (typeof rawWrapped !== 'string' || rawWrapped.length === 0) {
        continue;
      }
      sawWrappedSlot = true;
      try {
        const wrappedBytes = this.base64.decodeSync(rawWrapped);
        const rsaCipher = cryptoFramework.createCipher(this.rsaCipherSpecFor(keyAlg));
        rsaCipher.initSync(cryptoFramework.CryptoMode.DECRYPT_MODE, priKey, null);
        const unwrappedBlob = rsaCipher.doFinalSync({ data: wrappedBytes });
        const symGen = cryptoFramework.createSymKeyGenerator('AES128');
        const symKey = symGen.convertKeySync(unwrappedBlob);
        return {
          pair: { keyAlg, storageAlg, symKey },
          errorReason: 'none',
          details: `Resolved legacy cipher ${keyAlg}/${storageAlg}.`,
        };
      } catch (err) {
        lastErr = (err as Error)?.message ?? String(err);
      }
    }

    if (!sawWrappedSlot) {
      return {
        pair: null,
        errorReason: 'missingKeyMaterial',
        details: 'Legacy wrapped AES key slot is missing from FlutterSecureKeyStorage.',
      };
    }
    return {
      pair: null,
      errorReason: 'decryptFailed',
      details: `Failed to unwrap legacy AES key: ${lastErr}`,
    };
  }

  private decryptLegacyEntry(pair: LegacyCipherPair, encodedValue: string): string {
    if (encodedValue.length === 0) {
      return '';
    }
    const bytes = this.base64.decodeSync(encodedValue);
    if (pair.storageAlg === LEGACY_STORAGE_ALG_GCM) {
      if (bytes.length < LEGACY_GCM_TAG_BYTES + LEGACY_GCM_IV_BYTES) {
        throw new Error('Legacy GCM ciphertext too short');
      }
      const authTag = bytes.slice(0, LEGACY_GCM_TAG_BYTES);
      const ivEnd = LEGACY_GCM_TAG_BYTES + LEGACY_GCM_IV_BYTES;
      const iv = bytes.slice(LEGACY_GCM_TAG_BYTES, ivEnd);
      const cipherData = bytes.slice(ivEnd);
      const gcmSpec: cryptoFramework.GcmParamsSpec = {
        algName: 'GcmParamsSpec',
        iv: { data: iv },
        aad: { data: new Uint8Array([0, 0, 0, 0, 0, 0, 0, 0]) },
        authTag: { data: authTag },
      };
      const cipher = cryptoFramework.createCipher('AES128|GCM|NoPadding');
      cipher.initSync(cryptoFramework.CryptoMode.DECRYPT_MODE, pair.symKey, gcmSpec);
      const plainBytes = cipherData.length > 0
        ? cipher.updateSync({ data: cipherData }).data
        : new Uint8Array(0);
      cipher.doFinalSync(null);
      return plainBytes.length > 0 ? this.decodeUtf8(plainBytes) : '';
    }

    if (bytes.length <= LEGACY_CBC_IV_BYTES) {
      throw new Error('Legacy CBC ciphertext too short');
    }
    const iv = bytes.slice(0, LEGACY_CBC_IV_BYTES);
    const cipherData = bytes.slice(LEGACY_CBC_IV_BYTES);
    const ivSpec: cryptoFramework.IvParamsSpec = {
      algName: 'IvParamsSpec',
      iv: { data: iv },
    };
    const cipher = cryptoFramework.createCipher('AES128|CBC|PKCS7');
    cipher.initSync(cryptoFramework.CryptoMode.DECRYPT_MODE, pair.symKey, ivSpec);
    const plainBlob = cipher.doFinalSync({ data: cipherData });
    return plainBlob.data.length > 0 ? this.decodeUtf8(plainBlob.data) : '';
  }

  private errorKind(err: Object | null | undefined): string {
    if (err === null || err === undefined) {
      return 'unknown';
    }
    const code = (err as Record<string, Object>)['code'];
    if (typeof code === 'number' && Number.isSafeInteger(code)) {
      return `code_${code}`;
    }
    return 'Error';
  }

  private readDeletedStateNamespaces(meta: preferences.Preferences): Array<string> {
    const out: Array<string> = [];
    try {
      const raw = meta.getSync(META_LEGACY_DELETED_STATE_NS, '[]');
      if (typeof raw !== 'string' || raw.length === 0) {
        return out;
      }
      const parsed = JSON.parse(raw) as Array<Object>;
      if (Array.isArray(parsed)) {
        for (let i = 0; i < parsed.length; i++) {
          const item = parsed[i];
          if (typeof item === 'string' && item.length > 0 && !out.includes(item)) {
            out.push(item);
          }
        }
      }
    } catch (_) {
    }
    return out;
  }

  private async saveDeletedStateNamespaces(meta: preferences.Preferences, namespaces: Array<string>): Promise<void> {
    if (namespaces.length === 0) {
      meta.deleteSync(META_LEGACY_DELETED_STATE_NS);
    } else {
      meta.putSync(META_LEGACY_DELETED_STATE_NS, JSON.stringify(namespaces));
    }
    await meta.flush();
  }

  private isStateCollidedNamespace(namespace: string): boolean {
    return namespace === 'superxd_zhuli' || namespace === 'superxd_pangguai';
  }

  private async recordDeletedStateTombstone(ctx: common.Context, namespace: string): Promise<void> {
    if (!this.isStateCollidedNamespace(namespace)) {
      return;
    }
    const meta = this.openStore(ctx, META_PREFS);
    const list = this.readDeletedStateNamespaces(meta);
    if (!list.includes(namespace)) {
      list.push(namespace);
      await this.saveDeletedStateNamespaces(meta, list);
    }
  }

  private async clearDeletedStateTombstone(ctx: common.Context, namespace: string): Promise<void> {
    if (!this.isStateCollidedNamespace(namespace)) {
      return;
    }
    const meta = this.openStore(ctx, META_PREFS);
    const list = this.readDeletedStateNamespaces(meta);
    const next: Array<string> = [];
    for (let i = 0; i < list.length; i++) {
      if (list[i] !== namespace) {
        next.push(list[i]);
      }
    }
    if (next.length !== list.length) {
      await this.saveDeletedStateNamespaces(meta, next);
    }
  }

  private async finalizeLegacyCleanupIfEmpty(ctx: common.Context, legacyStore: preferences.Preferences): Promise<void> {
    const remaining = this.collectLegacyEntries(ctx);
    const meta = this.openStore(ctx, META_PREFS);
    if (meta.hasSync(META_UNMIGRATED_KEYS)) {
      meta.deleteSync(META_UNMIGRATED_KEYS);
    }
    if (remaining.length === 0) {
      legacyStore.deleteSync(LEGACY_ALG_KEY_MARKER);
      legacyStore.deleteSync(LEGACY_ALG_STORAGE_MARKER);
      await legacyStore.flush();
      meta.putSync(META_MIGRATION_DONE, true);
      meta.deleteSync(META_UNMIGRATED_COUNT);
      meta.deleteSync(META_LEGACY_DELETED_STATE_NS);
      await meta.flush();
      await this.cleanupLegacyKeyMaterial(ctx);
    } else {
      meta.putSync(META_MIGRATION_DONE, false);
      meta.putSync(META_UNMIGRATED_COUNT, remaining.length);
      await meta.flush();
    }
  }

  /**
   * Purges any unmigrated legacy copy belonging to `(scope.namespace, rawKey)`
   * so explicit deletion or overwrite can never resurrect stale credentials on
   * a subsequent restart after a transient migration failure.
   */
  private async purgeLegacyKeyForScope(
    ctx: common.Context,
    scope: ResolvedScope,
    rawKey: string,
    recordTombstoneIfUnreadable: boolean,
  ): Promise<boolean> {
    const legacyStore = this.openStore(ctx, LEGACY_DATA_PREFS);
    const legacyStoredKey = `${LEGACY_PREFIX_WITH_SEP}${rawKey}`;
    if (!legacyStore.hasSync(legacyStoredKey)) {
      return false;
    }

    const byName = SuperXdSecureStoragePlugin.classifyLegacyKeyByName(rawKey);
    let ownedByScope = false;
    let shouldTombstoneState = false;

    if (!byName.ambiguous) {
      ownedByScope = byName.targetNamespace === scope.namespace;
    } else if (rawKey === 'state' && this.isStateCollidedNamespace(scope.namespace)) {
      const encoded = legacyStore.getSync(legacyStoredKey, '');
      const resolved = this.resolveLegacyCipher(ctx);
      if (resolved.pair !== null && typeof encoded === 'string') {
        try {
          const plaintext = this.decryptLegacyEntry(resolved.pair, encoded);
          const cls = SuperXdSecureStoragePlugin.classifyLegacyEntry(rawKey, plaintext);
          if (!cls.ambiguous && cls.targetNamespace === scope.namespace) {
            ownedByScope = true;
          } else if (cls.ambiguous) {
            shouldTombstoneState = recordTombstoneIfUnreadable;
          }
        } catch (_) {
          shouldTombstoneState = recordTombstoneIfUnreadable;
        }
      } else {
        shouldTombstoneState = recordTombstoneIfUnreadable;
      }
    }

    if (shouldTombstoneState) {
      await this.recordDeletedStateTombstone(ctx, scope.namespace);
      const meta = this.openStore(ctx, META_PREFS);
      const deletedStateNs = this.readDeletedStateNamespaces(meta);
      if (deletedStateNs.includes('superxd_zhuli') && deletedStateNs.includes('superxd_pangguai')) {
        ownedByScope = true;
      }
    }

    if (!ownedByScope) {
      return false;
    }

    legacyStore.deleteSync(legacyStoredKey);
    await legacyStore.flush();
    await this.finalizeLegacyCleanupIfEmpty(ctx, legacyStore);
    return true;
  }

  /**
   * Purges all unmigrated legacy copies owned by `scope.namespace` during `deleteAll`.
   */
  private async purgeLegacyEntriesForScope(ctx: common.Context, scope: ResolvedScope): Promise<number> {
    const entries = this.collectLegacyEntries(ctx);
    if (entries.length === 0) {
      return 0;
    }
    const legacyStore = this.openStore(ctx, LEGACY_DATA_PREFS);
    let resolvedCache: LegacyCipherResolution | null = null;
    let removed = 0;

    for (let i = 0; i < entries.length; i++) {
      const entry = entries[i];
      const byName = SuperXdSecureStoragePlugin.classifyLegacyKeyByName(entry.rawKey);
      let ownedByScope = false;
      let shouldTombstoneState = false;

      if (!byName.ambiguous) {
        ownedByScope = byName.targetNamespace === scope.namespace;
      } else if (entry.rawKey === 'state' && this.isStateCollidedNamespace(scope.namespace)) {
        if (resolvedCache === null) {
          resolvedCache = this.resolveLegacyCipher(ctx);
        }
        if (resolvedCache.pair !== null) {
          try {
            const plaintext = this.decryptLegacyEntry(resolvedCache.pair, entry.encodedValue);
            const cls = SuperXdSecureStoragePlugin.classifyLegacyEntry(entry.rawKey, plaintext);
            if (!cls.ambiguous && cls.targetNamespace === scope.namespace) {
              ownedByScope = true;
            } else if (cls.ambiguous) {
              shouldTombstoneState = true;
            }
          } catch (_) {
            shouldTombstoneState = true;
          }
        } else {
          shouldTombstoneState = true;
        }
      }

      if (shouldTombstoneState) {
        await this.recordDeletedStateTombstone(ctx, scope.namespace);
        const meta = this.openStore(ctx, META_PREFS);
        const deletedStateNs = this.readDeletedStateNamespaces(meta);
        if (deletedStateNs.includes('superxd_zhuli') && deletedStateNs.includes('superxd_pangguai')) {
          ownedByScope = true;
        }
      }

      if (ownedByScope) {
        legacyStore.deleteSync(entry.storedKey);
        removed += 1;
      }
    }

    if (removed > 0) {
      await legacyStore.flush();
      await this.finalizeLegacyCleanupIfEmpty(ctx, legacyStore);
    }
    return removed;
  }

  private async runLegacyMigration(ctx: common.Context): Promise<Set<string>> {
    const pending = new Set<string>();
    const meta = this.openStore(ctx, META_PREFS);
    const entries = this.collectLegacyEntries(ctx);
    if (entries.length === 0) {
      if (
        meta.getSync(META_MIGRATION_DONE, false) !== true ||
        meta.hasSync(META_UNMIGRATED_KEYS) ||
        meta.hasSync(META_UNMIGRATED_COUNT)
      ) {
        meta.putSync(META_MIGRATION_DONE, true);
        meta.deleteSync(META_UNMIGRATED_KEYS);
        meta.deleteSync(META_UNMIGRATED_COUNT);
        meta.deleteSync(META_LEGACY_DELETED_STATE_NS);
        await meta.flush();
      }
      SuperXdSecureStoragePlugin.migrationChecked = true;
      return pending;
    }

    const resolved = this.resolveLegacyCipher(ctx);
    if (resolved.pair === null) {
      hilog.warn(
        0x0000,
        TAG,
        'legacy migration deferred entries=%{public}d reason=%{public}s',
        entries.length,
        resolved.errorReason,
      );
      meta.putSync(META_MIGRATION_DONE, false);
      meta.deleteSync(META_UNMIGRATED_KEYS);
      meta.putSync(META_UNMIGRATED_COUNT, entries.length);
      await meta.flush();
      // Keep migrationChecked=true for this process to avoid looping on every read
      // when key material is genuinely absent; checkUpgradeStatus still reads disk directly.
      SuperXdSecureStoragePlugin.migrationChecked = true;
      return pending;
    }

    const legacyStore = this.openStore(ctx, LEGACY_DATA_PREFS);
    const deletedStateNs = this.readDeletedStateNamespaces(meta);
    let remainingCount = 0;
    let migratedCount = 0;
    let skippedExistingCount = 0;
    let purgedDeletedCount = 0;
    let decryptFailedCount = 0;
    let ambiguousCount = 0;
    let writeFailedCount = 0;
    let legacyDirty = false;

    for (let i = 0; i < entries.length; i++) {
      const entry = entries[i];
      const category = SuperXdSecureStoragePlugin.keyCategoryOf(entry.rawKey);
      let plaintext: string;
      try {
        plaintext = this.decryptLegacyEntry(resolved.pair, entry.encodedValue);
      } catch (err) {
        hilog.warn(
          0x0000,
          TAG,
          'legacy decrypt failed category=%{public}s errType=%{public}s',
          category,
          this.errorKind(err as Object),
        );
        decryptFailedCount += 1;
        remainingCount += 1;
        continue;
      }

      const classification = SuperXdSecureStoragePlugin.classifyLegacyEntry(entry.rawKey, plaintext);
      if (classification.ambiguous || classification.targetNamespace === null) {
        hilog.warn(0x0000, TAG, 'legacy entry ambiguous category=%{public}s kept untouched', category);
        ambiguousCount += 1;
        remainingCount += 1;
        continue;
      }

      const targetNs = classification.targetNamespace;
      if (entry.rawKey === 'state' && deletedStateNs.includes(targetNs)) {
        // Explicit delete was recorded while legacy `state` was previously unreadable:
        // drop the stale legacy copy instead of resurrecting it.
        legacyStore.deleteSync(entry.storedKey);
        legacyDirty = true;
        purgedDeletedCount += 1;
        continue;
      }

      const targetScope: ResolvedScope = {
        namespace: targetNs,
        keyPrefix: this.defaultPrefixFor(targetNs),
        resetOnError: false,
      };
      const targetStoredKey = this.prefixedKey(targetScope, entry.rawKey);
      const targetStore = this.openStore(ctx, targetNs);

      try {
        if (targetStore.hasSync(targetStoredKey)) {
          // Newer HUKS value already exists in target namespace: preserve newer value
          // and remove the stale legacy copy.
          // 上一轮 put 成功但 flush 失败时，内存可见不等于磁盘可恢复。
          await targetStore.flush();
          skippedExistingCount += 1;
        } else {
          const encrypted = await this.encrypt(targetNs, targetStoredKey, plaintext);
          await targetStore.put(targetStoredKey, encrypted);
          await targetStore.flush();
          migratedCount += 1;
        }
        legacyStore.deleteSync(entry.storedKey);
        legacyDirty = true;
      } catch (err) {
        hilog.warn(
          0x0000,
          TAG,
          'legacy write failed category=%{public}s target=%{public}s errType=%{public}s',
          category,
          targetNs,
          this.errorKind(err as Object),
        );
        pending.add(targetNs + ':' + entry.rawKey);
        writeFailedCount += 1;
        remainingCount += 1;
      }
    }

    if (legacyDirty) {
      if (remainingCount === 0) {
        legacyStore.deleteSync(LEGACY_ALG_KEY_MARKER);
        legacyStore.deleteSync(LEGACY_ALG_STORAGE_MARKER);
      }
      await legacyStore.flush();
    }

    meta.deleteSync(META_UNMIGRATED_KEYS);
    if (remainingCount === 0) {
      meta.putSync(META_MIGRATION_DONE, true);
      meta.deleteSync(META_UNMIGRATED_COUNT);
      meta.deleteSync(META_LEGACY_DELETED_STATE_NS);
      await meta.flush();
      await this.cleanupLegacyKeyMaterial(ctx);
      hilog.info(
        0x0000,
        TAG,
        'legacy migration completed migrated=%{public}d preservedNewer=%{public}d purgedDeleted=%{public}d',
        migratedCount,
        skippedExistingCount,
        purgedDeletedCount,
      );
    } else {
      meta.putSync(META_MIGRATION_DONE, false);
      meta.putSync(META_UNMIGRATED_COUNT, remainingCount);
      await meta.flush();
      hilog.warn(
        0x0000,
        TAG,
        'legacy migration partial migrated=%{public}d preservedNewer=%{public}d purgedDeleted=%{public}d remaining=%{public}d decryptFailed=%{public}d ambiguous=%{public}d writeFailed=%{public}d',
        migratedCount,
        skippedExistingCount,
        purgedDeletedCount,
        remainingCount,
        decryptFailedCount,
        ambiguousCount,
        writeFailedCount,
      );
    }
    SuperXdSecureStoragePlugin.migrationChecked = pending.size === 0;
    return pending;
  }

  private async cleanupLegacyKeyMaterial(ctx: common.Context): Promise<void> {
    try {
      const keyPrefs = this.openStore(ctx, LEGACY_KEY_PREFS);
      let keyDirty = false;
      if (keyPrefs.hasSync(LEGACY_AES_GCM_SLOT)) {
        keyPrefs.deleteSync(LEGACY_AES_GCM_SLOT);
        keyDirty = true;
      }
      if (keyPrefs.hasSync(LEGACY_AES_CBC_SLOT)) {
        keyPrefs.deleteSync(LEGACY_AES_CBC_SLOT);
        keyDirty = true;
      }
      if (keyDirty) {
        await keyPrefs.flush();
      }
    } catch (_) {
    }
    try {
      const rsaPrefs = this.openStore(ctx, LEGACY_RSA_PREFS);
      let rsaDirty = false;
      if (rsaPrefs.hasSync(LEGACY_RSA_PUB_KEY)) {
        rsaPrefs.deleteSync(LEGACY_RSA_PUB_KEY);
        rsaDirty = true;
      }
      if (rsaPrefs.hasSync(LEGACY_RSA_PRI_KEY)) {
        rsaPrefs.deleteSync(LEGACY_RSA_PRI_KEY);
        rsaDirty = true;
      }
      if (rsaDirty) {
        await rsaPrefs.flush();
      }
    } catch (_) {
    }
  }

  /**
   * Strictly read-only upgrade status check aligned with
   * `SecureStorageUpgradeStatus.fromMap` in `flutter_secure_storage_platform_interface`.
   * Never writes, migrates, generates keys, or deletes entries.
   */
  private async checkUpgradeStatus(ctx: common.Context, scope: ResolvedScope): Promise<Map<string, Object>> {
    const legacyEntries = this.collectLegacyEntries(ctx);
    if (legacyEntries.length > 0) {
      const resolved = this.resolveLegacyCipher(ctx);
      if (resolved.pair === null) {
        return this.buildUpgradeStatus(
          'legacyDataUnreadable',
          resolved.errorReason,
          legacyEntries.length,
          false,
          resolved.details,
        );
      }

      const meta = this.openStore(ctx, META_PREFS);
      const deletedStateNs = this.readDeletedStateNamespaces(meta);
      let decryptFailCount = 0;
      let ambiguousCount = 0;
      let matchingScopeCount = 0;
      let activeLegacyCount = 0;
      for (let i = 0; i < legacyEntries.length; i++) {
        const entry = legacyEntries[i];
        try {
          const plaintext = this.decryptLegacyEntry(resolved.pair, entry.encodedValue);
          const cls = SuperXdSecureStoragePlugin.classifyLegacyEntry(entry.rawKey, plaintext);
          if (cls.ambiguous || cls.targetNamespace === null) {
            ambiguousCount += 1;
          } else if (entry.rawKey === 'state' && deletedStateNs.includes(cls.targetNamespace)) {
            // Tombstoned state entry awaiting cleanup; do not report as pending recovery.
            continue;
          } else {
            activeLegacyCount += 1;
            if (cls.targetNamespace === scope.namespace) {
              matchingScopeCount += 1;
            }
          }
        } catch (_) {
          decryptFailCount += 1;
        }
      }

      if (decryptFailCount > 0) {
        return this.buildUpgradeStatus(
          'legacyDataUnreadable',
          'decryptFailed',
          decryptFailCount,
          false,
          `${decryptFailCount} legacy entry(s) failed to decrypt and remain unmigrated.`,
        );
      }
      if (ambiguousCount > 0) {
        return this.buildUpgradeStatus(
          'unknown',
          'none',
          ambiguousCount,
          false,
          `${ambiguousCount} legacy collided entry(s) could not be unambiguously mapped to a vault.`,
        );
      }
      const pendingCount = matchingScopeCount > 0 ? matchingScopeCount : activeLegacyCount;
      if (matchingScopeCount > 0 || (scope.namespace === DEFAULT_NAMESPACE && activeLegacyCount > 0)) {
        return this.buildUpgradeStatus(
          'ok',
          'pendingNamespaceRecovery',
          pendingCount,
          false,
          `${activeLegacyCount} readable legacy entry(s) pending automatic HUKS namespace migration.`,
        );
      }
    }

    const store = this.openStore(ctx, scope.namespace);
    const allObj = store.getAllSync() as Record<string, Object>;
    const prefixWithSep = `${scope.keyPrefix}_`;
    const keys = Object.keys(allObj);
    let entryCount = 0;
    let sampleKey: string | null = null;
    let sampleVal: string | null = null;
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i];
      if (!k.startsWith(prefixWithSep)) {
        continue;
      }
      const raw = allObj[k];
      if (typeof raw === 'string' && raw.length > 0) {
        entryCount += 1;
        if (sampleKey === null) {
          sampleKey = k;
          sampleVal = raw;
        }
      }
    }

    if (entryCount === 0) {
      try {
        const meta = this.openStore(ctx, META_PREFS);
        const discardedKey = `${META_DISCARDED_PREFIX}${scope.namespace}`;
        const discarded = meta.getSync(discardedKey, 0);
        if (typeof discarded === 'number' && discarded > 0) {
          return this.buildUpgradeStatus(
            'legacyDataDiscarded',
            'decryptFailed',
            discarded,
            false,
            `${discarded} unreadable entry(s) in ${scope.namespace} were previously discarded via resetOnError.`,
          );
        }
      } catch (_) {
      }
      return this.buildUpgradeStatus('ok', 'none', 0, false, 'No stored data.');
    }

    const alias = this.keyAliasFor(scope.namespace);
    // isKeyItemExist 对不存在的别名抛出 12000011，hasKeyItem 才能区分不存在和查询异常。
    if (!await huks.hasKeyItem(alias, { properties: [] })) {
      return this.buildUpgradeStatus(
        'legacyDataUnreadable',
        'missingKeyMaterial',
        entryCount,
        scope.resetOnError,
        `HUKS key alias ${alias} is missing for ${entryCount} stored entry(s).`,
      );
    }

    if (sampleKey !== null && sampleVal !== null) {
      try {
        await this.decrypt(scope.namespace, sampleKey, sampleVal);
      } catch (err) {
        return this.buildUpgradeStatus(
          'legacyDataUnreadable',
          'decryptFailed',
          entryCount,
          scope.resetOnError,
          `Sample entry failed HUKS decryption: ${(err as Error)?.message ?? String(err)}`,
        );
      }
    }

    return this.buildUpgradeStatus('ok', 'none', entryCount, false, 'Stored data is readable.');
  }

  private buildUpgradeStatus(
    state: string,
    reason: string,
    entryCount: number,
    willDiscardOnNextAccess: boolean,
    details: string,
  ): Map<string, Object> {
    const status = new Map<string, Object>();
    status.set('state', state);
    status.set('reason', reason);
    status.set('entryCount', entryCount);
    status.set('willDiscardOnNextAccess', willDiscardOnNextAccess);
    status.set('details', details);
    return status;
  }

  // ==================== HUKS AES-256-GCM Storage ====================

  private async ensureKey(alias: string): Promise<void> {
    const existingLock = SuperXdSecureStoragePlugin.keyInitLocks.get(alias);
    if (existingLock !== undefined) {
      return existingLock;
    }
    const promise = this.ensureKeyInternal(alias);
    SuperXdSecureStoragePlugin.keyInitLocks.set(alias, promise);
    try {
      await promise;
    } finally {
      if (SuperXdSecureStoragePlugin.keyInitLocks.get(alias) === promise) {
        SuperXdSecureStoragePlugin.keyInitLocks.delete(alias);
      }
    }
  }

  private async ensureKeyInternal(alias: string): Promise<void> {
    const emptyOpts: huks.HuksOptions = { properties: [] };
    // 查询失败时不能推断系统里没有密钥。只有明确返回 false 才允许创建。
    if (await huks.hasKeyItem(alias, emptyOpts)) {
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
    // API 20 起由 HUKS 同时保护其他运行时与进程，避免首次写入覆盖已有密钥。
    if (deviceInfo.sdkApiVersion >= 20) {
      genProperties.push({ tag: huks.HuksTag.HUKS_TAG_KEY_OVERRIDE, value: false });
    }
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
    await this.ensureLegacyMigrated(ctx);
    const storedKey = this.prefixedKey(scope, rawKey);
    const encrypted = await this.encrypt(scope.namespace, storedKey, value);
    const store = this.openStore(ctx, scope.namespace);
    await store.put(storedKey, encrypted);
    await store.flush();
    if (rawKey === 'state') {
      await this.clearDeletedStateTombstone(ctx, scope.namespace);
    }
    try {
      await this.purgeLegacyKeyForScope(ctx, scope, rawKey, false);
    } catch (err) {
      hilog.warn(0x0000, TAG, 'legacy purge after write skipped ns=%{public}s errType=%{public}s', scope.namespace, this.errorKind(err as Object));
    }
    this.clearDiscardedMarker(ctx, scope.namespace);
  }

  private async readValue(ctx: common.Context, scope: ResolvedScope, rawKey: string): Promise<string | null> {
    await this.ensureLegacyMigrated(ctx, scope, rawKey);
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

  private async containsKeyValue(ctx: common.Context, scope: ResolvedScope, rawKey: string): Promise<boolean> {
    await this.ensureLegacyMigrated(ctx, scope, rawKey);
    const store = this.openStore(ctx, scope.namespace);
    return store.hasSync(this.prefixedKey(scope, rawKey));
  }

  private async readAllValues(ctx: common.Context, scope: ResolvedScope): Promise<Map<string, string>> {
    await this.ensureLegacyMigrated(ctx, scope);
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
    await this.ensureLegacyMigrated(ctx);
    const storedKey = this.prefixedKey(scope, rawKey);
    const store = this.openStore(ctx, scope.namespace);
    if (store.hasSync(storedKey)) {
      await store.delete(storedKey);
      await store.flush();
    }
    await this.purgeLegacyKeyForScope(ctx, scope, rawKey, true);
  }

  private async deleteAllValues(ctx: common.Context, scope: ResolvedScope): Promise<number> {
    await this.ensureLegacyMigrated(ctx);
    const store = this.openStore(ctx, scope.namespace);
    const allObj = store.getAllSync() as Record<string, Object>;
    const prefixWithSep = `${scope.keyPrefix}_`;
    const keys = Object.keys(allObj);
    let deletedCount = 0;
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i];
      if (k.startsWith(prefixWithSep)) {
        store.deleteSync(k);
        deletedCount += 1;
      }
    }
    if (deletedCount > 0) {
      await store.flush();
    }
    const purgedLegacy = await this.purgeLegacyEntriesForScope(ctx, scope);
    return deletedCount + purgedLegacy;
  }

  private clearDiscardedMarker(ctx: common.Context, namespace: string): void {
    try {
      const meta = this.openStore(ctx, META_PREFS);
      const key = `${META_DISCARDED_PREFIX}${namespace}`;
      if (meta.hasSync(key)) {
        meta.deleteSync(key);
        meta.flush();
      }
    } catch (_) {
    }
  }

  private replyError(
    ctx: common.Context,
    scope: ResolvedScope,
    result: MethodResult,
    code: string,
    err: Error,
  ): void {
    hilog.warn(0x0000, TAG, '%{public}s ns=%{public}s errType=%{public}s', code, scope.namespace, this.errorKind(err));
    if (scope.resetOnError && !(err instanceof PendingMigrationError)) {
      this.deleteAllValues(ctx, scope).then((deletedCount: number) => {
        if (deletedCount > 0) {
          try {
            const meta = this.openStore(ctx, META_PREFS);
            meta.putSync(`${META_DISCARDED_PREFIX}${scope.namespace}`, deletedCount);
            meta.flush();
          } catch (_) {
          }
        }
        result.success('Data has been reset');
      }).catch((resetErr: Error) => {
        result.error('RESET_ERROR', 'resetOnError deleteAll failed', null);
      });
      return;
    }
    result.error(code, this.errorKind(err), null);
  }
}
