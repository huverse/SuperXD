import 'package:flutter/widgets.dart';

import 'package:superxd/toolbox/cinema/cinema_models.dart';
import 'package:superxd/toolbox/cinema/cinema_rule.dart';
import 'package:superxd/toolbox/cinema/cinema_service.dart';

// [人工决策-2026-12-24 17:20:00] 普通影院沿用首次启动同意。搜索、续播、选集和换源直接使用验签规则，
// 不再按来源、主机或境外转发单独询问。保留搜索页和播放器的调用接口，不写入授权记录。
Future<bool> askCinemaConsent(BuildContext context, CinemaService service, List<CinemaRule> rules, {required String action}) async => context.mounted;

// 播放页仍按此类型区分用户拒绝和片源出错。现在取选集不会抛出此异常。
abstract interface class CinemaConsentDeclined implements CinemaRuleException {}

// 无弹窗等待，不需要调用 onAgreed 重置播放器的首帧计时。
Future<List<CinemaRoad>> cinemaChapters(BuildContext context, CinemaService service, CinemaRule rule, String source, {bool fresh = false, Future<void>? cancel, (DateTime, List<CinemaRoad>)? carried, VoidCallback? onAgreed}) =>
    service.chapters(rule, source, fresh: fresh, cancel: cancel, carried: carried);
