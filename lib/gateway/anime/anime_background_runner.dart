import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:superxd/domain/anime_maintenance_models.dart';
import 'package:superxd/domain/background_task.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/course_occurrence.dart';
import 'package:superxd/domain/interruption.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/domain/week.dart';
import 'package:superxd/gateway/anime/anime_bangumi_client.dart';
import 'package:superxd/local/anime_maintenance_store.dart';
import 'package:superxd/local/anime_workspace.dart';

typedef AnimeMaintenanceGate = ({bool Function() enabled, void Function() dispose});

final class AnimeBackgroundRunner implements BackgroundTaskRunner {
  AnimeBackgroundRunner({
    required this.support,
    required this.network,
    required this.enabled,
    required this.onWifi,
    required this.timetable,
    required this.notify,
    this.openGate,
    this.onChecked,
    this.client,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final Directory support;
  final NetworkPolicy network;
  final bool Function() enabled;
  final Future<bool> Function() onWifi;
  final Future<CampusTimetable> Function() timetable;
  final Future<AnimeNoticeResult> Function(int count, {bool Function()? keepGoing}) notify;
  final Future<AnimeMaintenanceGate> Function()? openGate;
  final Future<void> Function()? onChecked;
  final DateTime Function() _now;
  final http.Client? client;

  static const batchSize = 12;
  bool _running = false;
  int _generation = 0;
  _CheckOwner? _active;

  @override
  BackgroundConsumerId get consumer => BackgroundConsumerId.animeMaintenance;
  @override
  Duration get minimumBudget => const Duration(seconds: 5);

  @override
  void cancel() {
    _generation++;
    _active?.cancel();
  }

  @override
  Future<void> runIfDue({
    required DateTime deadline,
    required bool Function() keepGoing,
    required BackgroundOwnershipCoordinator ownership,
  }) async {
    final generation = _generation;
    bool active() =>
        generation == _generation &&
        !ownership.released &&
        keepGoing() &&
        _now().isBefore(deadline) &&
        network.allows(NetworkService.animeAuto) &&
        network.allows(NetworkService.animeBrowse);
    if (_running || !active() || deadline.difference(_now()) < minimumBudget) return;
    _running = true;
    AnimeMaintenanceGate? opened;
    try {
      final store = AnimeMaintenanceStore(support);
      final old = await store.snapshot();
      final prefs = old.preferences;
      final startedAt = _now().toUtc();
      if (!active() || !prefs.due(startedAt)) return;
      opened = await openGate?.call();
      final gate = opened?.enabled ?? enabled;
      if (!active() || !gate()) return;
      final classes = prefs.respectQuietHours ? (await timetable()).items : const <CourseOccurrence>[];
      bool Function()? pageCurrent;
      bool proceed() =>
          active() && gate() && (pageCurrent?.call() ?? true) && classQuietUntil(_now().toUtc(), classes) == null;
      if (!proceed() || prefs.wifiOnly && !await onWifi() || !proceed()) return;
      final owner = await ownership.openResource(() async {
        final workspace = await openAnimeWorkspace(support);
        try {
          final saved = await workspace.loadSettings();
          final settings = AnimeBangumiClient.restoredSettings(saved);
          final bangumi = AnimeBangumiClient(
            client: client,
            hostMode: settings.bangumiHostMode,
            mirror: settings.bangumiMirror,
            pinnedApiCandidate: settings.bangumiPinnedApiCandidate,
            showNsfw: settings.showNsfw,
            onBeforeRequest: () async {
              if (!proceed() || prefs.wifiOnly && !await onWifi() ||
                  (await store.snapshot()).revision != old.revision || !proceed()) {
                return false;
              }
              // 维护与前台各持一个客户端。用户切回仅官方后，旧请求不得再向镜像回退。
              final current = await workspace.loadSettings();
              return current.catalogConfiguration == saved.catalogConfiguration && proceed();
            },
          );
          return _CheckOwner(workspace, bangumi, saved.catalogConfiguration);
        } catch (_) {
          await workspace.close();
          rethrow;
        }
      });
      if (owner == null || !proceed()) return;
      _active = owner;
      var configValid = true;
      bool keepGoing() => configValid && proceed();
      Future<bool> checkConfig() async {
        if (!keepGoing()) {
          configValid = false;
          owner.cancel();
          return false;
        }
        final current = await owner.workspace.loadSettings();
        if (current.catalogConfiguration != owner.catalogConfiguration || !proceed()) {
          configValid = false;
          owner.cancel();
          return false;
        }
        return true;
      }
      final page = await owner.workspace.watchingBangumiPage(old.cursor, batchSize + 1);
      pageCurrent = page.current;
      final aired = Map.of(old.aired);
      // 只在有当天正片时查询，每轮共享一次。缺少明确时刻的当天分集留到次日。
      late final calendar = owner.bangumi.fetchCurrentCalendar();
      Future<bool> airedToday(int id, DateTime local) async {
        final day = (await calendar)[local.weekday];
        final time = day?.where((item) => item.id == id).firstOrNull?.airTime;
        final minutes = time == null ? null : clockMinutes(time);
        return minutes != null && local.hour * 60 + local.minute >= minutes;
      }

      var cursor = '';
      var count = 0;
      var checked = 0;
      for (final key in page.keys.take(batchSize)) {
        if (!await checkConfig()) return;
        // 预留写盘和通知时间，慢请求不应吞掉本轮已完成的进度。
        final budget = deadline.difference(_now()) - const Duration(seconds: 2);
        if (budget <= Duration.zero) {
          if (checked == 0) return;
          break;
        }
        final id = int.parse(key.substring(4));
        try {
          final next = await _watermark(owner.bangumi, id, airedToday).timeout(budget);
          if (!await checkConfig()) return;
          final last = aired.remove(key);
          if (last != null && next > last) count++;
          aired[key] = last != null && last > next ? last : next;
          if (aired.length > AnimeMaintenanceStore.limit) aired.remove(aired.keys.first);
        } on TimeoutException {
          owner.cancel();
          if (!keepGoing() || checked == 0) return;
          break;
        } on AnimeGatewayException catch (error, stack) {
          if (!keepGoing() || error.code == AnimeGatewayError.denied || error.code == AnimeGatewayError.cancelled) return;
          campusLog('[Anime] action=check_episodes errorType=${error.code.name}\n$stack');
          if (error.statusCode != 404 && error.code != AnimeGatewayError.invalidResponse) {
            cursor = key;
            break;
          }
        }
        cursor = key;
        checked++;
      }
      if (!await checkConfig()) return;
      final next = AnimeCheckState(
        prefs.copyWith(lastCheckedAt: startedAt),
        cursor: checked == page.keys.length ? '' : cursor,
        aired: aired,
      );
      final committed = await store.commit(
        old,
        next,
        keepGoing,
        verify: checkConfig,
        notify: count > 0 ? () => notify(count, keepGoing: keepGoing) : null,
      );
      if (committed && keepGoing()) await onChecked?.call();
    } finally {
      _active = null;
      _running = false;
      opened?.dispose();
    }
  }

  /// 仅按正片的有效放送日计入。长篇取末页，不按条目预报总集数提前通知。
  Future<int> _watermark(
    AnimeBangumiClient client,
    int id,
    Future<bool> Function(int id, DateTime local) airedToday,
  ) async {
    final first = await client.fetchEpisodes(id, type: 0);
    final total = first.total;
    final episodes = total != null && total > 100
        ? first.followedBy(await client.fetchEpisodes(id, type: 0, offset: total - 100))
        : first;
    final local = campusInstant(_now());
    final today = formatCampusDate(local);
    var mark = 0;
    for (final episode in episodes) {
      if (episode.kind != AnimeBangumiEpisodeKind.normal || episode.airdate.compareTo(today) > 0) continue;
      try {
        parseIsoDate(episode.airdate);
      } on FormatException {
        continue;
      }
      if (episode.id > 0x7fffffff) continue;
      if (episode.airdate == today && !await airedToday(id, local)) continue;
      final candidate = int.parse(episode.airdate.replaceAll('-', '')) * 0x80000000 + episode.id;
      if (candidate > mark) mark = candidate;
    }
    return mark;
  }
}

final class _CheckOwner implements BackgroundResourceOwner {
  _CheckOwner(this.workspace, this.bangumi, this.catalogConfiguration);
  final AnimeWorkspace workspace;
  final AnimeBangumiClient bangumi;
  final Object catalogConfiguration;
  @override
  void cancel() => bangumi.cancelPending();
  @override
  Future<void> release() async {
    bangumi.close();
    await workspace.close();
  }
}
