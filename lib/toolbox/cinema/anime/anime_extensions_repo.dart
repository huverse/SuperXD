import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_plugin_models.dart';
import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';

final class AnimeRepoSubmission {
  const AnimeRepoSubmission({required this.repo, required this.keyId});

  final AnimePluginRepo repo;
  final String keyId;
}

/// 指纹取自解码后的 Ed25519 公钥字节，不能对编码文本取摘要。
String animeRepoFingerprint(String publicKey) {
  final bytes = tryDecodeBase64UrlNoPad(publicKey, length: 32);
  if (bytes == null) throw const FormatException('公钥格式无效');
  final digest = sha256.convert(bytes).toString();
  return [for (var i = 0; i < digest.length; i += 8) digest.substring(i, i + 8)].join(' ');
}

Future<AnimeRepoSubmission?> showAnimeAddRepoSheet(
  BuildContext context,
  AnimeService service, {
  AnimeAddRepoLink? link,
}) => service.pushSheet<AnimeRepoSubmission>(context, (_) => _AddRepoSheet(link));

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

class _AddRepoSheet extends StatefulWidget {
  const _AddRepoSheet(this.link);
  final AnimeAddRepoLink? link;

  @override
  State<_AddRepoSheet> createState() => _AddRepoSheetState();
}

class _AddRepoSheetState extends State<_AddRepoSheet> {
  static final _repoPattern = RegExp(r'^[a-zA-Z0-9_-]+(?:\.[a-zA-Z0-9_-]+)*$');
  static final _keyPattern = RegExp(r'^[a-z0-9][a-z0-9._-]{0,31}$');
  final _id = TextEditingController();
  late final _url = TextEditingController(text: widget.link?.url.toString());
  final _keyId = TextEditingController();
  final _key = TextEditingController();
  bool _thirdParty = true;

  @override
  void dispose() {
    _id.dispose();
    _url.dispose();
    _keyId.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    final id = _id.text.trim();
    final keyId = _thirdParty ? _keyId.text.trim() : '';
    final key = _thirdParty ? _key.text.trim() : null;
    final raw = _url.text.trim();
    if (id.length > 96 || !_repoPattern.hasMatch(id)) {
      showCampusToast(context, '请核对仓库 ID');
      return;
    }
    if (_thirdParty && !_keyPattern.hasMatch(keyId)) {
      showCampusToast(context, '请核对密钥 ID');
      return;
    }
    if (key != null && tryDecodeBase64UrlNoPad(key, length: 32) == null) {
      showCampusToast(context, '请填写无填充的 Base64url 格式 Ed25519 公钥');
      return;
    }
    final expected = widget.link?.fingerprint;
    if (expected != null && (key == null || animeRepoFingerprint(key).replaceAll(' ', '').toUpperCase() != expected)) {
      showCampusToast(context, '公钥指纹与链接不符');
      return;
    }

    final AnimePluginRepo repo;
    try {
      // 拒绝 URI 规范化会抹去的空用户和反斜杠。目录只接受不含凭据、查询或片段的公开地址。
      if (raw.length > 2048 || RegExp(r'[\x00-\x20\x7f\\]|^https://[^/?#]*@', caseSensitive: false).hasMatch(raw)) {
        throw const FormatException();
      }
      repo = AnimePluginRepo(
        repoId: id,
        name: id,
        url: Uri.parse(raw),
        updatedAt: DateTime.now().toUtc(),
        trust: key == null ? AnimeExtensionTrust.officialSigned : AnimeExtensionTrust.thirdPartyPinned,
        pinnedPublicKey: key,
        enabled: true,
      );
    } on FormatException {
      showCampusToast(context, '请填写无查询参数的公网 HTTPS 目录地址');
      return;
    }

    // 只交回用户刚刚核对的身份。取消后保留输入，可重新修改再核对。
    final confirmed = await showCampusConfirm(
      context,
      title: key == null ? '使用官方签名？' : '信任第三方仓库？',
      message: [
        '仓库 $id',
        repo.url.toString(),
        if (key == null)
          '将使用内置公钥验证目录签名。'
        else ...[
          '密钥 ID  $keyId',
          'Ed25519 公钥指纹（SHA-256）',
          animeRepoFingerprint(key),
          '请通过独立渠道核对指纹。添加后将固定此公钥。',
        ],
      ].join('\n'),
      action: '确认添加',
    );
    if (confirmed && mounted && ModalRoute.isCurrentOf(context) == true) {
      Navigator.pop(context, AnimeRepoSubmission(repo: repo, keyId: keyId));
    }
  }

  Widget _field(TextEditingController controller, String label, {String? hint, bool last = false}) => Padding(
    padding: EdgeInsets.only(top: campusFieldGap(context)),
    child: TextField(
      controller: controller,
      readOnly: controller == _url && widget.link != null,
      textDirection: TextDirection.ltr,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: controller == _url ? TextInputType.url : TextInputType.text,
      textInputAction: last ? TextInputAction.done : TextInputAction.next,
      decoration: InputDecoration(labelText: label, hintText: hint),
    ),
  );

  @override
  Widget build(BuildContext context) => CampusSheetPanel(
    initialMaxFraction: .78,
    child: AnimeContent(
      width: AnimeWidth.form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.tight, CampusGap.small, CampusGap.small),
            child: Row(
              children: [
                Expanded(child: Text('添加签名仓库', style: Theme.of(context).textTheme.titleLarge)),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.maybePop(context),
                  icon: const CampusIcon(CampusIcons.close),
                ),
              ],
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.link?.fingerprint case final fingerprint?)
                    Text('链接中的 SHA-256 指纹\n$fingerprint')
                  else
                    CampusSegmented<bool>(
                      values: const [true, false],
                      label: (thirdParty) => thirdParty ? '第三方' : '官方',
                      selected: _thirdParty,
                      onSelected: (thirdParty) => setState(() => _thirdParty = thirdParty),
                    ),
                  _field(_id, '仓库 ID'),
                  _field(_url, '目录 URL', hint: 'https://', last: !_thirdParty),
                  if (_thirdParty) ...[
                    _field(_keyId, '密钥 ID'),
                    _field(_key, 'Ed25519 公钥', hint: 'Base64url 无填充', last: true),
                  ],
                  const SizedBox(height: CampusGap.large),
                  FilledButton.icon(
                    onPressed: _submit,
                    icon: const CampusIcon(CampusIcons.privacy),
                    label: Text(_thirdParty ? '核对指纹' : '核对仓库'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
