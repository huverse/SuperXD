class AccountIdentity {
  const AccountIdentity({required this.source, required this.loginId});
  final String source;
  final String loginId;
}

// 账号身份和学校表单共用：保留 base path，规范 scheme/主机/默认端口和末尾斜线。
String normalizeEduOrigin(String value) {
  final source = Uri.parse(value.trim()).normalizePath();
  if ((source.scheme != 'http' && source.scheme != 'https') ||
      source.host.isEmpty ||
      source.userInfo.isNotEmpty ||
      source.hasQuery ||
      source.hasFragment) {
    throw ArgumentError('教务来源必须是无凭据、查询或片段的 HTTP(S) base URL');
  }
  final basePath = source.path.replaceFirst(RegExp(r'/+$'), '');
  return '${source.origin}$basePath';
}

AccountIdentity normalizeAccountIdentity(AccountIdentity identity) {
  final source = normalizeEduOrigin(identity.source);
  final loginId = identity.loginId.trim();
  if (loginId.isEmpty) throw ArgumentError('必须使用教务确认的非空账号');
  return AccountIdentity(source: source, loginId: loginId);
}

class LegacyImportState {
  const LegacyImportState({
    required this.available,
    this.deferred = false,
    this.resumable = false,
  });
  final bool available;
  final bool deferred;
  final bool resumable;
}

class LegacyImportReport {
  const LegacyImportReport({
    required this.imported,
    required this.skipped,
    this.alreadyImported = false,
  });
  final int imported;
  final int skipped;
  final bool alreadyImported;
}
