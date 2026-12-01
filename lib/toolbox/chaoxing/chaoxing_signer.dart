import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_client.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_http.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_location.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_models.dart';

const chaoxingPreSignUri = 'https://mobilelearn.chaoxing.com/newsign/preSign';
const chaoxingSignUri = 'https://mobilelearn.chaoxing.com/pptSign/stuSignajax';
const chaoxingCheckSignCodeUri = 'https://mobilelearn.chaoxing.com/widget/sign/pcStuSignController/checkSignCode';
const chaoxingAnalysisUri = 'https://mobilelearn.chaoxing.com/pptSign/analysis?vs=1&DB_STRATEGY=RANDOM';
const chaoxingAnalysis2Uri = 'https://mobilelearn.chaoxing.com/pptSign/analysis2?DB_STRATEGY=RANDOM';

enum ChaoxingPreSignStatus { readyToSign, alreadySigned, expired }

class ChaoxingSignSubmission {
  const ChaoxingSignSubmission({
    required this.activity,
    this.activeId,
    this.signCode,
    this.location,
    this.enc,
    this.objectId,
    this.captchaValidate,
    this.enc2,
    this.faceObjectId,
    this.faceEnc,
    this.faceCode,
    this.tightenLocation = false,
  });
  final ChaoxingActivity activity;

  // 二维码里带的活动号优先：老师当场刷新的码可能指向另一个活动。
  final int? activeId;

  // 签到码或手势序列码。
  final String? signCode;
  final ChaoxingLocation? location;

  // 二维码里的 enc。
  final String? enc;

  // 拍照签到上传后的云盘 objectId。
  final String? objectId;

  // 过了滑块验证码拿到的 validate，以及上一次提交要求带上的 enc2。
  final String? captchaValidate;
  final String? enc2;
  final String? faceObjectId;
  final String? faceEnc;
  final String? faceCode;

  // 位置第一次被判超范围时收紧随机偏移再试一次：偏移量本身可能刚好把人推出边界。
  final bool tightenLocation;
}

sealed class ChaoxingSignOutcome {
  const ChaoxingSignOutcome();
}

class ChaoxingSignSucceeded extends ChaoxingSignOutcome {
  const ChaoxingSignSucceeded();
}

class ChaoxingSignNeedsCaptcha extends ChaoxingSignOutcome {
  const ChaoxingSignNeedsCaptcha(this.enc2);
  final String enc2;
}

// preSign 返回的是网页，签到状态只能从页面里认。
final _primaryAttendPattern = RegExp(r'"primaryAttend"\s*:\s*\{[^{}]*?"status"\s*:\s*(\d+)');
final _signStatusPattern = RegExp(r'signstatus\s*=\s*(\d+)');
const _signedStatuses = {1, 2, 3, 9};

// analysis 页面里内嵌的一段 code，要原样交给 analysis2。
final _analysisCodePattern = RegExp(r"code='\+'([a-f0-9]+)'");

ChaoxingPreSignStatus chaoxingPreSignStatus(String html) {
  if (html.contains('校验失败，未查询到活动数据')) {
    throw const ChaoxingFailure(ChaoxingFailureCode.noPermission, '你的账号不在该班级里');
  }
  if (html.contains('下次早点哦')) return ChaoxingPreSignStatus.expired;
  final matched = _primaryAttendPattern.firstMatch(html) ?? _signStatusPattern.firstMatch(html);
  final status = int.tryParse(matched?.group(1) ?? '');
  return status != null && _signedStatuses.contains(status) ? ChaoxingPreSignStatus.alreadySigned : ChaoxingPreSignStatus.readyToSign;
}

final _teacherDistancePattern = RegExp(r'距教师指定签到地点\s*(\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)\s*米');

