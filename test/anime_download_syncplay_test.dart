import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/anime_export.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/gateway/anime/anime_dandan_client.dart';
import 'package:superxd/gateway/anime/anime_download_queue.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart' show AnimeSourceCookieJar;
import 'package:superxd/gateway/anime/anime_syncplay_client.dart';
import 'package:superxd/local/anime_offline_store.dart';

part 'anime_download_cases.dart';
part 'anime_syncplay_cases.dart';

void main() {
  animeDownloadTests();
  animeSyncplayTests();
}
