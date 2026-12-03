import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/edu/script_host.dart';

void main() {
  test('HTML 句柄、同步编码、session 与 DES 已知向量', () {
    final host = ScriptHost({});
    final root = host.call('html.parse', [
      '<div><b class="item" data-a="synthetic"> A   B </b></div>',
    ]);
    final item = host.call('html.selectOne', [(root as Map)['id'], '.item']);
    expect(host.call('html.text', [(item as Map)['id']]), 'A B');
    expect(
      host.call('html.attr', [(item)['id'], 'data-a']),
      'synthetic',
    );
    expect(host.call('html.tag', [(item)['id']]), 'b');
    final key = host.call('encoding.fromHex', ['133457799BBCDFF1']),
        data = host.call('encoding.fromHex', ['0123456789ABCDEF']);
    final encoded = host.call('crypto.cipher', [
      {
        'algorithm': 'des',
        'mode': 'ecb',
        'padding': 'none',
        'key': key,
        'data': data,
      },
    ]);
    expect(host.call('encoding.toHex', [encoded]), '85e813540f0ab405');
    expect(
      host.call('crypto.cipher', [
        {
          'algorithm': 'des',
          'mode': 'ecb',
          'padding': 'none',
          'key': key,
          'data': encoded,
          'decrypt': true,
        },
      ]),
      data,
    );
    host.call('session.set', ['key', 'synthetic']);
    expect(host.call('session.get', ['key']), 'synthetic');
    host.call('session.clear', []);
    expect(host.call('session.get', ['key']), null);
    expect(
      host.call('crypto.md5', [
        base64Encode(utf8.encode('abc')),
        {'output': 'hex'},
      ]),
      '900150983cd24fb0d6963f7d28e17f72',
    );
  });
  test('HTML 次数、session 总量与畸形编码被拦', () {
    final host = ScriptHost({});
    for (var i = 0; i < 32; i++) {
      host.call('html.parse', ['<p>synthetic</p>']);
    }
    expect(
      () => host.call('html.parse', ['<p>synthetic</p>']),
      throwsA(anything),
    );
    expect(
      () => host.call('session.set', ['k', 'x' * 65536]),
      throwsA(anything),
    );
    expect(() => host.call('encoding.fromHex', ['xyz']), throwsA(anything));
  });
}
