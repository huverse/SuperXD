import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:go_router/go_router.dart';

import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/page/conversation_page.dart';
import 'package:superxd/page/friend_add_page.dart';
import 'package:superxd/page/nearby_page.dart';
import 'package:superxd/page/section_pages.dart';
import 'package:superxd/page/social_dialogs.dart';
import 'package:superxd/social/invite_code.dart';
import 'package:superxd/social/nearby_service.dart';
import 'package:superxd/social/social_service.dart';
import 'package:superxd/social/social_store.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/campus_animated_list.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_refresh.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';

// 消息页：私信。私信是功能性的：只有好友之间的分享卡片，没有文字聊天。
// [人工决策-2026-10-19 17:55:48] 去掉还没接入的「通知」分段，消息页只放私信，等真有通知来源再加回（用户选定：一直空着的入口像功能坏了）。
class MessagePage extends StatefulWidget {
  const MessagePage({super.key, this.social, this.nearby, this.gateway, this.openVideo, this.openMangaList, this.openAnimeList, this.openAnimeInvite, this.openAccount, this.scan = scanInviteWithCamera});
  // 为空表示本次运行未接入私信（测试或未配置中转服务）。
  final SocialService? social;
  // 面对面私信（蓝牙，人工决策见 social/nearby_service.dart）：不用中转与应用账号，顶栏右侧一个入口，私信什么状态都在。
  final NearbyService? nearby;
  // 没登录应用账号时去登录（推入应用账号页）。
  final void Function(BuildContext context)? openAccount;
  final CampusGateway? gateway;
  final VideoOpener? openVideo;
  final MangaListOpener? openMangaList;
  final AnimeListOpener? openAnimeList;
  final AnimeInviteOpener? openAnimeInvite;
  final InviteScanner scan;
  @override
  State<MessagePage> createState() => _MessagePageState();
}

class _MessagePageState extends State<MessagePage> {
  bool _visible = false;
  Duration? _lastAutoRefreshAt;

  SocialService get _social => widget.social!;

