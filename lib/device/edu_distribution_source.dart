import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/edu_plugin.dart';

class EduDistributionLocation {
  const EduDistributionLocation(this.catalog, this.plugins);
  factory EduDistributionLocation.relay(String base) => EduDistributionLocation(
    Uri.parse('$base/v1/app/edu/catalog'),
    Uri.parse('$base/v1/app/edu/plugins/'),
  );
  final Uri catalog, plugins;
}

// [人工决策-2026-12-04 15:14:31] 中转优先，GitHub Pages 作第二来源；未配中转时也能使用 Pages。
List<EduDistributionLocation> eduDistributionLocations(String? relay) => [
  if (relay != null) EduDistributionLocation.relay(relay),
  EduDistributionLocation(
    Uri.parse('https://huverse.github.io/superxd-edu-plugins/edu/catalog.json'),
    Uri.parse('https://huverse.github.io/superxd-edu-plugins/edu/plugins/'),
  ),
];

class RelayEduDistribution implements EduDistributionSource {
  RelayEduDistribution(
    this.locations, {
    this.keys = trustedSigningKeys,
    http.Client? client,
  }) : _http = CampusHttp('edu_plugins', client: client);
  final List<EduDistributionLocation> locations;
  final List<TrustedSigningKey> keys;
  final CampusHttp _http;
  Set<EduDistributionLocation> _rejected = {};
  void close() => _http.close();

  @override
  Future<EduCatalogCopy> verify(Uint8List bytes) async {
    if (bytes.length > eduCatalogEnvelopeLimit) {
      throw const EduPluginInvalid('catalog', '目录文件过大');
    }
    final payload = await openSignedEnvelope(
      jsonDecode(utf8.decode(bytes)),
      SignedContent.eduPlugin,
      keys: keys,
    );
    return EduCatalogCopy(EduCatalog.decode(payload), bytes);
  }

  @override
  Future<({EduCatalogCopy? copy, String? etag})> refresh(String? etag) async {
    final rejected = <EduDistributionLocation>{};
    _rejected = rejected;
    var failure = const EduPluginInvalid('catalog', '没有可用的目录来源');
    for (final source in locations) {
      try {
        final response = await _http.send(
          'GET',
          source.catalog,
          timeout: const Duration(seconds: 15),
          limit: eduCatalogEnvelopeLimit,
          headers: {'If-None-Match': ?etag},
          followRedirects: false,
        );
        if (response.statusCode == 304 && etag != null) {
          return (copy: null, etag: etag);
        }
        if (response.statusCode != 200) {
          failure = EduPluginInvalid(
            'catalog',
            '目录服务器返回 ${response.statusCode}',
          );
          campusLog('[EduPlugins] action=refresh status=${response.statusCode}');
          continue;
        }
        return (
          copy: await verify(response.bodyBytes),
          etag: response.headers['etag'],
        );
      } catch (error, stack) {
        if (error is SignedEnvelopeException || error is FormatException) {
          rejected.add(source);
        }
        failure = error is EduPluginInvalid
            ? error
            : EduPluginInvalid(
                'catalog',
                error is SignedEnvelopeException ? '目录签名未通过' : '无法读取教务插件目录',
              );
        campusLog(
          '[EduPlugins] action=refresh errorType=${error.runtimeType}${error is EduPluginInvalid ? ' field=${error.field}' : ''}\n$stack',
        );
      }
    }
    throw failure;
  }

  @override
  Future<Uint8List> download(
    EduCatalogPlugin plugin, {
    required Future<void> cancel,
    required void Function(int) progress,
  }) async {
    var reason = '没有可用的插件来源';
    for (final source in locations.where((item) => !_rejected.contains(item))) {
      try {
        final response = await _http.send(
          'GET',
          source.plugins.resolve(plugin.file),
          timeout: const Duration(minutes: 1),
          limit: plugin.size,
          cancel: cancel,
          followRedirects: false,
          collect: (stream, limit) async {
            final bytes = BytesBuilder(copy: false);
            await for (final chunk in stream) {
              if (bytes.length + chunk.length > limit) {
                throw CampusHttpTooLarge(limit);
              }
              bytes.add(chunk);
              progress(bytes.length);
            }
            return bytes.takeBytes();
          },
        );
        if (response.statusCode != 200) {
          throw EduPluginInvalid('包', '下载服务器返回 ${response.statusCode}');
        }
        if (response.bodyBytes.length != plugin.size ||
            sha256.convert(response.bodyBytes).toString() != plugin.sha256) {
          throw const EduPluginInvalid('包', '下载大小或哈希与目录不符');
        }
        return response.bodyBytes;
      } on http.RequestAbortedException {
        throw const EduPluginInvalid('包', '下载已取消');
      } catch (error, stack) {
        reason = error is EduPluginInvalid
            ? error.reason
            : error is CampusHttpTooLarge
            ? '下载大小超过目录声明'
            : '插件下载失败，请稍后重试';
        campusLog(
          '[EduPlugins] action=download errorType=${error.runtimeType}\n$stack',
        );
      }
    }
    throw EduPluginInvalid('包', reason);
  }
}
