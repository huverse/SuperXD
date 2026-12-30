import 'dart:async';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_plugin_models.dart';
import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';

// [人工决策-2026-12-24 17:20:00] 所有插件中心入口共用固定指纹。系统链接不得改写内置的签名身份。
const _centerFingerprint = kOfficialPluginHubPinnedKeyHex;

Future<AnimeExtensionRepoPreview> inspectAnimeRepository(AnimeService service, AnimeAddRepoLink link) {
  final center = link.url == service.ports.officialCenter;
  if (center && link.fingerprint != null && link.fingerprint != _centerFingerprint) {
    throw const FormatException('插件中心指纹不符');
  }
  return service.ports.extensions!.inspectExtensionRepo(
    link.url,
    expectedFingerprint: center ? _centerFingerprint : link.fingerprint,
  );
}

/// 指纹取自解码后的 Ed25519 公钥字节，不能对编码文本取摘要。
String animeRepoFingerprint(String publicKey) {
  final bytes = tryDecodeBase64UrlNoPad(publicKey, length: 32);
  if (bytes == null) throw const FormatException('公钥格式无效');
  final digest = sha256.convert(bytes).toString();
  return [for (var i = 0; i < digest.length; i += 8) digest.substring(i, i + 8)].join(' ');
}

Future<AnimeExtensionRepoPreview?> showAnimeAddRepoSheet(
  BuildContext context,
  AnimeService service, {
  AnimeAddRepoLink? link,
}) => service.pushSheet<AnimeExtensionRepoPreview>(context, (_) => _AddRepoSheet(service, link));

