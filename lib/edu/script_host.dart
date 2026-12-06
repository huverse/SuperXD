import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as digest;
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;
import 'package:pointycastle/export.dart' as cipher;
import 'package:pointycastle/asn1.dart';

import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/edu/script_http.dart';

// 每方法一份；节点句柄、session 工作副本随 runtime 一起销毁。
class ScriptHost {
  ScriptHost(this.session, {this.deterministicRsa = false});
  final Map<String, String> session;
  final bool deterministicRsa;
  final List<Element> _nodes = [];
  final _nodeIds = Map<Element, int>.identity();
  var _parses = 0;
  var _htmlBytes = 0;
  Object? call(String method, List<Object?> args) {
    if (utf8.encode(jsonEncode(args)).length > scriptBridgeLimit) {
      scriptResourceLimit();
    }
    final result = _call(method, args);
    if (utf8.encode(jsonEncode(result)).length > scriptBridgeLimit) {
      scriptResourceLimit();
    }
    return result;
  }

  Map<String, Object?> _node(Element node) {
    final id = _nodeIds.putIfAbsent(node, () {
      _nodes.add(node);
      return _nodes.length - 1;
    });
    return {
      'id': id,
      'text': node.text.trim().replaceAll(RegExp(r'\s+'), ' '),
      'tag': node.localName,
      'attributes': node.attributes,
    };
  }

  String _string(Object? value) {
    if (value is! String) scriptInvalidCall();
    return value;
  }

  Uint8List _bytes(Object? value) => base64Decode(_string(value));
  Object? _call(String method, List<Object?> args) {
    switch (method) {
      case 'html.parse':
        final text = _string(args.single);
        _htmlBytes += utf8.encode(text).length;
        if (++_parses > 32 || _htmlBytes > 16 * 1024 * 1024) {
          scriptResourceLimit();
        }
        return _node(html.parse(text).documentElement!);
      case 'html.select':
      case 'html.selectOne':
      case 'html.text':
      case 'html.attr':
      case 'html.tag':
      case 'html.children':
        final id = args.first;
        if (id is! int || id < 0 || id >= _nodes.length) scriptInvalidCall();
        final node = _nodes[id];
        return switch (method) {
          'html.select' =>
            node.querySelectorAll(_string(args[1])).map(_node).toList(),
          'html.selectOne' => switch (node.querySelector(_string(args[1]))) {
            final Element found => _node(found),
            _ => null,
          },
          'html.text' => node.text.trim().replaceAll(RegExp(r'\s+'), ' '),
          'html.attr' => node.attributes[_string(args[1])],
          'html.tag' => node.localName,
          _ => node.children.map(_node).toList(),
        };
      case 'encoding.encode':
        return base64Encode(scriptEncode(_string(args[0]), args[1]));
      case 'encoding.decode':
        return scriptDecode(_bytes(args[0]), args[1]);
      case 'encoding.toHex':
        return _bytes(args.single)
            .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
            .join();
      case 'encoding.fromHex':
        final text = _string(args.single);
        if (!RegExp(r'^(?:[0-9a-fA-F]{2})*$').hasMatch(text)) {
          scriptInvalidCall();
        }
        return base64Encode([
          for (var i = 0; i < text.length; i += 2)
            int.parse(text.substring(i, i + 2), radix: 16),
        ]);
      case 'encoding.urlEncode':
        return scriptUrlEncode(_string(args[0]), args[1]);
      case 'crypto.md5':
      case 'crypto.sha1':
      case 'crypto.sha256':
        final algorithm = switch (method) {
          'crypto.md5' => digest.md5,
          'crypto.sha1' => digest.sha1,
          _ => digest.sha256,
        };
        final options = args.length > 1 ? args[1] : null;
        if (options is! Map || options.keys.any((key) => key != 'output')) {
          scriptInvalidCall();
        }
        final value = algorithm.convert(_bytes(args[0]));
        return switch (options['output']) {
          'hex' => value.toString(),
          'base64' => base64Encode(value.bytes),
          _ => scriptInvalidCall(),
        };
      case 'crypto.hmacSha256':
        return base64Encode(
          digest.Hmac(
            digest.sha256,
            _bytes(args[0]),
          ).convert(_bytes(args[1])).bytes,
        );
      case 'crypto.cipher':
        return _cipher(args.single);
      case 'crypto.rsaEncrypt':
        return _rsa(args[0], _bytes(args[1]));
      case 'session.get':
        return session[_key(args.single)];
      case 'session.set':
        final key = _key(args[0]), value = _string(args[1]);
        final next = {...session, key: value};
        if (next.entries.fold<int>(
              0,
              (sum, item) =>
                  sum +
                  utf8.encode(item.key).length +
                  utf8.encode(item.value).length,
            ) >
            65536) {
          scriptResourceLimit();
        }
        session[key] = value;
        return null;
      case 'session.delete':
        session.remove(_key(args.single));
        return null;
      case 'session.clear':
        session.clear();
        return null;
      default:
        scriptInvalidCall();
    }
  }

  String _key(Object? value) {
    final key = _string(value);
    if (key.runes.isEmpty || key.runes.length > 64) scriptInvalidCall();
    return key;
  }

