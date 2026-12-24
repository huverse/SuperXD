import 'dart:convert';
import 'dart:typed_data';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_client.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_crypto.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_http.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_models.dart';

// 人脸识别签到：学习通要求带上人脸照片的 objectId 与一份设备信息签名，先换一次性的 faceEnc 再提交。
// clientId 是学习通客户端用自己私钥签出的设备信息，这里只能拿公钥做模幂把它还原回来，
// 里面除设备号外还有一个秘密串 sc，用它按字段拼出的 md5 就是 signToken。
const chaoxingFaceResultUri = 'https://mobilelearn.chaoxing.com/pptSign/check-face-result?DB_STRATEGY=PRIMARY_KEY&STRATEGY_PARA=activeId';
const chaoxingProfileFaceUri = 'https://mobilelearn.chaoxing.com/v2/apis/sign/collectionfilephotoEnc?DB_STRATEGY=DEFAULT';

// 学习通云盘里人脸照片的原图地址，预览用。
String chaoxingFaceImageUrl(String objectId) => 'https://p.cldisk.com/star4/$objectId/origin.jpg';

// 人脸照片原图的响应上限：比普通接口宽（参考项目下载原图无上限），默认 1MB 会把预览截断。
const chaoxingFacePreviewLimit = 10 * 1024 * 1024;

// 还原 clientId 里的设备信息（含 cid 与 sc），解不出来返回空，由调用方提示刷新。
Map<String, Object?>? chaoxingDecryptClientId(String clientId) {
  final modulus = chaoxingRsaModulus();
  if (modulus == null || clientId.isEmpty) return null;
  final List<int> encrypted;
  try {
    encrypted = base64.decode(clientId);
  } on FormatException {
    return null;
  }
  if (encrypted.isEmpty || encrypted.length % chaoxingRsaBlockBytes != 0) return null;
  final output = BytesBuilder();
  for (var offset = 0; offset < encrypted.length; offset += chaoxingRsaBlockBytes) {
    final block = encrypted.sublist(offset, offset + chaoxingRsaBlockBytes);
    final bytes = _intToFixedBytes(chaoxingBytesToInt(block).modPow(BigInt.from(chaoxingRsaExponent), modulus));
    // PKCS#1 v1.5 的填充：00 01 FF…FF 00 之后才是内容。
    if (bytes.length < 3 || bytes[0] != 0 || bytes[1] != 1) return null;
    final separator = bytes.indexOf(0, 2);
    if (separator < 10 || bytes.getRange(2, separator).any((byte) => byte != 0xff)) return null;
    output.add(bytes.sublist(separator + 1));
  }
  try {
    final json = jsonDecode(utf8.decode(output.toBytes()));
    return json is Map ? json.cast<String, Object?>() : null;
  } on FormatException {
    return null;
  }
}

// 字段按 key 排序后逐个「键名接值」拼起来，加 sc 做 md5。
String chaoxingFaceSignToken({required Map<String, String> fields, required String secret}) {
  final keys = fields.keys.toList()..sort();
  final buffer = StringBuffer();
  for (final key in keys) {
    buffer
      ..write(key)
      ..write(fields[key]);
  }
  buffer.write(secret);
  return chaoxingMd5(buffer.toString());
}

typedef ChaoxingClientIdDecoder = Map<String, Object?>? Function(String clientId);

({String cid, String secret}) chaoxingFaceDeviceInfo(ChaoxingClient client, ChaoxingClientIdDecoder decodeClientId) {
  // [人工决策-2026-12-24 17:20:00] 缺少有效的设备信息时终止人脸校验，绝不发送未签名请求。
  final clientId = client.account?.clientId?.trim() ?? '';
  if (clientId.isEmpty) {
    campusLog('[Chaoxing] action=face_sign errorType=no_client_id');
    throw const ChaoxingFailure(ChaoxingFailureCode.faceDeviceInfo, '缺少设备信息，请重开工具或切换到该账号，刷新账号信息');
  }
  final deviceInfo = decodeClientId(clientId);
  final cid = deviceInfo?['cid'];
  final secret = deviceInfo?['sc'];
  if (cid is! String || cid.trim().isEmpty || secret is! String || secret.trim().isEmpty) {
    campusLog('[Chaoxing] action=face_sign errorType=client_id_unreadable');
    throw const ChaoxingFailure(ChaoxingFailureCode.faceDeviceInfo, '设备信息无效，请重开工具或切换到该账号，刷新账号信息');
  }
  return (cid: cid, secret: secret);
}

