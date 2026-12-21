import 'dart:typed_data';

import 'package:superxd/domain/manga_models.dart';

const mangaAesCiphertextLimit = 2 << 20;

/// 脚本同步助手独立限额。CBC 和 ECB 不提供认证，
/// 查表实现也不保证恒定时间，不能用于保存凭据或处理应用密钥。
Uint8List mangaAesDecrypt(
  List<int> ciphertext,
  List<int> key, {
  List<int>? iv,
  String mode = 'cbc',
  String padding = 'pkcs7',
}) {
  if (ciphertext.length > mangaAesCiphertextLimit) throw const FormatException('AES 参数无效');
  return _decrypt(ciphertext, key, iv: iv, mode: mode, padding: padding);
}

/// 由宿主在后台解码带 IV 前缀的图片。响应上限包含 IV，分段只建视图。
Uint8List mangaDecryptImage(Uint8List bytes, MangaImageDecryptSpec spec) {
  if (bytes.length <= spec.ivPrefixBytes || bytes.length > mangaRemotePageByteLimit) {
    throw const FormatException('图片密文长度无效');
  }
  return _decrypt(
    Uint8List.sublistView(bytes, spec.ivPrefixBytes),
    spec.keyBytes,
    iv: Uint8List.sublistView(bytes, 0, spec.ivPrefixBytes),
    mode: 'cbc',
    padding: 'pkcs7',
  );
}

Uint8List _decrypt(
  List<int> ciphertext,
  List<int> key, {
  required List<int>? iv,
  required String mode,
  required String padding,
}) {
  if (ciphertext.isEmpty ||
      ciphertext.length % 16 != 0 ||
      !const {16, 24, 32}.contains(key.length) ||
      !const {'cbc', 'ecb'}.contains(mode) ||
      (mode == 'cbc' ? iv?.length != 16 : iv?.isNotEmpty == true) ||
      !const {'pkcs7', 'zero', 'none'}.contains(padding)) {
    throw const FormatException('AES 参数无效');
  }
  final input = _bytes(ciphertext);
  final chain = mode == 'cbc' ? _bytes(iv!) : null;
  final keys = _expand(_bytes(key));
  final output = ByteData(input.lengthInBytes);
  for (var offset = 0; offset < input.lengthInBytes; offset += 16) {
    _decryptBlock(input, output, offset, keys);
    if (chain != null) {
      for (var i = offset; i < offset + 16; i += 4) {
        final previous = offset == 0 ? chain.getUint32(i) : input.getUint32(i - 16);
        output.setUint32(i, output.getUint32(i) ^ previous);
      }
    }
  }
  final bytes = output.buffer.asUint8List();
  var length = bytes.length;
  if (padding == 'pkcs7') {
    final count = bytes.last;
    // 不按填充长度提前结束。i < count 时掩码为 -1，否则为 0。
    var invalid = ((count - 1) | (16 - count)) >> 8;
    for (var i = 0; i < 16; i++) {
      invalid |= (bytes[length - 1 - i] ^ count) & ((i - count) >> 8);
    }
    if (invalid != 0) throw const FormatException('AES 填充无效');
    length -= count;
  } else if (padding == 'zero') {
    while (length > 0 && bytes[length - 1] == 0) {
      length--;
    }
  }
  return Uint8List.sublistView(bytes, 0, length);
}

ByteData _bytes(List<int> bytes) {
  if (bytes is Uint8List) return ByteData.sublistView(bytes);
  if (bytes.any((value) => value < 0 || value > 255)) {
    throw const FormatException('AES 输入须为字节');
  }
  return ByteData.sublistView(Uint8List.fromList(bytes));
}