// 提交结果是一段纯文本，按前缀分支；认不出的按服务端错误处理。
// success2 是「迟到或签到已结束」，学习通客户端按失败处理，这里一致；迟到与否另按活动截止时间判断。
ChaoxingSignOutcome chaoxingSignOutcome(String body) {
  final text = body.trim();
  if (text.contains('同一设备不允许重复签到')) {
    campusLog('[Chaoxing] action=sign_rejected code=duplicate_device');
    throw const ChaoxingFailure(ChaoxingFailureCode.duplicateDevice, '同一设备不允许重复签到');
  }
  if (text.startsWith('faceFail_')) {
    final code = int.tryParse(text.substring('faceFail_'.length));
    throw ChaoxingFailure(
      code == null ? ChaoxingFailureCode.faceRequired : ChaoxingFailureCode.faceConfirmation,
      code == 2 ? '活体检测失败' : '未通过人脸校验',
      payload: code?.toString(),
    );
  }
  if (text == 'fail-need-qrcode') {
    throw const ChaoxingFailure(ChaoxingFailureCode.qrCodeExpired, '请重新扫描老师展示的二维码');
  }
  if (text.startsWith('[face]')) {
    throw ChaoxingFailure(ChaoxingFailureCode.faceRequired, '人脸识别未通过', payload: text.substring('[face]'.length));
  }
  if (text == 'success2') {
    throw const ChaoxingFailure(ChaoxingFailureCode.expired, '迟到或签到已结束');
  }
  if (text == '签到失败，请重新扫描。') {
    throw const ChaoxingFailure(ChaoxingFailureCode.qrCodeExpired, '二维码已过期，请重新扫码');
  }
  if (text.startsWith('checkFace_')) {
    // 只有 [face] 才算人脸未通过（照片记失败标记）；checkFace_ 是「校验没完成」，后缀是续传用的 enc2，带着重发。
    throw ChaoxingFailure(ChaoxingFailureCode.faceCheck, '人脸校验没完成，正在重试', payload: text.substring('checkFace_'.length));
  }
  // 出界有两种写法：老的 errorLocation_距离，现在的中文「不在可签到范围内，距教师指定签到地点X米」（距离超过一千万米时是 1.2583E7 这样的科学计数法；
  // 写法见 Superstar-checkin 的 checkin-engine.ts，11-05 真机日志里的 71 字节回复与它吻合）。两种都按出界处理，照常收紧偏移再试一次。
  if (text.startsWith('errorLocation') || text.contains('不在可签到范围内')) {
    final parts = text.split('_');
    final distance = text.startsWith('errorLocation') ? (parts.length > 1 ? parts[1] : null) : _teacherDistancePattern.firstMatch(text)?.group(1);
    throw ChaoxingFailure(
      ChaoxingFailureCode.wrongPosition,
      distance == null ? '位置不在签到范围内' : '位置不在签到范围内，距离签到点约 ${chaoxingDistanceLabel(distance)}',
      payload: distance,
    );
  }
  if (text == '您已签到过了') {
    throw const ChaoxingFailure(ChaoxingFailureCode.alreadySigned, '已经签到过了');
  }
  if (text == 'validate' || text.startsWith('validate_')) {
    const prefix = 'validate_';
    return ChaoxingSignNeedsCaptcha(text.startsWith(prefix) ? text.substring(prefix.length) : '');
  }
  if (text == 'success') return const ChaoxingSignSucceeded();
  throw ChaoxingFailure(ChaoxingFailureCode.server, text.isEmpty ? '签到失败，请稍后重试' : text);
}

Uri chaoxingPreSignRequestUri({required ChaoxingActivity activity, required ChaoxingAccount account}) => activity.legacy
    ? chaoxingLegacyPreSignUri(activity, account)
    : Uri.parse(chaoxingPreSignUri).replace(
        queryParameters: {
          'courseId': '${activity.courseId}',
          'classId': '${activity.classId}',
          'activePrimaryId': '${activity.activeId}',
          'general': '1',
          'sys': '1',
          'ls': '1',
          'appType': '15',
          'uid': '${account.puid}',
          'isTeacherViewOpen': '0',
        },
      );

// 各类型的提交参数逐项照学习通客户端（参数名、取值与顺序）：
// - 签到码/手势：坐标给了就带 latitude/longitude 与 location、locationResult，没给是 -1；
// - 位置：带 address、ifTiJiao=1、vp 两项与 locationResult，可叠加人脸；
// - 拍照：坐标固定 -1，带 useragent 空串与云盘 objectId（纯点击签到不带）；
// - 二维码：坐标固定 -1，位置只放在 location/locationResult 里，带 vp 两项，可叠加人脸。
Uri chaoxingSignRequestUri({required ChaoxingAccount account, required ChaoxingSignSubmission submission}) {
  final activity = submission.activity;
  if (activity.legacy) return _legacySubmission(account, submission);
  final query = switch (activity.signType) {
    ChaoxingSignType.password || ChaoxingSignType.gesture => _codeParameters(account, submission),
    ChaoxingSignType.location => _locationParameters(account, submission),
    ChaoxingSignType.photo => _photoParameters(account, submission),
    ChaoxingSignType.qrCode => _qrCodeParameters(account, submission),
    // 详情也认不出的类型：签到弹层提交前就拦下了，到不了这里；真到了也按「不支持」报错，不盲目提交。
    ChaoxingSignType.unknown => throw const ChaoxingFailure(ChaoxingFailureCode.unsupported, chaoxingUnsupportedTypeMessage),
  };
  return Uri.parse(chaoxingSignUri).replace(queryParameters: query);
}

