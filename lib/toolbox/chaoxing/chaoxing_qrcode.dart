import 'package:superxd/toolbox/chaoxing/chaoxing_client.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_http.dart';

const chaoxingQrPrefix = 'SIGNIN:';
const chaoxingSignDetailUri = 'https://mobilelearn.chaoxing.com/newsign/signDetail';

class ChaoxingQrCode {
  const ChaoxingQrCode({required this.enc, this.activeId, this.code});
  final String enc;
  bool get isStatic => enc.isEmpty;

  // 二维码自带的活动号：和当前打开的活动不一致时按二维码里的来。
  final int? activeId;
  final String? code;
}

// 课堂签到二维码两种形态：SIGNIN: 开头的内嵌串，或带 enc 的链接。认不出返回空。
ChaoxingQrCode? chaoxingParseQrCode(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  Map<String, String> parameters;
  try {
    if (text.startsWith(chaoxingQrPrefix)) {
      parameters = Uri.splitQueryString(text.substring(chaoxingQrPrefix.length).split('-').first);
    } else {
      final uri = Uri.tryParse(text);
      if (uri == null || !{'http', 'https'}.contains(uri.scheme)) return null;
      parameters = uri.queryParameters;
    }
  } on FormatException {
    return null;
  }
  final lower = {for (final entry in parameters.entries) entry.key.toLowerCase(): entry.value.trim()};
  final enc = lower['enc'] ?? '';
  final code = lower['code'] ?? lower['c'];
  if (enc.isEmpty && (code == null || code.isEmpty)) return null;
  final activeId = _intOrNull(lower['aid'] ?? lower['id']);
  if ((activeId != null && activeId <= 0) || (enc.isEmpty && activeId == null)) return null;
  return ChaoxingQrCode(enc: enc, activeId: activeId, code: code?.isEmpty == true ? null : code);
}

int? _intOrNull(String? value) => value == null ? null : int.tryParse(value);

// 二维码会随老师刷新，扫到新码时问一次是否还有效：过期为真、有效为假、无从判断为空（查询出错由调用方按不确定处理）。
// [人工决策-2026-10-21 19:40:00] 只有码里带着轮换签到码（c/Code 且不等于活动号）才查（用户选定）：
// 新格式链接 widget/sign/e?id=活动号&c=活动号 的 c 就是活动号（随刷新只换 enc），拿它比 signCode 永远对不上，
// 每张新码都判过期；没有 c 的同参考项目不发请求。结果只用来在取景页提示，过期与否以提交结果为准（见 chaoxing_sign_sheet.dart）。
Future<bool?> chaoxingQrCodeExpired(ChaoxingClient client, {required ChaoxingQrCode code, required int activeId}) async {
  final activePrimaryId = '${code.activeId ?? activeId}';
  final signCode = code.code;
  if (code.isStatic || signCode == null || signCode == activePrimaryId) return null;
  final response = await client.http.get(
    Uri.parse(chaoxingSignDetailUri).replace(queryParameters: {'activePrimaryId': activePrimaryId, 'type': '1', 'msg': signCode}),
  );
  final json = chaoxingJson(response.body);
  return chaoxingInt(json['isOver']) == 1 || chaoxingString(json['signCode']) != signCode;
}
