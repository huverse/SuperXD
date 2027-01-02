import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:pointycastle/export.dart' as castle;

// 超星 OA 接口固定加解密参数（协议事实，与 Continue-Qiu/Leave 保持一致）。
const _cookieUserInfoKeyBase64 = 'anZHRFg2ekNaVmliZmExTA==';
const _linkFilterKeyBase64 = 'ZDI1VE9XVnBTR2x0VlVaRg==';
const _chaoxingLoginKey = 'u2oh6Vu^HWe4_AES';

final _aesCbc128 = AesCbc.with128bits(macAlgorithm: MacAlgorithm.empty);

Uint8List _aesEcbEncrypt(Uint8List plain, Uint8List key) {
  final cipher = castle.PaddedBlockCipherImpl(
    castle.PKCS7Padding(),
    castle.ECBBlockCipher(castle.AESEngine()),
  )..init(
    true,
    castle.PaddedBlockCipherParameters<castle.CipherParameters, castle.CipherParameters?>(
      castle.KeyParameter(key),
      null,
    ),
  );
  return cipher.process(plain);
}

Uint8List _aesEcbDecrypt(Uint8List cipherBytes, Uint8List key) {
  final cipher = castle.PaddedBlockCipherImpl(
    castle.PKCS7Padding(),
    castle.ECBBlockCipher(castle.AESEngine()),
  )..init(
    false,
    castle.PaddedBlockCipherParameters<castle.CipherParameters, castle.CipherParameters?>(
      castle.KeyParameter(key),
      null,
    ),
  );
  return cipher.process(cipherBytes);
}

/// 解密 /data/common/cookie/userinfo 返回的 data 字段。
Map<String, Object?> leaveDecodeCookieUserInfo(String cipherBase64) {
  final key = base64.decode(_cookieUserInfoKeyBase64);
  final plain = _aesEcbDecrypt(base64.decode(cipherBase64), Uint8List.fromList(key));
  final decoded = jsonDecode(utf8.decode(plain));
  if (decoded is! Map) {
    throw const FormatException('cookie/userinfo payload is not a JSON object');
  }
  return decoded.cast<String, Object?>();
}

/// 加密销假关联字段查询的 filters 参数（AES-128-ECB + PKCS7 + Base64）。
String leaveEncryptLinkFilter(Map<String, Object?> data) {
  final key = base64.decode(_linkFilterKeyBase64);
  final raw = utf8.encode(jsonEncode(data));
  return base64.encode(_aesEcbEncrypt(Uint8List.fromList(raw), Uint8List.fromList(key)));
}

/// 解密销假关联字段查询返回的 detailVal 字段。
List<Object?> leaveDecryptLinkResult(String cipherBase64) {
  final key = base64.decode(_linkFilterKeyBase64);
  final plain = _aesEcbDecrypt(base64.decode(cipherBase64), Uint8List.fromList(key));
  final decoded = jsonDecode(utf8.decode(plain));
  if (decoded is! List) {
    throw const FormatException('link field detailVal is not a JSON array');
  }
  return decoded;
}

/// 编码 formIdValueData：UTF-8 JSON → zlib 压缩 → 每字节 XOR 102 → Base64。
String leaveEncodeFormIdValueData(Map<String, Object?> data) {
  final jsonBytes = utf8.encode(jsonEncode(data));
  final compressed = zlib.encode(jsonBytes);
  final xored = Uint8List(compressed.length);
  for (var i = 0; i < compressed.length; i++) {
    xored[i] = compressed[i] ^ 102;
  }
  return base64.encode(xored);
}

/// 解码 formIdValueData（主要用于离线测试核验编码结果）。
Map<String, Object?> leaveDecodeFormIdValueData(String encoded) {
  final xored = base64.decode(encoded);
  final compressed = Uint8List(xored.length);
  for (var i = 0; i < xored.length; i++) {
    compressed[i] = xored[i] ^ 102;
  }
  final jsonBytes = zlib.decode(compressed);
  final decoded = jsonDecode(utf8.decode(jsonBytes));
  if (decoded is! Map) {
    throw const FormatException('formIdValueData is not a JSON object');
  }
  return decoded.cast<String, Object?>();
}

/// 学习通账号密码登录字段加密（AES-128-CBC，key 与 IV 同为固定协议串）。
Future<String> leaveEncryptChaoxingLogin(String plain) async {
  final key = utf8.encode(_chaoxingLoginKey);
  final box = await _aesCbc128.encrypt(
    utf8.encode(plain),
    secretKey: SecretKey(key),
    nonce: key,
  );
  return base64.encode(box.cipherText);
}