Map<String, String> _codeParameters(ChaoxingAccount account, ChaoxingSignSubmission submission) {
  final position = _submitted(submission);
  return {
    'activeId': '${submission.activity.activeId}',
    'courseId': '${submission.activity.courseId}',
    'uid': '${account.puid}',
    'clientip': '',
    'latitude': position?.formattedLatitude ?? '-1',
    'longitude': position?.formattedLongitude ?? '-1',
    'appType': '15',
    'fid': '${account.fid}',
    'name': account.name,
    'signCode': submission.signCode ?? _fail('请先填写签到码'),
    'deviceCode': account.deviceCode,
    if (position != null) 'location': position.payload(mock: false),
    if (position != null) 'locationResult': position.payload(mock: true),
    ..._enc2AndValidate(submission),
  };
}

Map<String, String> _locationParameters(ChaoxingAccount account, ChaoxingSignSubmission submission) {
  final position = _submitted(submission) ?? _fail('位置签到需要先选签到位置');
  return {
    'name': account.name,
    'address': position.address,
    'activeId': '${submission.activity.activeId}',
    'courseId': '${submission.activity.courseId}',
    'uid': '${account.puid}',
    'clientip': '',
    'latitude': '${position.latitude}',
    'longitude': '${position.longitude}',
    'fid': '${account.fid}',
    'appType': '15',
    'ifTiJiao': '1',
    if (_present(submission.captchaValidate)) 'validate': submission.captchaValidate!,
    'deviceCode': account.deviceCode,
    'vpProbability': '-1',
    'vpStrategy': '',
    if (_present(submission.enc2)) 'enc2': submission.enc2!,
    'locationResult': position.payload(mock: true),
    ..._faceParameters(submission),
  };
}

Map<String, String> _photoParameters(ChaoxingAccount account, ChaoxingSignSubmission submission) => {
  'activeId': '${submission.activity.activeId}',
  'courseId': '${submission.activity.courseId}',
  'uid': '${account.puid}',
  'clientip': '',
  'useragent': '',
  'latitude': '-1',
  'longitude': '-1',
  'appType': '15',
  'fid': '${account.fid}',
  if (_present(submission.objectId)) 'objectId': submission.objectId!,
  'name': account.name,
  if (_present(submission.captchaValidate)) 'validate': submission.captchaValidate!,
  'deviceCode': account.deviceCode,
  if (_present(submission.enc2)) 'enc2': submission.enc2!,
};

Map<String, String> _qrCodeParameters(ChaoxingAccount account, ChaoxingSignSubmission submission) {
  final position = _submitted(submission);
  return {
    if (_present(submission.enc)) 'enc': submission.enc!,
    'name': account.name,
    'activeId': '${submission.activeId ?? submission.activity.activeId}',
    'uid': '${account.puid}',
    'clientip': '',
    if (position != null) 'location': position.payload(mock: false),
    'latitude': '-1',
    'longitude': '-1',
    'fid': '${account.fid}',
    'appType': '15',
    'deviceCode': account.deviceCode,
    'vpProbability': '-1',
    'vpStrategy': '',
    'courseId': '${submission.activity.courseId}',
    ..._enc2AndValidate(submission),
    if (position != null) 'locationResult': position.payload(mock: true),
    ..._faceParameters(submission),
  };
}

Map<String, String> _enc2AndValidate(ChaoxingSignSubmission submission) => {
  if (_present(submission.enc2)) 'enc2': submission.enc2!,
  if (_present(submission.captchaValidate)) 'validate': submission.captchaValidate!,
};

