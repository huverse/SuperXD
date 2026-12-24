import 'dart:async';

import 'package:superxd/domain/anime_kazumi_rule.dart';

/// 本机样本沿用线上解析器的隔离线程和中止机制，不读取已安装来源或发送请求。
typedef AnimeRuleSampleRunner = Future<T> Function<I, T extends Object>(
  I input,
  T Function(I) parse, {
  required Completer<void> cancel,
  required Duration timeout,
});

/// 仅用于当前草稿。用户主动测试后由工作区核对联网策略、来源、请求头和对端。
/// 测试不安装规则或授予执行权限。
abstract interface class AnimeRuleTestPort {
  Future<AnimeRuleSearchResult> testSearch(
    AnimeKazumiRule rule,
    String keyword,
    Future<void> cancel,
  );

  Future<AnimeRuleChaptersResult> testChapters(
    AnimeKazumiRule rule,
    String sourceRef,
    Future<void> cancel,
  );
}