  // 分支重新可见时拉一次信箱并核对好友列表（被对方解除的标出来）；平时的新消息由服务的前台长轮询送达。
  // 等候切栏与返回转场落定并节流自动刷新，避免底栏快速来回拖滑时中途切过的消息分支叠发网络请求。
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.valuesOf(context).enabled;
    // 刷新会同步通知监听者，不能在构建期间发起，放到这一帧之后。
    if (visible && !_visible && widget.social != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await waitForCampusRouteSettle(context);
        if (!mounted || !TickerMode.valuesOf(context).enabled) return;
        final stamp = SchedulerBinding.instance.currentSystemFrameTimeStamp;
        if (_lastAutoRefreshAt != null &&
            stamp > Duration.zero &&
            stamp >= _lastAutoRefreshAt! &&
            stamp - _lastAutoRefreshAt! < const Duration(seconds: 30)) {
          return;
        }
        _lastAutoRefreshAt = stamp;
        await _refresh(reconcile: true);
      });
    }
    _visible = visible;
  }

  Future<void> _refresh({bool reconcile = false, bool report = false}) async {
    await _social.refresh(reconcile: reconcile);
    if (report && mounted && _social.refreshError != null) showCampusToast(context, socialErrorText(_social.refreshError));
  }

  // 从会话、添加好友返回时刷新一次：期间可能有新消息或新好友。
  Future<void> _open(String friendId) async {
    await Navigator.of(context, rootNavigator: true).push(CampusPageRoute<void>(
      name: 'ConversationPage',
      builder: (_) => ConversationPage(social: _social, friendId: friendId, gateway: widget.gateway, openVideo: widget.openVideo, openMangaList: widget.openMangaList, openAnimeList: widget.openAnimeList, openAnimeInvite: widget.openAnimeInvite),
    ));
    if (mounted) await _refresh();
  }

  Future<void> _add() async {
    final friendId = await Navigator.of(context, rootNavigator: true).push<String>(CampusPageRoute(name: 'FriendAddPage', builder: (_) => FriendAddPage(social: _social, scan: widget.scan)));
    if (!mounted) return;
    if (friendId != null) {
      await _open(friendId);
    } else {
      await _refresh();
    }
  }

  Future<void> _more(BuildContext anchor) async {
    final action = await showCampusMenu<String>(anchor, items: const [
      CampusMenuItem(value: 'rename', label: '修改昵称', icon: CampusIcons.edit),
      CampusMenuItem(value: 'disable', label: '关闭私信', icon: CampusIcons.logout, destructive: true),
    ]);
    if (!mounted) return;
    switch (action) {
      case 'rename':
        final nickname = await showSocialTextInput(context, title: '修改昵称', initial: _social.profile?.nickname ?? '', hint: '昵称（对之后添加的好友生效）', maxLength: nicknameMaxLength, action: '保存', validate: _nicknameError);
        if (nickname != null) await _social.rename(nickname);
      case 'disable':
        // 长文案：关闭私信的删除确认。
        final confirmed = await showCampusConfirm(context, title: '关闭私信？', message: '将删除本设备的私信身份、全部好友与会话，服务器上的好友关系和待收消息一并删除，无法恢复。', action: '关闭并删除', destructive: true);
        if (!confirmed || !mounted) return;
        try {
          await showCampusWaiting(context, label: '正在关闭私信', operation: _social.disable);
        } catch (error, stack) {
          campusLog('[MessagePage] action=disable errorType=${error.runtimeType}\n$stack');
          if (mounted) await showCampusNotice(context, socialErrorText(error is SocialException ? error.code : null));
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final social = widget.social;
    final nearby = widget.nearby;
    return Column(children: [
      SectionTitleBar(title: '消息', trailing: nearby == null ? null : CampusGlassCircleButton(
        label: '面对面',
        size: 44,
        icon: const CampusIcon(CampusIcons.nearby),
        onPressed: () => Navigator.of(context, rootNavigator: true).push(CampusPageRoute<void>(
          name: 'NearbyPage',
          builder: (_) => NearbyPage(
            nearby: nearby,
            gateway: widget.gateway,
            openVideo: widget.openVideo,
            openMangaList: widget.openMangaList,
            openAnimeList: widget.openAnimeList,
            openAnimeInvite: widget.openAnimeInvite,
          ),
        )),
      )),
      Expanded(child: social == null
          ? const _CenteredText('当前版本未配置私信服务')
          : ListenableBuilder(listenable: social, builder: (context, _) => switch (social.status) {
              SocialStatus.loading => const Center(child: CampusLoading(label: '读取私信')),
              SocialStatus.unavailable => const _CenteredText('当前版本未配置私信服务'),
              SocialStatus.failed => _SocialNotice(title: '私信暂时连不上', action: '重试', icon: CampusIcons.sync, onPressed: () => unawaited(social.reopen())),
              SocialStatus.signedOut => _SocialNotice(title: '登录应用账号后使用私信', action: '去登录', icon: CampusIcons.login, onPressed: switch (widget.openAccount) {
                final open? => () => open(context),
                null => null,
              }),
              // 仅本机模式（人工决策见 domain/network_policy.dart 的 11-16 22:24:59 那条）：经中转的私信停着，去应用账号页切回联网。
              SocialStatus.offline => _SocialNotice(title: '仅本机时不经服务器收发私信', action: '改为联网', icon: CampusIcons.sync, onPressed: switch (widget.openAccount) {
                final open? => () => open(context),
                null => null,
              }),
              SocialStatus.elsewhere => _SocialNotice(title: '私信在另一台手机上', action: '在这台手机上使用', icon: CampusIcons.phone, onPressed: () => unawaited(takeOverSocial(context, social))),
              SocialStatus.disabled => _SocialSetup(social: social),
              SocialStatus.ready => _FriendList(social: social, onOpen: _open, onAdd: _add, onMore: _more, onRefresh: () => _refresh(reconcile: true, report: true)),
            })),
    ]);
  }
}

String? _nicknameError(String value) => validNickname(value) ? null : '昵称为 1–$nicknameMaxLength 个字';

// 在这台手机上接管这个应用账号的私信（人工决策见 social/social_service.dart）：先确认，写明另一台停用、好友会看到、记录不过来。
Future<void> takeOverSocial(BuildContext context, SocialService social) async {
  // 长文案：接管确认（人工决策见 social/social_service.dart）。
  final confirmed = await showCampusConfirm(context, title: '在这台手机上使用私信？', message: '另一台手机上的私信会停用，好友会看到你换了设备。那台手机上的聊天记录和还没收到的消息不会过来。', action: '使用');
  if (!confirmed || !context.mounted) return;
  try {
    await showCampusWaiting(context, label: '正在接管', operation: social.takeOver);
  } catch (error, stack) {
    campusLog('[MessagePage] action=take_over errorType=${error.runtimeType}\n$stack');
    if (context.mounted) await showCampusNotice(context, socialErrorText(error is SocialException ? error.code : null));
  }
}

// 私信用不了时的一张卡：一句状态加一个按钮（去登录、接管、重试）。
class _SocialNotice extends StatelessWidget {
  const _SocialNotice({required this.title, required this.action, required this.icon, required this.onPressed});
  final String title;
  final String action;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.paddingOf(context).bottom;
    return CampusScrollFade(bottom: inset, child: ListView(padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + inset), children: [
      CampusSurface(padding: const EdgeInsets.all(20), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        BalancedText(title, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 16),
        if (onPressed != null) FilledButton.icon(style: campusProminent, onPressed: onPressed, icon: CampusIcon(icon), label: Text(action)),
      ])),
    ]));
  }
}

