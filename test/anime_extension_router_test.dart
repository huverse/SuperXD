import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as cryptography;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/anime_media_resolve.dart';
import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/gateway/anime/anime_extension_search.dart';
import 'package:superxd/gateway/anime/anime_extension_service.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_script_arbiter.dart';
import 'package:superxd/gateway/anime/anime_source_router.dart';
import 'package:superxd/gateway/endpoint_route_hub.dart';
import 'package:superxd/local/anime_plugin_package.dart';
import 'package:superxd/local/anime_plugin_store.dart';
import 'package:superxd_qjs/superxd_qjs.dart';

part 'anime_package_cases.dart';
part 'anime_store_cases.dart';
part 'anime_arbiter_cases.dart';
part 'anime_extension_cases.dart';
part 'anime_search_cases.dart';
part 'anime_router_cases.dart';

void main() {
  animePackageTests();
  animeStoreTests();
  animeArbiterTests();
  animeExtensionTests();
  animeSearchTests();
  animeRouterTests();
}
