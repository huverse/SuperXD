import 'dart:async';

import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';

enum OhosDropKind { text, link, file }

class OhosDropPayload {
  const OhosDropPayload({required this.kind, this.text, this.path, this.mimeType});

  final OhosDropKind kind;
  final String? text;
  final String? path;
  final String? mimeType;

  static OhosDropPayload? decode(Object? value) {
    if (value is! Map) return null;
    if (value['kind'] == 'file') {
      final path = value['path'];
      if (path is! String || !path.startsWith('/') || !RegExp(r'/ohos_drop/[\w.-]+$').hasMatch(path) || path.split('/').contains('..')) return null;
      final mime = value['mimeType'];
      return OhosDropPayload(kind: OhosDropKind.file, path: path, mimeType: mime is String ? mime : null);
    }
    final text = value['text'];
    if (text is! String || text.length > 4096 || text.trim().isEmpty || RegExp(r'[\x00-\x1f\x7f-\x9f]').hasMatch(text)) return null;
    return switch (value['kind']) {
      'text' => OhosDropPayload(kind: OhosDropKind.text, text: text),
      'link' => OhosDropPayload(kind: OhosDropKind.link, text: text),
      _ => null,
    };
  }
}

enum OhosDropTarget { shortVideo, document, image, text, file }

// 只用于提示。用户主动粘贴后，工具仍按自己的规则校验链接和授权。
OhosDropTarget classifyOhosDrop(OhosDropPayload payload) {
  if (payload.kind == OhosDropKind.file) {
    final path = (payload.path ?? '').toLowerCase();
    if (RegExp(r'\.(txt|md|docx|pdf|rtf)$').hasMatch(path)) return OhosDropTarget.document;
    if (payload.mimeType?.startsWith('image/') == true || RegExp(r'\.(jpe?g|png|gif|webp|heic|bmp)$').hasMatch(path)) return OhosDropTarget.image;
    return OhosDropTarget.file;
  }
  final links = RegExp(r'https?://[^\s<>，。！；、（）]+', caseSensitive: false).allMatches(payload.text ?? '');
  if (links.length == 1) {
    final uri = Uri.tryParse(links.single.group(0)!);
    const domains = {'douyin.com', 'iesdouyin.com', 'kuaishou.com', 'gifshow.com', 'xiaohongshu.com', 'xhslink.com', 'bilibili.com', 'b23.tv', 'tiktok.com'};
    if (uri != null && uri.userInfo.isEmpty && !uri.hasPort && uri.path.length > 1 &&
        domains.any((domain) => uri.host == domain || uri.host.endsWith('.$domain'))) {
      return OhosDropTarget.shortVideo;
    }
  }
  return OhosDropTarget.text;
}

class OhosDropBridge {
  static const _channel = MethodChannel('superxd/ohos_drop');
  static final _events = StreamController<OhosDropPayload>.broadcast(
    onListen: () => _channel.setMethodCallHandler(_receive),
    onCancel: () => _channel.setMethodCallHandler(null),
  );

  static Future<void> _receive(MethodCall call) async {
    if (call.method != 'onDrop') return;
    final payload = OhosDropPayload.decode(call.arguments);
    if (payload != null) _events.add(payload);
  }

  Stream<OhosDropPayload> get drops => campusIsOhos ? _events.stream : const Stream.empty();

  Future<OhosDropPayload?> takePending() async {
    if (!campusIsOhos) return null;
    try {
      return OhosDropPayload.decode(await _channel.invokeMethod<Object>('takePending').timeout(const Duration(seconds: 3)));
    } catch (error, stack) {
      campusLog('[OhosDrop] action=pending errorType=${error.runtimeType}\n$stack');
      return null;
    }
  }
}