class _CenteredText extends StatelessWidget {
  const _CenteredText(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(32, 0, 32, MediaQuery.paddingOf(context).bottom),
    child: Center(child: BalancedText(text, textAlign: TextAlign.center, style: TextStyle(fontSize: 16, color: CampusPalette.of(context).onSurface))),
  );
}

// 开启私信：设置昵称并说明数据处理方式（开启即生成本设备的私信身份并在中转服务注册）。
class _SocialSetup extends StatefulWidget {
  const _SocialSetup({required this.social});
  final SocialService social;
  @override
  State<_SocialSetup> createState() => _SocialSetupState();
}

class _SocialSetupState extends State<_SocialSetup> {
  final _nickname = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _nickname.dispose();
    super.dispose();
  }

  Future<void> _enable() async {
    final nickname = _nickname.text.trim();
    final invalid = _nicknameError(nickname);
    if (invalid != null) {
      setState(() => _error = invalid);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.social.enable(nickname);
    } on SocialException catch (error) {
      if (mounted) setState(() => _error = socialErrorText(error.code));
    } catch (error, stack) {
      campusLog('[MessagePage] action=enable errorType=${error.runtimeType}\n$stack');
      if (mounted) setState(() => _error = socialErrorText(null));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    final inset = MediaQuery.paddingOf(context).bottom;
    final secondary = TextStyle(fontSize: 14, color: colors.onSurfaceVariant);
    return CampusScrollFade(bottom: inset, child: ListView(padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + inset), children: [
      CampusSurface(padding: const EdgeInsets.all(20), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('开启私信', style: Theme.of(context).textTheme.titleLarge),
        SizedBox(height: campusFieldGap(context)),
        TextField(
          controller: _nickname,
          enabled: !_busy,
          maxLength: nicknameMaxLength,
          style: const TextStyle(fontSize: 16),
          decoration: InputDecoration(labelText: '昵称', errorText: _error),
          onSubmitted: (_) => _enable(),
        ),
        const SizedBox(height: 4),
        Text('内容在本机加密，服务器只转交密文、未取走的 30 天后删除；好友记在应用账号下。', style: secondary),
        Align(alignment: AlignmentDirectional.centerStart, child: TextButton(style: campusLink, onPressed: () => context.push('/legal/privacy'), child: const Text('隐私政策', style: TextStyle(fontSize: 14)))),
        const SizedBox(height: 8),
        FilledButton(
          style: campusProminent,
          onPressed: _busy ? null : _enable,
          child: CampusBusyContent(busy: _busy, label: '同意并开启', busyLabel: '正在开启', icon: const CampusIcon(CampusIcons.check)),
        ),
      ])),
    ]));
  }
}

