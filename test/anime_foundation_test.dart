import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'anime_platform_cases.dart';
import 'anime_storage_cases.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  group('动漫平台契约', animePlatformTests);
  group('动漫本机工作区', animeStorageTests);
}
