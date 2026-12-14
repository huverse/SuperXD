import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:superxd/edu/kingo_des.dart';

String hexMd5(String value) {
  final bytes = [for (final unit in value.codeUnits) unit & 0xff];
  return md5.convert(bytes).toString();
}

String utf16To8(String value) {
  final out = StringBuffer();
  for (final code in value.codeUnits) {
    if (code >= 0x0001 && code <= 0x007f) {
      out.writeCharCode(code);
    } else if (code > 0x07ff) {
      out.writeCharCode(0xe0 | ((code >> 12) & 0x0f));
      out.writeCharCode(0x80 | ((code >> 6) & 0x3f));
      out.writeCharCode(0x80 | (code & 0x3f));
    } else {
      out.writeCharCode(0xc0 | ((code >> 6) & 0x1f));
      out.writeCharCode(0x80 | (code & 0x3f));
    }
  }
  return out.toString();
}

String kingoBase64(String value) {
  const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  final out = StringBuffer();
  var i = 0;
  while (i < value.length) {
    final c1 = value.codeUnitAt(i++) & 0xff;
    if (i == value.length) {
      out.write(chars[c1 >> 2]);
      out.write(chars[(c1 & 0x3) << 4]);
      out.write('==');
      break;
    }
    final c2 = value.codeUnitAt(i++) & 0xff;
    if (i == value.length) {
      out.write(chars[c1 >> 2]);
      out.write(chars[((c1 & 0x3) << 4) | ((c2 & 0xf0) >> 4)]);
      out.write(chars[(c2 & 0xf) << 2]);
      out.write('=');
      break;
    }
    final c3 = value.codeUnitAt(i++) & 0xff;
    out.write(chars[c1 >> 2]);
    out.write(chars[((c1 & 0x3) << 4) | ((c2 & 0xf0) >> 4)]);
    out.write(chars[((c2 & 0xf) << 2) | ((c3 & 0xc0) >> 6)]);
    out.write(chars[c3 & 0x3f]);
  }
  return out.toString();
}

String encryptLoginParams(String plain, String tempDeskey) {
  return kingoBase64(utf16To8(strEnc(plain, tempDeskey, null, null)));
}

String loginToken(String plain, String timestamp) {
  return hexMd5(hexMd5(plain) + hexMd5(timestamp));
}

String utf8Base64(String value) => base64.encode(utf8.encode(value));

String charBits(String password) {
  var result = 0;
  for (final code in password.codeUnits) {
    if (code >= 48 && code <= 57) {
      result |= 8;
    } else if (code >= 97 && code <= 122) {
      result |= 4;
    } else if (code >= 65 && code <= 90) {
      result |= 2;
    } else {
      result |= 1;
    }
  }
  return '$result';
}

String saltedLoginToken(String plain, String timestamp, String salt) => hexMd5(loginToken(plain, timestamp) + hexMd5(salt));

// 统一认证 RSA.js 按小端 16 位字打包，最后一个字留空，末块补零。
String lyuapRsaEncrypt(String password, String exponentHex, String modulusHex) {
  if (modulusHex.length > 1024 || exponentHex.length > 1024) throw const FormatException('统一认证密钥过长');
  final e = BigInt.parse(exponentHex, radix: 16);
  final m = BigInt.parse(modulusHex, radix: 16);
  final digits = (m.bitLength + 15) ~/ 16;
  final size = 2 * (digits - 1);
  if (size <= 0 || e <= BigInt.zero || m <= BigInt.zero) throw const FormatException('统一认证密钥无效');
  final bytes = Uri.encodeComponent(password).codeUnits;
  final chunks = <String>[];
  for (var start = 0; start < bytes.length || start == 0; start += size) {
    var block = BigInt.zero;
    for (var i = 0; i < size && start + i < bytes.length; i++) {
      block |= BigInt.from(bytes[start + i] & 0xff) << (8 * i);
    }
    chunks.add(block.modPow(e, m).toRadixString(16).padLeft(digits * 4, '0'));
  }
  return chunks.join(' ');
}

int lyuapPasswordStrength(String password) {
  if (password.length <= 4) return 0;
  final bits = int.parse(charBits(password));
  return [1, 2, 4, 8].where((bit) => (bits & bit) != 0).length;
}

String lyuapAsciiPass(String password) => 'ascii${password.codeUnits.map((u) => 'B$u').join()}';

String encodeKingoUpdatePasswordBody({
  required String userCode,
  required String loginId,
  required String oldPassword,
  required String newPassword,
  required String deskey,
  required String timestamp,
  String phone = '',
  String question = '',
  String answer = '',
}) {
  String repeated(String value) {
    for (var i = 0; i < 4; i++) {
      value = Uri.encodeComponent(value);
    }
    return value;
  }

  final fields = {
    'txt_mm_expression': charBits(newPassword),
    'txt_mm_length': '${newPassword.length}',
    'txt_mm_userzh': newPassword.toLowerCase().trim().contains(loginId.toLowerCase().trim()) ? '1' : '0',
    'userCode': userCode,
    'loginId': loginId,
    'oldPassword': oldPassword,
    'newPassword': newPassword,
    'newPassword2': newPassword,
    'txt_sjhm': phone,
    'pwdquestion': question,
    'pwdanswer': answer,
  };
  final form = fields.entries.map((e) => '${e.key}=${Uri.encodeComponent(e.value)}').join('&');
  final params = '$form&myoldpwd=${repeated(oldPassword)}&mynewpwd=${repeated(newPassword)}';
  return 'params=${encryptLoginParams(params, deskey)}&token=${loginToken(params, timestamp)}&timestamp=$timestamp';
}