class _FriendList extends StatelessWidget {
  const _FriendList({required this.social, required this.onOpen, required this.onAdd, required this.onMore, required this.onRefresh});
  final SocialService social;
  final void Function(String friendId) onOpen;
  final VoidCallback onAdd;
  final void Function(BuildContext anchor) onMore;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    final inset = MediaQuery.paddingOf(context).bottom;
    final friends = social.friends;
    // 下拉刷新用应用自己的曲线动效（见 campus_refresh.dart），不用 Material 转圈。
    return CampusScrollFade(bottom: inset, child: CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
      slivers: [
        CampusRefreshControl(onRefresh: onRefresh),
        SliverPadding(padding: EdgeInsets.fromLTRB(16, 16, 16, friends.isEmpty ? 16 + inset : 0), sliver: SliverList.list(children: [
          Row(children: [
            Expanded(child: Text('我：${social.profile?.nickname ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant))),
            FilledButton.icon(style: campusProminent, onPressed: onAdd, icon: const CampusIcon(CampusIcons.addFriend), label: const Text('添加好友')),
            const SizedBox(width: 4),
            Builder(builder: (anchor) => IconButton(tooltip: '私信设置', onPressed: () => onMore(anchor), icon: const CampusIcon(CampusIcons.manage))),
          ]),
          const SizedBox(height: 12),
          if (friends.isEmpty)
            Padding(padding: const EdgeInsets.only(top: 48), child: Center(child: Text('还没有好友，点「添加好友」面对面扫码', textAlign: TextAlign.center, style: TextStyle(fontSize: 16, color: colors.onSurface)))),
        ])),
        // 多行卡片去掉横向内边距，行自带 20 边距：按下变暗时整行铺满卡片宽度（同“我的”页）。
        // 加了或删了好友时那一行原地展开、收起（人工决策见 campus_animated_list.dart）；好友最多 500 个，按需建（11-18 性能审查 P2-4），
        // 收到新信时只重建看得见的几行。
        if (friends.isNotEmpty)
          SliverPadding(padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + inset), sliver: CampusSliverCard(sliver: CampusAnimatedSliverList<SocialFriend>(
            items: friends,
            keyOf: (friend) => ValueKey(friend.deviceId),
            itemBuilder: (context, friend, index, count) => CampusCardRow(first: index == 0, last: index == count - 1, child: _FriendRow(friend: friend, onTap: () => onOpen(friend.deviceId))),
          ))),
      ],
    ));
  }
}

class _FriendRow extends StatelessWidget {
  const _FriendRow({required this.friend, required this.onTap});
  final SocialFriend friend;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    final unread = friend.unread;
    return Semantics(
      label: unread > 0 ? '${friend.displayName}，$unread 条未读' : null,
      child: ListTile(
        key: ValueKey(friend.deviceId),
        contentPadding: const EdgeInsets.symmetric(horizontal: 20),
        onTap: onTap,
        leading: CircleAvatar(
          radius: 22,
          backgroundColor: colors.surfaceSelected,
          child: Text(friend.displayName.characters.first, style: TextStyle(fontSize: 16, color: colors.primary, fontWeight: FontWeight.w600)),
        ),
        // 时间在名字一行的右端、未读角标在预览一行的右端（同常见 IM 列表）：两行各自随字号长高。
        // 以前两者叠成 trailing 一列，ListTile 把 trailing 限高 56，1.3 倍字号起就溢出。名字 16 号、时间 14 号按行中线对齐（按基线时小一号的时间整体偏下，11-26 查出）。
        title: Row(children: [
          Expanded(child: Text(friend.displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 16, color: colors.onSurface, fontWeight: unread > 0 ? FontWeight.w600 : FontWeight.w400))),
          const SizedBox(width: 8),
          Text(socialShortTime(friend.lastActivity), style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant)),
        ]),
        subtitle: Padding(padding: const EdgeInsets.only(top: 2), child: Row(children: [
          Expanded(child: Text(friend.removed ? '对方已解除好友' : friend.lastPreview, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant))),
          if (unread > 0) Container(
            margin: const EdgeInsetsDirectional.only(start: 8),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            constraints: const BoxConstraints(minWidth: 20),
            decoration: BoxDecoration(color: colors.dangerFill, borderRadius: BorderRadius.circular(10)),
            child: Text(unread > 99 ? '99+' : '$unread', textAlign: TextAlign.center, style: const TextStyle(fontSize: 14, color: Colors.white, height: 1.4)),
          ),
        ])),
      ),
    );
  }
}
