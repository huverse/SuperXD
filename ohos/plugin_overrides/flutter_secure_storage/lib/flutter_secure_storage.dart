import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage_ohos/flutter_secure_storage_ohos.dart' as ohos;
import 'package:flutter_secure_storage_ohos/flutter_secure_storage_ohos.dart'
    show
        AndroidOptions,
        AppleOptions,
        IOSOptions,
        LinuxOptions,
        MacOsOptions,
        OhosOptions,
        SecureStorageUpgradeStatus,
        WebOptions,
        WindowsOptions;

export 'package:flutter_secure_storage_ohos/flutter_secure_storage_ohos.dart'
    hide FlutterSecureStorage;

/// Derives namespace-isolated [OhosOptions] from the caller's [AndroidOptions]
/// and [AppleOptions] whenever an explicit [OhosOptions] was not provided.
///
/// SuperXD's cross-platform vaults configure per-module isolation via
/// `AndroidOptions(storageNamespace: ..., resetOnError: false)` and
/// `IOSOptions(accountName: ...)`. Mapping those directly into
/// `OhosOptions(sharedPreferencesName, preferencesKeyPrefix, resetOnError)`
/// prevents vaults (such as zhuli, pangguai, credentials, account, and social)
/// from colliding on the default store or wiping each other during `deleteAll()`.
@visibleForTesting
OhosOptions deriveOhosSecureStorageOptions({
  required AndroidOptions aOptions,
  required AppleOptions iOptions,
  OhosOptions? explicit,
}) {
  if (explicit != null) {
    return explicit;
  }
  final aMap = aOptions.toMap();
  final iMap = iOptions.toMap();
  final androidNamespace = aOptions.storageNamespace?.trim() ?? '';
  final iosAccount = (iMap['accountName'] ?? '').trim();
  final namespace = androidNamespace.isNotEmpty
      ? androidNamespace
      : (iosAccount.isNotEmpty ? iosAccount : 'FlutterSecureStorage');
  final customPrefix = aOptions.preferencesKeyPrefix?.trim() ?? '';
  final prefix = customPrefix.isNotEmpty
      ? '${namespace}_$customPrefix'
      : 'sxd_ns_$namespace';
  final resetOnError = aMap['resetOnError'] == 'true';
  return OhosOptions(
    resetOnError: resetOnError,
    sharedPreferencesName: namespace,
    preferencesKeyPrefix: prefix,
  );
}

/// Drop-in HarmonyOS override of [ohos.FlutterSecureStorage] that enforces
/// per-namespace storage isolation on OHOS using the existing Android/iOS
/// namespace configuration without changing root `pubspec.yaml` or call sites.
class FlutterSecureStorage extends ohos.FlutterSecureStorage {
  const FlutterSecureStorage({
    super.iOptions = IOSOptions.defaultOptions,
    super.aOptions = AndroidOptions.defaultOptions,
    OhosOptions? ohOptions,
    super.lOptions = LinuxOptions.defaultOptions,
    super.wOptions = WindowsOptions.defaultOptions,
    super.webOptions = WebOptions.defaultOptions,
    super.mOptions = MacOsOptions.defaultOptions,
  })  : _explicitOhOptions = ohOptions,
        super(ohOptions: ohOptions ?? OhosOptions.defaultOptions);

  final OhosOptions? _explicitOhOptions;

  OhosOptions _resolveOhos({
    AndroidOptions? aOptions,
    AppleOptions? iOptions,
    OhosOptions? ohOptions,
  }) =>
      deriveOhosSecureStorageOptions(
        aOptions: aOptions ?? this.aOptions,
        iOptions: iOptions ?? this.iOptions,
        explicit: ohOptions ?? _explicitOhOptions,
      );

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    OhosOptions? ohOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) =>
      super.write(
        key: key,
        value: value,
        iOptions: iOptions,
        aOptions: aOptions,
        ohOptions: _resolveOhos(
          aOptions: aOptions,
          iOptions: iOptions,
          ohOptions: ohOptions,
        ),
        lOptions: lOptions,
        webOptions: webOptions,
        mOptions: mOptions,
        wOptions: wOptions,
      );

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    OhosOptions? ohOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) =>
      super.read(
        key: key,
        iOptions: iOptions,
        aOptions: aOptions,
        ohOptions: _resolveOhos(
          aOptions: aOptions,
          iOptions: iOptions,
          ohOptions: ohOptions,
        ),
        lOptions: lOptions,
        webOptions: webOptions,
        mOptions: mOptions,
        wOptions: wOptions,
      );

  @override
  Future<bool> containsKey({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    OhosOptions? ohOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) =>
      super.containsKey(
        key: key,
        iOptions: iOptions,
        aOptions: aOptions,
        ohOptions: _resolveOhos(
          aOptions: aOptions,
          iOptions: iOptions,
          ohOptions: ohOptions,
        ),
        lOptions: lOptions,
        webOptions: webOptions,
        mOptions: mOptions,
        wOptions: wOptions,
      );

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    OhosOptions? ohOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) =>
      super.delete(
        key: key,
        iOptions: iOptions,
        aOptions: aOptions,
        ohOptions: _resolveOhos(
          aOptions: aOptions,
          iOptions: iOptions,
          ohOptions: ohOptions,
        ),
        lOptions: lOptions,
        webOptions: webOptions,
        mOptions: mOptions,
        wOptions: wOptions,
      );

  @override
  Future<Map<String, String>> readAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    OhosOptions? ohOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) =>
      super.readAll(
        iOptions: iOptions,
        aOptions: aOptions,
        ohOptions: _resolveOhos(
          aOptions: aOptions,
          iOptions: iOptions,
          ohOptions: ohOptions,
        ),
        lOptions: lOptions,
        webOptions: webOptions,
        mOptions: mOptions,
        wOptions: wOptions,
      );

  @override
  Future<void> deleteAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    OhosOptions? ohOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) =>
      super.deleteAll(
        iOptions: iOptions,
        aOptions: aOptions,
        ohOptions: _resolveOhos(
          aOptions: aOptions,
          iOptions: iOptions,
          ohOptions: ohOptions,
        ),
        lOptions: lOptions,
        webOptions: webOptions,
        mOptions: mOptions,
        wOptions: wOptions,
      );

  @override
  Future<SecureStorageUpgradeStatus> checkUpgradeStatus({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    OhosOptions? ohOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) =>
      super.checkUpgradeStatus(
        iOptions: iOptions,
        aOptions: aOptions,
        ohOptions: _resolveOhos(
          aOptions: aOptions,
          iOptions: iOptions,
          ohOptions: ohOptions,
        ),
        lOptions: lOptions,
        webOptions: webOptions,
        mOptions: mOptions,
        wOptions: wOptions,
      );

  @visibleForTesting
  static void setMockInitialValues(Map<String, String> values) =>
      ohos.FlutterSecureStorage.setMockInitialValues(values);
}