Future<Map<String, Object?>> chaoxingFaceResult(
  ChaoxingClient client, {
  required String objectId,
  DateTime? now,
  ChaoxingClientIdDecoder decodeClientId = chaoxingDecryptClientId,
}) async {
  final (:cid, :secret) = chaoxingFaceDeviceInfo(client, decodeClientId);
  final result = <String, Object?>{
    'currentFaceId': objectId,
    'LiveDetectionStatus': 1,
    'collectStatus': 1,
    'cxtime': '${(now ?? DateTime.now()).millisecondsSinceEpoch}',
    'cxcid': cid,
  };
  // 包括 cxcid 的所有上报字段都参与签名。
  result['signToken'] = chaoxingFaceSignToken(fields: result.map((key, value) => MapEntry(key, '$value')), secret: secret);
  return result;
}

class ChaoxingFaceVerification {
  const ChaoxingFaceVerification(this.enc, this.code);
  final String enc;
  final String code;

  factory ChaoxingFaceVerification.fromJson(Map<String, Object?> json) {
    final code = chaoxingString(json['code']);
    if (code == 'CFR002') {
      throw const ChaoxingFailure(ChaoxingFailureCode.signEnvironment, '人脸验证环境异常，请重开工具或切换到该账号，刷新账号信息');
    }
    final enc = json['enc'];
    if ((json['status'] != 1 && json['status'] != '1') || enc is! String || enc.trim().isEmpty) {
      throw const ChaoxingFailure(ChaoxingFailureCode.faceRequired, '人脸识别没通过，请重新验证');
    }
    return ChaoxingFaceVerification(enc, code);
  }
}

Future<ChaoxingFaceVerification> chaoxingFaceVerification(
  ChaoxingClient client, {
  required int activeId,
  required String objectId,
  required Uri referer,
  ChaoxingClientIdDecoder decodeClientId = chaoxingDecryptClientId,
}) async {
  final result = await chaoxingFaceResult(client, objectId: objectId, decodeClientId: decodeClientId);
  final response = await client.http.get(
    Uri.parse(chaoxingFaceResultUri).replace(queryParameters: {'activeId': '$activeId', 'faceResult': jsonEncode(result)}),
    headers: {'Referer': referer.toString()},
  );
  return ChaoxingFaceVerification.fromJson(chaoxingJson(response.body));
}

// 学习通里已经存着的人脸照片：取它的 objectId 直接用，不用再传一次。
Future<String?> chaoxingProfileFaceObjectId(ChaoxingClient client) async {
  final response = await client.http.get(Uri.parse(chaoxingProfileFaceUri));
  final data = chaoxingJson(response.body)['data'];
  if (data is! Map) return null;
  final objectId = chaoxingString(data['oldObjectId']);
  return objectId.isEmpty ? null : objectId;
}

Uint8List _intToFixedBytes(BigInt value, {int length = chaoxingRsaBlockBytes}) {
  final bytes = Uint8List(length);
  var remaining = value;
  for (var index = length - 1; index >= 0; index--) {
    bytes[index] = (remaining & BigInt.from(0xff)).toInt();
    remaining = remaining >> 8;
  }
  return bytes;
}

// 人脸参数只在位置与二维码签到上带（学习通客户端只在这两类上做人脸）。
bool chaoxingFaceApplies(ChaoxingSignType type, ChaoxingActiveInfo info) =>
    info.needFace && (type == ChaoxingSignType.location || type == ChaoxingSignType.qrCode);

Future<String> chaoxingFaceEnc(ChaoxingClient client, {required int activeId, required String objectId}) async => (await chaoxingFaceVerification(
  client,
  activeId: activeId,
  objectId: objectId,
  referer: Uri.https('mobilelearn.chaoxing.com', '/newsign/preSign', {'activePrimaryId': '$activeId'}),
)).enc;
