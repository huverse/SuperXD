import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart' as castle;
import 'package:pointycastle/asn1.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/edu/script_host.dart';

void main() {
  test('AES 已知向量，DES/3DES/AES 的模式与填充往返', () {
    final host = ScriptHost({});
    Object? fromHex(String text) => host.call('encoding.fromHex', [text]);
    expect(
      host.call('encoding.toHex', [
        host.call('crypto.cipher', [
          {
            'algorithm': 'aes',
            'mode': 'ecb',
            'padding': 'none',
            'key': fromHex('000102030405060708090a0b0c0d0e0f'),
            'data': fromHex('00112233445566778899aabbccddeeff'),
          },
        ]),
      ]),
      '69c4e0d86a7b0430d8cdb78070b4c55a',
    );
    for (final algorithm in ['des', '3des', 'aes']) {
      for (final mode in ['ecb', 'cbc']) {
        for (final padding in ['pkcs7', 'zero', 'none']) {
          final size = algorithm == 'aes' ? 16 : 8;
          final data = base64Encode(
            List.filled(padding == 'none' ? size : 5, 42),
          );
          final options = <String, Object?>{
            'algorithm': algorithm,
            'mode': mode,
            'padding': padding,
            'key': base64Encode(
              List.generate(
                algorithm == 'aes'
                    ? 16
                    : algorithm == 'des'
                    ? 8
                    : 24,
                (index) => index + 1,
              ),
            ),
            'data': data,
          };
          if (mode == 'cbc') options['iv'] = base64Encode(List.filled(size, 0));
          final encrypted = host.call('crypto.cipher', [options]);
          expect(
            host.call('crypto.cipher', [
              {...options, 'data': encrypted, 'decrypt': true},
            ]),
            data,
            reason: '$algorithm/$mode/$padding',
          );
        }
      }
    }
  });
  test('摘要与 HMAC 已知向量；UTF-8/GBK 编解码', () {
    final host = ScriptHost({});
    final data = base64Encode(utf8.encode('abc'));
    expect(
      host.call('crypto.sha1', [
        data,
        {'output': 'hex'},
      ]),
      'a9993e364706816aba3e25717850c26c9cd0d89d',
    );
    expect(
      host.call('crypto.sha256', [
        data,
        {'output': 'hex'},
      ]),
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
    expect(
      host.call('encoding.toHex', [
        host.call('crypto.hmacSha256', [
          base64Encode(List.filled(20, 0x0b)),
          base64Encode(utf8.encode('Hi There')),
        ]),
      ]),
      'b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7',
    );
    for (final charset in ['utf-8', 'gbk']) {
      expect(
        host.call('encoding.decode', [
          host.call('encoding.encode', ['合成文本', charset]),
          charset,
        ]),
        '合成文本',
      );
    }
  });
  test('RSA PKCS1 十六进制与 PEM 公钥均可由对应私钥解开', () {
    final random = castle.FortunaRandom()
      ..seed(
        castle.KeyParameter(Uint8List.fromList(List.generate(32, (i) => i))),
      );
    final generator = castle.RSAKeyGenerator()
      ..init(
        castle.ParametersWithRandom(
          castle.RSAKeyGeneratorParameters(BigInt.from(65537), 1024, 64),
          random,
        ),
      );
    final pair = generator.generateKeyPair();
    final public = pair.publicKey;
    final sequence = ASN1Sequence()
      ..add(ASN1Integer(public.modulus))
      ..add(ASN1Integer(public.exponent));
    final pem =
        '-----BEGIN RSA PUBLIC KEY-----\n${base64Encode(sequence.encode())}\n-----END RSA PUBLIC KEY-----';
    final plaintext = Uint8List.fromList(utf8.encode('synthetic'));
    final host = ScriptHost({});
    for (final key in [
      {
        'modulusHex': public.modulus!.toRadixString(16),
        'exponentHex': public.exponent!.toRadixString(16),
      },
      {'publicKeyPem': pem},
    ]) {
      final encrypted = host.call('crypto.rsaEncrypt', [
        key,
        base64Encode(plaintext),
      ]) as String;
      final decoder = castle.PKCS1Encoding(castle.RSAEngine())
        ..init(
          false,
          castle.PrivateKeyParameter<castle.RSAPrivateKey>(
            pair.privateKey,
          ),
        );
      expect(decoder.process(base64Decode(encrypted)), plaintext);
    }
    final randomSecond = host.call('crypto.rsaEncrypt', [
      {'publicKeyPem': pem},
      base64Encode(plaintext),
    ]) as String;
    final randomFirst = host.call('crypto.rsaEncrypt', [
      {'publicKeyPem': pem},
      base64Encode(plaintext),
    ]) as String;
    expect(randomFirst, isNot(equals(randomSecond)));
    final sampleHostA = ScriptHost({}, deterministicRsa: true);
    final sampleHostB = ScriptHost({}, deterministicRsa: true);
    final fixedA = sampleHostA.call('crypto.rsaEncrypt', [
      {'publicKeyPem': pem},
      base64Encode(plaintext),
    ]) as String;
    final fixedB = sampleHostB.call('crypto.rsaEncrypt', [
      {'publicKeyPem': pem},
      base64Encode(plaintext),
    ]) as String;
    expect(fixedA, equals(fixedB));
    final decoder = castle.PKCS1Encoding(castle.RSAEngine())
      ..init(
        false,
        castle.PrivateKeyParameter<castle.RSAPrivateKey>(pair.privateKey),
      );
    expect(decoder.process(base64Decode(fixedA)), plaintext);
  });

  test('RSA 模数位长必须在 512–4096 之间且指数不超过模数位长', () {
    final host = ScriptHost({});
    final data = base64Encode(utf8.encode('a'));
    final mod512 = (BigInt.one << 511) | BigInt.one;
    final mod256 = (BigInt.one << 255) | BigInt.one;
    final mod4097 = (BigInt.one << 4096) | BigInt.one;
    for (final bad in [
      {
        'modulusHex': mod256.toRadixString(16),
        'exponentHex': '10001',
      },
      {
        'modulusHex': mod4097.toRadixString(16),
        'exponentHex': '10001',
      },
      {
        'modulusHex': mod512.toRadixString(16),
        'exponentHex': ((BigInt.one << 512) | BigInt.one).toRadixString(16),
      },
    ]) {
      expect(
        () => host.call('crypto.rsaEncrypt', [bad, data]),
        throwsA(
          isA<EduAdapterException>().having(
            (e) => e.cause,
            'cause',
            'SCRIPT_ERROR',
          ),
        ),
      );
    }
  });
}
