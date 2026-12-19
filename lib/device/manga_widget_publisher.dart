import 'dart:convert';

import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_widget.dart';

/// 复用鸿蒙桌面卡片通道，只发布漫画快照，不读写教务账号。
final class MangaWidgetPublisher implements MangaWidgetPort {
  const MangaWidgetPublisher();

  static const _channel = MethodChannel('superxd/course_widget');

  @override
  Future<void> publish(MangaWidgetSnapshot snapshot) async {
    if (!campusIsOhos) return;
    try {
      await _channel.invokeMethod<void>('publishManga', {'snapshot': jsonEncode(snapshot.toJson())});
    } on MissingPluginException {
      // 不含 FormKit 的宿主不发布桌面卡片。
    }
  }

  @override
  Future<bool> openFormManager() async {
    if (!campusIsOhos) return false;
    try {
      return await _channel.invokeMethod<bool>('openMangaFormManager') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (error, stack) {
      campusLog('[MangaWidget] action=open errorType=${error.runtimeType}\n$stack');
      return false;
    }
  }
}