// 人脸参数只有位置与二维码签到会带（学习通客户端只在这两类上做人脸）。
Map<String, String> _faceParameters(ChaoxingSignSubmission submission) => _present(submission.faceObjectId)
    ? {
        'currentFaceId': submission.faceObjectId!,
        'ifCFP': '0',
        'faceEnc': submission.faceEnc ?? '',
        'faceCode': submission.faceCode ?? '',
        'faceFailConfirmed': '0',
      }
    : const {};

bool _present(String? value) => value != null && value.isNotEmpty;

// 提交时的坐标一律先换算成 BD-09 再按小范围随机偏移；地图给的是 GCJ-02，收藏里几种都可能存着。
ChaoxingLocation? _submitted(ChaoxingSignSubmission submission) =>
    submission.location?.randomized(range: submission.tightenLocation ? chaoxingLocationTightRange : chaoxingLocationRange);

Never _fail(String message) => throw ChaoxingFailure(ChaoxingFailureCode.invalidInput, message);

// preSign 之后紧跟 analysis → analysis2（学习通客户端打开签到页时的必经请求），再判断签到状态。
// 返回 302 或「校验失败」说明这个账号不在该班级。
// 返回 403 是学习通新接口拒了这个会话（参考项目 1.19.2 修的「访问被拒绝」）：按会话过期报，
// 由调用方的 accounts.run 重登一次再重发，重发仍是 403 就提示重新登录。
Future<ChaoxingPreSignStatus> chaoxingPreSign(ChaoxingClient client, ChaoxingActivity activity) async {
  final response = activity.legacy
      ? await client.http.get(chaoxingPreSignRequestUri(activity: activity, account: client.account!))
      : await client.http.postForm(
          chaoxingPreSignRequestUri(activity: activity, account: client.account!),
          chaoxingFormBody({'ext': activity.ext}),
          forbiddenExpired: true,
        );
  if (response.statusCode == 302) {
    throw const ChaoxingFailure(ChaoxingFailureCode.noPermission, '你的账号不在该班级里');
  }
  final status = chaoxingPreSignStatus(response.body);
  if (!activity.legacy) await chaoxingAnalysis(client, activity.activeId);
  return status;
}

// analysis 页面里抠不到 code 时只记日志不拦签到：这两步不返回业务结果，学习通改版换了页面也不该让签到整体失败。
Future<void> chaoxingAnalysis(ChaoxingClient client, int activeId) async {
  final page = await client.http.get(
    Uri.parse(chaoxingAnalysisUri).replace(queryParameters: {...Uri.parse(chaoxingAnalysisUri).queryParameters, 'aid': '$activeId'}),
  );
  final code = _analysisCodePattern.firstMatch(page.body)?.group(1);
  if (code == null) {
    campusLog('[Chaoxing] action=analysis errorType=code_missing');
    return;
  }
  await client.http.get(Uri.parse(chaoxingAnalysis2Uri).replace(queryParameters: {...Uri.parse(chaoxingAnalysis2Uri).queryParameters, 'code': code}));
}

// 迟到按活动截止时间判断：截止之后才提交成功的就是迟到。
Future<ChaoxingSignResult> chaoxingSubmit(ChaoxingClient client, ChaoxingSignSubmission submission) async {
  final uri = chaoxingSignRequestUri(account: client.account!, submission: submission);
  final body = Map<String, String>.of(uri.queryParameters);
  final headers = {
    'Referer': chaoxingPreSignRequestUri(activity: submission.activity, account: client.account!).toString(),
    'X-Requested-With': 'XMLHttpRequest',
  };
  Future<ChaoxingResponse> send() => submission.activity.legacy && submission.activity.signType != ChaoxingSignType.location
      ? client.http.get(uri, timeout: const Duration(seconds: 25))
      : client.http.postForm(
          uri.replace(query: ''),
          chaoxingFormBody(body),
          headers: headers,
          timeout: const Duration(seconds: 25),
        );
  var response = await send();
  // [人工决策-2026-12-01 21:45:28] 同参考项目，仅明确 faceFail_ 时携同一份人脸校验结果确认一次；网络失败不重放。
  if (!submission.activity.legacy && submission.faceObjectId != null && response.body.trim().startsWith('faceFail_')) {
    final code = int.tryParse(response.body.trim().substring('faceFail_'.length));
    if (code != null) {
      body.addAll({'faceFailCode': '$code', 'faceFailConfirmed': '1'});
      response = await send();
      if (response.body.trim().startsWith('faceFail_')) {
        throw ChaoxingFailure(ChaoxingFailureCode.faceRequired, code == 2 ? '活体检测失败' : '未通过人脸校验');
      }
    }
  }

  return switch (chaoxingSignOutcome(response.body)) {
    ChaoxingSignSucceeded() => ChaoxingSignResult(late: submission.activity.endedAt(DateTime.now().toUtc())),
    ChaoxingSignNeedsCaptcha(:final enc2) => throw ChaoxingFailure(ChaoxingFailureCode.captchaRequired, '这次签到需要先完成安全验证', payload: enc2),
  };
}

