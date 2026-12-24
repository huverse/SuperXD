import 'dart:io';

import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/toolbox/toolbox_models.dart';

// [人工决策-2026-12-24 17:20:00] 公网媒体和作品链接允许 HTTP 与非标准端口。
// 仍拒绝凭据、本机和内网。要求 HTTPS 或标准端口的调用方可单独收紧。
Uri toolboxPublicUrl(
  String value, {
  bool httpsOnly = false,
  bool anyPort = true,
}) {
  if (value.length > 8192) throw const ToolboxException('链接过长');
  final uri = Uri.tryParse(value.trim());
  if (uri == null ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      !(httpsOnly
          ? uri.scheme == 'https'
          : const {'http', 'https'}.contains(uri.scheme)) ||
      (uri.hasPort && (!anyPort || !_validPort(uri)))) {
    throw const ToolboxException('请使用公开的网页链接');
  }
  final host = uri.host.toLowerCase().replaceAll(RegExp(r'\.$'), '');
  final address = InternetAddress.tryParse(host);
  if ((address == null && !host.contains('.')) ||
      host == 'localhost' ||
      host.endsWith('.localhost') ||
      host.endsWith('.local') ||
      host.endsWith('.internal') ||
      (address != null && !campusPublicAddress(address))) {
    throw const ToolboxException('不支持本机或内网地址');
  }
  return uri.removeFragment();
}

bool _validPort(Uri uri) {
  try {
    final port = uri.port;
    return port > 0 && port <= 65535;
  } on FormatException {
    // Uri.tryParse 可能把超长数字端口留到读取时才解析。
    return false;
  }
}

Uri shortVideoInput(String value) {
  if (value.length > 8192) throw const ToolboxException('分享内容过长，请只粘贴作品链接');
  final links = RegExp(r'''https?://[^\s<>"'，。！；、（）]+''', caseSensitive: false)
      .allMatches(value)
      .map(
        (match) => match.group(0)!.replaceFirst(RegExp(r'[)\]}>.,!;]+$'), ''),
      )
      .toSet();
  if (links.length != 1) {
    throw ToolboxException(links.isEmpty ? '请粘贴一个作品链接' : '请只保留一个作品链接');
  }
  return toolboxPublicUrl(links.single);
}
