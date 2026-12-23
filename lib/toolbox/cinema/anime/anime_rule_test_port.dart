import 'package:superxd/domain/anime_kazumi_rule.dart';

/// 仅用于当前草稿。每个请求都由用户确认目标来源和方法，工作区还须复核
/// 联网策略、静态来源、允许的请求头和真实对端。测试不安装规则或授予执行权限。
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