// 签到码与手势码先校验一次，省掉必然失败的提交。
Future<bool> chaoxingCheckSignCode(ChaoxingClient client, {required int activeId, required String signCode}) async {
  final response = await client.http.get(Uri.parse(chaoxingCheckSignCodeUri).replace(queryParameters: {'activeId': '$activeId', 'signCode': signCode}));
  return chaoxingInt(chaoxingJson(response.body)['result']) == 1;
}

Uri chaoxingLegacyPreSignUri(ChaoxingActivity activity, ChaoxingAccount account) => Uri.https('mobilelearn.chaoxing.com', '/sign/preStuSign', {
  'activeId': '${activity.activeId}',
  'code': '',
  'uid': '${account.puid}',
  'courseId': '${activity.courseId}',
  'classId': '${activity.classId}',
  'general': '0',
  'chatId': activity.chatId ?? '0',
  'appType': '0',
  'tid': 'null',
  'atype': 'null',
  'sys': '0',
});

Uri _legacySubmission(ChaoxingAccount account, ChaoxingSignSubmission submission) {
  final activity = submission.activity;
  final location = _submitted(submission);
  return Uri.https('mobilelearn.chaoxing.com', '/sign/stuSignajax', {
    'activeId': '${submission.activeId ?? activity.activeId}',
    'uid': '${account.puid}',
    'clientip': '',
    if (activity.signType == ChaoxingSignType.location) ...{
      'address': (location ?? _fail('位置签到需要先选签到位置')).address,
      'latitude': '${location.latitude}',
      'longitude': '${location.longitude}',
      'useragent': '',
      'fid': '',
      'ifTiJiao': '1',
    } else ...{
      if (activity.courseId > 0) 'courseId': '${activity.courseId}',
      if (activity.classId > 0) 'classId': '${activity.classId}',
      if (activity.signType == ChaoxingSignType.photo || activity.signType == ChaoxingSignType.qrCode) ...{
        'useragent': '',
        'latitude': '-1',
        'longitude': '-1',
        'fid': '0',
        if (_present(submission.objectId)) 'objectId': submission.objectId!,
        if (_present(submission.enc)) 'enc': submission.enc!,
      },
    },
  });
}

Future<ChaoxingActiveInfo> chaoxingLegacyInfo(ChaoxingClient client, ChaoxingActivity activity) async {
  final response = await client.http.get(chaoxingLegacyPreSignUri(activity, client.account!));
  final html = response.body;
  chaoxingPreSignStatus(html);
  if (!html.contains('签到') && !_signStatusPattern.hasMatch(html) && !_primaryAttendPattern.hasMatch(html)) {
    throw const ChaoxingFailure(ChaoxingFailureCode.invalidResponse, '没有读到群聊签到页面');
  }
  final type = html.contains('拍照')
      ? ChaoxingSignType.photo
      : html.contains('位置')
      ? ChaoxingSignType.location
      : html.contains('二维码')
      ? ChaoxingSignType.qrCode
      : ChaoxingSignType.gesture;
  return ChaoxingActiveInfo(signType: type, needPhoto: type == ChaoxingSignType.photo);
}

Future<String> chaoxingGestureCode(ChaoxingClient client, int activeId) async {
  final response = await client.http.get(
    Uri.https('mobilewx.chaoxing.com', '/widget/weixin/sign/stuSignController/preSign', {'activeId': '$activeId', 'puid': '${client.account!.puid}'}),
  );
  final match = RegExp(r'id="signCode"\s+value="([1-9]+)"').firstMatch(response.body);
  final code = match?.group(1);
  if (code == null || code.length > 9 || code.split('').toSet().length != code.length) {
    throw const ChaoxingFailure(ChaoxingFailureCode.invalidResponse, '没有读到手势，请手动画图');
  }
  return code;
}