  String _cipher(Object? value) {
    if (value is! Map ||
        value.keys.any(
          (key) => !{
            'algorithm',
            'mode',
            'padding',
            'key',
            'iv',
            'data',
            'decrypt',
          }.contains(key),
        )) {
      scriptInvalidCall();
    }
    cipher.BlockCipher engine = switch (value['algorithm']) {
      'des' => cipher.DESedeEngine(),
      '3des' => cipher.DESedeEngine(),
      'aes' => cipher.AESEngine(),
      _ => scriptInvalidCall(),
    };
    final size = engine.blockSize;
    cipher.CipherParameters params = cipher.KeyParameter(_cipherKey(value));
    switch (value['mode']) {
      case 'cbc':
        engine = cipher.CBCBlockCipher(engine);
        final iv = _bytes(value['iv']);
        if (iv.length != size) scriptInvalidCall();
        params = cipher.ParametersWithIV(params, iv);
      case 'ecb':
        break;
      default:
        scriptInvalidCall();
    }
    final decrypt = value['decrypt'] ?? false;
    if (decrypt is! bool) scriptInvalidCall();
    final padding = value['padding'];
    if (!{'pkcs7', 'zero', 'none'}.contains(padding)) scriptInvalidCall();
    var data = _bytes(value['data']);
    if (!decrypt && padding != 'none') {
      final extra = padding == 'pkcs7'
          ? size - data.length % size
          : (size - data.length % size) % size;
      data = Uint8List.fromList([
        ...data,
        ...List.filled(extra, padding == 'pkcs7' ? extra : 0),
      ]);
    }
    if (data.length % size != 0) scriptInvalidCall();
    engine.init(!decrypt, params);
    var out = Uint8List(data.length);
    for (var offset = 0; offset < data.length; offset += size) {
      engine.processBlock(data, offset, out, offset);
    }
    if (decrypt && padding == 'pkcs7') {
      if (out.isEmpty) scriptInvalidCall();
      final count = out.last;
      if (count < 1 ||
          count > size ||
          out.sublist(out.length - count).any((byte) => byte != count)) {
        scriptInvalidCall();
      }
      out = out.sublist(0, out.length - count);
    } else if (decrypt && padding == 'zero') {
      var length = out.length;
      while (length > 0 && out[length - 1] == 0) {
        length--;
      }
      out = out.sublist(0, length);
    }
    return base64Encode(out);
  }

  Uint8List _cipherKey(Map<dynamic, dynamic> options) {
    final key = _bytes(options['key']);
    if (options['algorithm'] != 'des') return key;
    if (key.length != 8) scriptInvalidCall();
    // E(K) D(K) E(K) 等于单次 DES；复用已有 DESede，不另写算法。
    return Uint8List.fromList([...key, ...key, ...key]);
  }

  String _rsa(Object? value, Uint8List data) {
    if (value is! Map) scriptInvalidCall();
    final BigInt modulus, exponent;
    try {
      if (value.keys.toSet().containsAll({'modulusHex', 'exponentHex'}) &&
          value.length == 2) {
        modulus = BigInt.parse(_string(value['modulusHex']), radix: 16);
        exponent = BigInt.parse(_string(value['exponentHex']), radix: 16);
      } else if (value.length == 1 && value['publicKeyPem'] is String) {
        final pem = value['publicKeyPem'] as String;
        final encoded = pem.replaceAll(RegExp(r'-----[^-]+-----|\s'), '');
        var sequence =
            ASN1Parser(base64Decode(encoded)).nextObject() as ASN1Sequence;
        if (sequence.elements!.first is! ASN1Integer) {
          final bits = sequence.elements![1] as ASN1BitString;
          sequence =
              ASN1Parser(Uint8List.fromList(bits.stringValues!)).nextObject()
                  as ASN1Sequence;
        }
        modulus = (sequence.elements![0] as ASN1Integer).integer!;
        exponent = (sequence.elements![1] as ASN1Integer).integer!;
      } else {
        scriptInvalidCall();
      }
      if (modulus <= BigInt.zero ||
          modulus.isEven ||
          modulus.bitLength < 512 ||
          modulus.bitLength > 4096 ||
          exponent <= BigInt.one ||
          exponent.isEven ||
          exponent.bitLength > modulus.bitLength) {
        scriptInvalidCall();
      }
      final keyParam = cipher.PublicKeyParameter<cipher.RSAPublicKey>(
        cipher.RSAPublicKey(modulus, exponent),
      );
      final engine = cipher.PKCS1Encoding(cipher.RSAEngine())
        ..init(
          true,
          deterministicRsa
              ? cipher.ParametersWithRandom(
                  keyParam,
                  cipher.FortunaRandom()
                    ..seed(
                      cipher.KeyParameter(
                        Uint8List.fromList(List<int>.filled(32, 7)),
                      ),
                    ),
                )
              : keyParam,
        );
      return base64Encode(engine.process(data));
    } on EduAdapterException {
      rethrow;
    } catch (_) {
      scriptInvalidCall();
    }
  }
}
