import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_script_crypto.dart';

Uint8List _hex(String text) => Uint8List.fromList([
  for (var i = 0; i < text.length; i += 2) int.parse(text.substring(i, i + 2), radix: 16),
]);

void main() {
  // NIST SP 800-38A 附录 F.1、F.2，每组包含四个连续块。
  final plain = _hex(
    '6bc1bee22e409f96e93d7e117393172a' 'ae2d8a571e03ac9c9eb76fac45af8e51'
    '30c81c46a35ce411e5fbc1191a0a52ef' 'f69f2445df4f9b17ad2b417be66c3710',
  );
  final iv = _hex('000102030405060708090a0b0c0d0e0f');
  final key = _hex('2b7e151628aed2a6abf7158809cf4f3c');
  final key192 = _hex('8e73b0f7da0e6452c810f32b809079e562f8ead2522c6b7b');
  final key256 = _hex('603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4');
  for (final (mode, k, cipher) in [
    ('ecb', key,
      '3ad77bb40d7a3660a89ecaf32466ef97' 'f5d3d58503b9699de785895a96fdbaaf'
      '43b1cd7f598ece23881b00e3ed030688' '7b0c785e27e8ad3f8223207104725dd4'),
    ('ecb', key192,
      'bd334f1d6e45f25ff712a214571fa5cc' '974104846d0ad3ad7734ecb3ecee4eef'
      'ef7afd2270e2e60adce0ba2face6444e' '9a4b41ba738d6c72fb16691603c18e0e'),
    ('ecb', key256,
      'f3eed1bdb5d2a03c064b5a7e3db181f8' '591ccb10d410ed26dc5ba74a31362870'
      'b6ed21b99ca6f4f9f153e7b1beafed1d' '23304b7a39f9f3ff067d8d8f9e24ecc7'),
    ('cbc', key,
      '7649abac8119b246cee98e9b12e9197d' '5086cb9b507219ee95db113a917678b2'
      '73bed6b8e3c1743b7116e69e22229516' '3ff1caa1681fac09120eca307586e1a7'),
    ('cbc', key192,
      '4f021db243bc633d7178183a9fa071e8' 'b4d9ada9ad7dedf4e5e738763f69145a'
      '571b242012fb7ae07fa9baac3df102e0' '08b0e27988598881d920a9e64f5615cd'),
    ('cbc', key256,
      'f58c4c04d6e5f1ba779eabfb5f7bfbd6' '9cfc4e967edb808d679f777bc6702c7d'
      '39f23369a9d9bacfa530e26304231461' 'b2eb05e2c39be9fcda6c19078c6a9d1b'),
  ]) {
    test('NIST SP 800-38A AES-${k.length * 8} $mode', () {
      final input = _hex(cipher);
      expect(mangaAesDecrypt(input, k, mode: mode, iv: mode == 'cbc' ? iv : null, padding: 'none'), plain);
      expect(input, _hex(cipher));
    });
  }

  // OpenSSL enc -aes-128-cbc，沿用上述 AES-128 密钥与 IV。
  Uint8List decode(String cipher, {String padding = 'pkcs7'}) =>
      mangaAesDecrypt(_hex(cipher), key, iv: iv, padding: padding);

  test('PKCS7 支持空明文、单字节填充和末尾整块填充', () {
    expect(decode('c84af0b613435d5d9182801a9bd9320b'), isEmpty);
    expect(decode('f944e9a5000ae04d3bf25729d3a99a53'), '123456789012345'.codeUnits);
    expect(decode('1b16863ab92a77c52922e4e9445cf1ee46770bb6e86c82b4657aa0ade729ed50'),
        '1234567890123456'.codeUnits);
  });

  test('PKCS7 拒绝长度越界和填充值不一致', () {
    for (final cipher in [
      '50fe67cc996d32b6da0937e99bafec60', // 0
      'fae352d2b582c260c7858f461df3ec16', // 17
      'ec8b76a3e9b11fb4fe873e56587d59ee', // 16 个填充字节中首字节错误
      'c92d386a2853e879786cb308fd2a9977', // 末两字节为 03 02
    ]) {
      expect(() => decode(cipher), throwsFormatException);
    }
  });

  test('零填充仅去末尾零，none 不裁剪', () {
    const cipher = 'b94f6c239b404d503de47b86b574546a';
    expect(decode(cipher, padding: 'zero'), '1234'.codeUnits);
    expect(decode(cipher, padding: 'none'), [...'1234'.codeUnits, ...Uint8List(12)]);
    expect(decode('50fe67cc996d32b6da0937e99bafec60', padding: 'zero'), isEmpty);
  });

  test('恰好 2 MiB 的子视图可解密，只读取给定范围', () {
    const size = 2 << 20;
    final input = Uint8List.sublistView(Uint8List(size + 2), 1, size + 1);
    input.setAll(0, _hex('3ad77bb40d7a3660a89ecaf32466ef97'));
    input.setAll(size - 16, _hex('7b0c785e27e8ad3f8223207104725dd4'));
    final result = mangaAesDecrypt(input, key, mode: 'ecb', padding: 'none');
    expect(result.length, size);
    expect(result.take(16), plain.take(16));
    expect(result.skip(size - 16), plain.skip(48));
  });

  final image = MangaImageDecryptSpec.fromJson({
    'algorithm': 'aes-cbc', 'keyBase64': base64Encode(key), 'ivPrefixBytes': 16,
  });

  test('图片响应含 IV 恰好 32 MiB 仍可解密，多一块拒绝，脚本保留 2 MiB 上限', () {
    const limit = 32 << 20;
    final bytes = Uint8List(limit + 16);
    final page = Uint8List.sublistView(bytes, 16);
    // 首块沿用 NIST CBC 向量，末块沿用上面的 OpenSSL 单字节填充向量。
    page.setAll(0, iv);
    page.setAll(16, _hex('7649abac8119b246cee98e9b12e9197d'));
    page.setAll(limit - 32, iv);
    page.setAll(limit - 16, _hex('f944e9a5000ae04d3bf25729d3a99a53'));
    final clear = mangaDecryptImage(page, image);
    expect(clear.length, limit - 16 - 1);
    expect(clear.take(16), plain.take(16));
    expect(clear.skip(clear.length - 15), '123456789012345'.codeUnits);
    expect(() => mangaDecryptImage(bytes, image), throwsFormatException);
    expect(() => mangaAesDecrypt(Uint8List.sublistView(page, 16), key, iv: iv), throwsFormatException);
  });

  test('图片缺少 IV 或密文、长度未对齐和 PKCS7 损坏均拒绝', () {
    for (final input in [
      Uint8List(0), Uint8List(15), iv, Uint8List(31), Uint8List(33),
      Uint8List.fromList([...iv, ..._hex('c92d386a2853e879786cb308fd2a9977')]),
    ]) {
      expect(() => mangaDecryptImage(input, image), throwsFormatException);
    }
  });

  test('拒绝无效模式、长度、字节、IV 和超限密文', () {
    final cipher = _hex('c84af0b613435d5d9182801a9bd9320b').toList();
    expect(mangaAesDecrypt(cipher, key.toList(), iv: iv.toList()), isEmpty);
    for (final invalid in [
      () => mangaAesDecrypt(cipher, key),
      () => mangaAesDecrypt(cipher, key, iv: Uint8List(15)),
      () => mangaAesDecrypt(cipher, key, mode: 'ecb', iv: iv),
      () => mangaAesDecrypt(cipher, key, mode: 'ctr', iv: iv),
      () => mangaAesDecrypt(cipher, key, padding: 'other', iv: iv),
      () => mangaAesDecrypt(cipher, Uint8List(17), iv: iv),
      () => mangaAesDecrypt(cipher, [...key]..first = -1, iv: iv),
      () => mangaAesDecrypt([...cipher]..last = 256, key, iv: iv),
      () => mangaAesDecrypt([], key, iv: iv),
      () => mangaAesDecrypt(Uint8List(17), key, iv: iv),
      () => mangaAesDecrypt(Uint8List((2 << 20) + 16), key, iv: iv),
    ]) {
      expect(invalid, throwsFormatException);
    }
  });
}