/// 移除时引擎默认保留、停用并分离已安装版本。连带卸载需要用户单独选中。
Future<bool?> confirmAnimeRepoRemoval(
  BuildContext context,
  AnimeService service,
  AnimePluginRepo repo,
  List<String> names,
) async {
  if (repo.trust == AnimeExtensionTrust.officialSigned) return null;
  if (names.isEmpty) {
    final confirmed = await showCampusConfirm(
      context,
      title: '移除${repo.name}？',
      message: '此后不再检查这个仓库的更新。',
      action: '移除',
      destructive: true,
    );
    return confirmed ? false : null;
  }
  var uninstall = false;
  return service.pushSheet<bool>(
    context,
    (sheet) => CampusSheetPanel(
      child: AnimeContent(
        width: AnimeWidth.list,
        child: StatefulBuilder(
          builder: (context, change) => SingleChildScrollView(
            padding: const EdgeInsets.all(CampusGap.large),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: CampusGap.medium,
              children: [
                Text('移除${repo.name}？', style: Theme.of(context).textTheme.titleLarge),
                Text('影响 ${names.length} 个番源'),
                Text(names.join('、')),
                CampusSegmented<bool>(
                  values: const [false, true],
                  label: (remove) => remove ? '一起卸载' : '保留番源',
                  selected: uninstall,
                  onSelected: (value) => change(() => uninstall = value),
                ),
                Text(uninstall ? '卸载以上番源，删除本机版本和授权。' : '番源会停用，不再更新，待审版本会移除。'),
                FilledButton.icon(
                  style: campusDestructive,
                  onPressed: () => Navigator.pop(sheet, uninstall),
                  icon: const CampusIcon(CampusIcons.delete),
                  label: Text(uninstall ? '移除并卸载' : '移除'),
                ),
                TextButton.icon(
                  onPressed: () => Navigator.maybePop(sheet),
                  icon: const CampusIcon(CampusIcons.close),
                  label: const Text('取消'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

// [人工决策-2026-12-24 17:20:00] 只收目录地址。验签预览读取签名者，深链可预填指纹，信任由用户单次授予。
class _AddRepoSheet extends StatefulWidget {
  const _AddRepoSheet(this.service, this.link);

  final AnimeService service;
  final AnimeAddRepoLink? link;

  @override
  State<_AddRepoSheet> createState() => _AddRepoSheetState();
}

class _AddRepoSheetState extends State<_AddRepoSheet> {
  final _url = TextEditingController();
  AnimeExtensionRepoPreview? _preview;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (widget.link != null) unawaited(_inspect());
  }

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _inspect() async {
    if (_busy) return;
    if (_preview != null) return;
    final raw = _url.text.trim();
    final link =
        widget.link ??
        (raw.length > 2048
            ? null
            : parseAnimeAddRepoLink(
                Uri(scheme: 'superxd-plugins', host: 'add-repo', queryParameters: {'module': 'anime', 'url': raw}),
              ));
    if (link == null) {
      setState(() => _error = '请填写无查询参数的公网 HTTPS 目录地址');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final preview = await inspectAnimeRepository(widget.service, link);
      if (!mounted) return;
      _preview = preview;
    } catch (error, stack) {
      campusLog('[AnimeExtensions] action=inspect errorType=${error.runtimeType}\n$stack');
      _error = link.fingerprint == null ? '读取失败，请核对地址、签名和网络' : '读取失败，请核对指纹、签名和网络';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final link = widget.link;
    final preview = _preview;
    final text = Theme.of(context).textTheme;
    return CampusSheetPanel(
      initialMaxFraction: .78,
      child: AnimeContent(
        width: AnimeWidth.form,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(CampusGap.large),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: CampusGap.medium,
            children: [
              Row(
                children: [
                  Expanded(child: Text('添加签名仓库', style: text.titleLarge)),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.maybePop(context),
                    icon: const CampusIcon(CampusIcons.close),
                  ),
                ],
              ),
              if (link != null) ...[
                Text(link.url.toString(), textDirection: TextDirection.ltr),
                if (link.fingerprint case final fingerprint?)
                  Text('链接中的 SHA-256 指纹\n$fingerprint', textDirection: TextDirection.ltr),
              ] else
                Padding(
                  padding: EdgeInsets.only(top: campusFieldGap(context)),
                  child: TextField(
                    controller: _url,
                    enabled: !_busy,
                    textDirection: TextDirection.ltr,
                    autocorrect: false,
                    enableSuggestions: false,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.done,
                    decoration: const InputDecoration(labelText: '目录 URL', hintText: 'https://'),
                    onChanged: (_) => setState(() {
                      _preview = null;
                      _error = null;
                    }),
                    onSubmitted: (_) => _inspect(),
                  ),
                ),
              if (_error case final error?) Text(error),
              if (preview == null)
                FilledButton.icon(
                  onPressed: _busy
                      ? null
                      : () {
                          FocusScope.of(context).unfocus();
                          unawaited(_inspect());
                        },
                  icon: _busy
                      ? const CampusProgressRing(size: 20, child: SizedBox.shrink())
                      : const CampusIcon(CampusIcons.privacy),
                  label: Text(_busy ? '正在验签' : '核对指纹'),
                )
              else ...[
                Text(preview.repo.name, style: text.titleMedium),
                DotSeparatedText('目录 v${preview.version} · ${preview.pluginCount} 个扩展'),
                if (preview.repo.pinnedPublicKey case final key?) ...[
                  if (link?.fingerprint == null)
                    Text('SHA-256 公钥指纹\n${animeRepoFingerprint(key)}')
                  else
                    const Text('公钥指纹与链接一致'),
                  const Text('请通过独立渠道核对指纹，添加后固定此公钥。'),
                ] else
                  const Text('已通过内置公钥验签'),
                FilledButton.icon(
                  onPressed: () => Navigator.pop(context, preview),
                  icon: const CampusIcon(CampusIcons.check),
                  label: const Text('确认添加'),
                ),
              ],
              TextButton.icon(
                onPressed: () => Navigator.maybePop(context),
                icon: const CampusIcon(CampusIcons.close),
                label: const Text('取消'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