// FIPS 197 §5.3.5 等价逆密码，每个大端字对应状态的一列。
// 按 InvShiftRows 顺序选列，末轮省略 InvMixColumns。
void _decryptBlock(ByteData input, ByteData output, int offset, Uint32List keys) {
  var k = keys.length - 4;
  var a = input.getUint32(offset) ^ keys[k];
  var b = input.getUint32(offset + 4) ^ keys[k + 1];
  var c = input.getUint32(offset + 8) ^ keys[k + 2];
  var d = input.getUint32(offset + 12) ^ keys[k + 3];
  for (k -= 4; k > 0; k -= 4) {
    final nextA = _round(a, d, c, b) ^ keys[k];
    final nextB = _round(b, a, d, c) ^ keys[k + 1];
    final nextC = _round(c, b, a, d) ^ keys[k + 2];
    d = _round(d, c, b, a) ^ keys[k + 3];
    a = nextA;
    b = nextB;
    c = nextC;
  }
  output.setUint32(offset, _last(a, d, c, b) ^ keys[0]);
  output.setUint32(offset + 4, _last(b, a, d, c) ^ keys[1]);
  output.setUint32(offset + 8, _last(c, b, a, d) ^ keys[2]);
  output.setUint32(offset + 12, _last(d, c, b, a) ^ keys[3]);
}

int _round(int a, int b, int c, int d) =>
    _t0[a >> 24] ^ _t1[(b >> 16) & 255] ^ _t2[(c >> 8) & 255] ^ _t3[d & 255];

int _last(int a, int b, int c, int d) =>
    (_inverse[a >> 24] << 24) | (_inverse[(b >> 16) & 255] << 16) |
    (_inverse[(c >> 8) & 255] << 8) | _inverse[d & 255];

// FIPS 197 算法 5。预先对中间轮密钥的每列应用 InvMixColumns。
Uint32List _expand(ByteData key) {
  final nk = key.lengthInBytes ~/ 4;
  final words = Uint32List(4 * (nk + 7));
  for (var i = 0; i < nk; i++) {
    words[i] = key.getUint32(4 * i);
  }
  var rcon = 1;
  for (var i = nk; i < words.length; i++) {
    var word = words[i - 1];
    if (i % nk == 0) {
      word = _subWord(_rotateRight(word, 24)) ^ (rcon << 24);
      rcon = _xtime(rcon);
    } else if (nk == 8 && i % nk == 4) {
      word = _subWord(word);
    }
    words[i] = words[i - nk] ^ word;
  }
  for (var i = 4; i < words.length - 4; i++) {
    // 用正向 S 盒抵消轮表的 InvSubBytes。
    final word = _subWord(words[i]);
    words[i] = _round(word, word, word, word);
  }
  return words;
}

int _subWord(int word) =>
    (_sbox[word >> 24] << 24) | (_sbox[(word >> 16) & 255] << 16) |
    (_sbox[(word >> 8) & 255] << 8) | _sbox[word & 255];

int _rotateRight(int word, int n) => ((word >> n) | (word << (32 - n))) & 0xffffffff;
int _xtime(int x) => (x << 1) ^ (x < 128 ? 0 : 0x11b);

// InvSubBytes 后乘逆矩阵第一列 [0e, 09, 0d, 0b]，其余列依次循环右移。
final _inverse = _invertSbox();
final _t0 = _inverseColumn(0);
final _t1 = _inverseColumn(8);
final _t2 = _inverseColumn(16);
final _t3 = _inverseColumn(24);

Uint32List _inverseColumn(int shift) {
  final table = Uint32List(256);
  for (var i = 0; i < 256; i++) {
    final x = _inverse[i];
    final x2 = _xtime(x);
    final x4 = _xtime(x2);
    final x8 = _xtime(x4);
    final word = ((x8 ^ x4 ^ x2) << 24) | ((x8 ^ x) << 16) |
        ((x8 ^ x4 ^ x) << 8) | (x8 ^ x2 ^ x);
    table[i] = _rotateRight(word, shift);
  }
  return table;
}

Uint8List _invertSbox() {
  final inverse = Uint8List(256);
  for (var i = 0; i < 256; i++) {
    inverse[_sbox[i]] = i;
  }
  return inverse;
}

// FIPS 197 表 4。
const _sbox = [
  0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
  0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
  0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
  0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
  0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
  0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
  0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
  0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
  0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
  0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
  0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
  0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
  0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
  0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
  0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
  0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16,
];
