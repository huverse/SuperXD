import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:crypto/crypto.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_cmake/native_toolchain_cmake.dart';

const _package = 'superxd_manga_native';
const _cacheVariable = 'SUPERXD_MANGA_NATIVE_CACHE_DIR';
const _manifest = 'SOURCES_UPSTREAM.json';
const _checksums = 'SOURCES_SHA256SUMS';

typedef _Source = ({String name, String file, String hash, Uri url});
typedef _Manifest = ({String hash, List<_Source> sources});

_Manifest _readManifest(Uri root) {
  final bytes = File.fromUri(root.resolve(_manifest)).readAsBytesSync();
  final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  final names = <String>{};
  final files = <String>{};
  final sources = <_Source>[];
  final sums = <String>[];
  final entries = (json['sources'] as List<Object?>)
      .cast<Map<String, dynamic>>();
  for (final entry in entries) {
    final name = entry['name'] as String;
    final file = entry['file'] as String;
    final hash = entry['sha256'] as String;
    final url = Uri.parse(entry['url'] as String);
    if (!RegExp(r'^[a-z0-9-]+$').hasMatch(name) ||
        !RegExp(r'^[a-z0-9.-]+\.tar\.gz$').hasMatch(file) ||
        !file.startsWith('$name-') ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) ||
        url.scheme != 'https' ||
        url.host.isEmpty ||
        (entry['version'] as String).isEmpty ||
        (entry['license'] as String).isEmpty ||
        !names.add(name) ||
        !files.add(file)) {
      throw FormatException('$_package: invalid source $name');
    }
    sources.add((name: name, file: file, hash: hash, url: url));
    sums.add('$hash  $file');
  }
  final lines = File.fromUri(root.resolve(_checksums)).readAsLinesSync();
  if (sources.length != 16 || lines.join('\n') != sums.join('\n')) {
    throw const FormatException(
      '$_package: $_checksums disagrees with $_manifest',
    );
  }
  return (hash: sha256.convert(bytes).toString(), sources: sources);
}

Future<void> _download(_Source source, File part) async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..autoUncompress = false;
  final timer = Timer(
    const Duration(minutes: 3),
    () => client.close(force: true),
  );
  try {
    final response = await (await client.getUrl(source.url)).close();
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('HTTP ${response.statusCode}');
    }
    var size = 0;
    final chunks = response.timeout(const Duration(seconds: 30)).map((chunk) {
      size += chunk.length;
      if (size > 32 * 1024 * 1024) {
        throw const HttpException('source archive too large');
      }
      return chunk;
    });
    final sink = part.openWrite();
    try {
      await sink.addStream(chunks);
    } finally {
      await sink.close();
    }
  } catch (error) {
    throw Exception(
      '$_package: download failed: ${source.file} (${error.runtimeType})',
    );
  } finally {
    timer.cancel();
    client.close(force: true);
  }
}

// 只读外部缓存。下载和复制都在私有临时目录中验完再发布。
Future<File> _archive(
  _Source source,
  Uri downloads, {
  bool offline = false,
}) async {
  final cache = Platform.environment[_cacheVariable];
  final external = cache == null || cache.isEmpty
      ? null
      : File.fromUri(Directory(cache).uri.resolve(source.file));
  final cached = File.fromUri(downloads.resolve(source.file));
  final hasExternal = external != null && await external.exists();
  if (offline && !hasExternal) {
    throw StateError('$_package: $_cacheVariable missing ${source.file}');
  }
  final staging = await Directory.fromUri(downloads).createTemp('.part-');
  try {
    final part = File.fromUri(staging.uri.resolve(source.file));
    final reuse = !hasExternal && await cached.exists();
    if (hasExternal) {
      await external.copy(part.path);
    } else if (!reuse) {
      await _download(source, part);
    }
    final digest = await sha256.bind((reuse ? cached : part).openRead()).single;
    if (digest.toString() != source.hash) {
      if (reuse) await cached.delete();
      throw Exception('$_package: checksum mismatch: ${source.file}');
    }
    if (reuse ||
        (hasExternal &&
            await cached.exists() &&
            await FileSystemEntity.identical(external.path, cached.path))) {
      return cached;
    }
    return await part.rename(cached.path);
  } finally {
    await staging.delete(recursive: true);
  }
}

Future<Uri> _prepareSources(BuildInput input, _Manifest manifest) async {
  final shared = input.outputDirectoryShared;
  // hooks_runner 的共享目录以 build/ 结尾，下载缓存与它同级，供 CI 单独恢复。
  final downloads = shared.resolve(
    shared.path.endsWith('/build/') ? '../downloads/' : 'downloads/',
  );
  final sources = shared.resolve('src-${manifest.hash.substring(0, 16)}/');
  final ready = File.fromUri(sources.resolve('.ready'));
  final lock = await File.fromUri(
    shared.resolve('sources.lock'),
  ).open(mode: FileMode.append);
  try {
    await lock.lock(FileLock.blockingExclusive);
    if (await ready.exists() && await ready.readAsString() == manifest.hash) {
      return sources;
    }
    await Directory.fromUri(downloads).create(recursive: true);
    final stage = await Directory.fromUri(shared).createTemp('.unpack-');
    try {
      for (final source in manifest.sources) {
        final archive = await _archive(source, downloads);
        final name = source.name;
        final relative = const {'brotli', 'highway', 'skcms'}.contains(name)
            ? 'libjxl/third_party/$name/'
            : '$name/';
        final dir = await Directory.fromUri(
          stage.uri.resolve(relative),
        ).create(recursive: true);
        final result = await Process.run('tar', [
          '-xzf',
          archive.path,
          '-C',
          dir.path,
          '--strip-components=1',
        ]);
        if (result.exitCode != 0) {
          throw Exception(
            '$_package: tar failed for ${source.file}: ${result.stderr}',
          );
        }
      }
      final contrib = File.fromUri(
        stage.uri.resolve('zlib/contrib/CMakeLists.txt'),
      );
      if (!await contrib.exists()) await contrib.create(recursive: true);
      await File.fromUri(
        stage.uri.resolve('.ready'),
      ).writeAsString(manifest.hash);
      final target = Directory.fromUri(sources);
      if (await target.exists()) await target.delete(recursive: true);
      await stage.rename(target.path);
    } finally {
      if (await stage.exists()) await stage.delete(recursive: true);
    }
    return sources;
  } finally {
    await lock.close();
  }
}

Directory? _detectOhosNativeRoot(Uri? compilerUri) {
  if (compilerUri == null) return null;
  final native = File.fromUri(compilerUri).parent.parent.parent;
  if (!native.uri.path.endsWith('/openharmony/native/')) return null;
  final toolchain = File.fromUri(
    native.uri.resolve('build/cmake/ohos.toolchain.cmake'),
  );
  return toolchain.existsSync() ? native : null;
}

int get _jobs => Platform.numberOfProcessors.clamp(1, 8);

// Ninja 把编译错误送往 stdout。仅提取编译诊断，避免附上命令行和环境变量。
Iterable<String> _diagnostics(String text) {
  final errors = RegExp(r'\berror:|^FAILED:|undefined reference|^CMake Error');
  return const LineSplitter().convert(text).where(errors.hasMatch).take(12);
}

Future<void> _buildForOhos(
  Directory native,
  Architecture architecture,
  Uri sourceDir,
  Uri outDir,
  Map<String, String> defines,
  String target,
) async {
  final arch = switch (architecture) {
    Architecture.arm64 => 'arm64-v8a',
    Architecture.arm => 'armeabi-v7a',
    Architecture.x64 => 'x86_64',
    _ => throw UnsupportedError(
      '$_package: unsupported OHOS target $architecture',
    ),
  };
  final tools = native.uri.resolve('build-tools/cmake/bin/');
  final ext = Platform.isWindows ? '.exe' : '';
  final cmake = File.fromUri(tools.resolve('cmake$ext'));
  final ninja = File.fromUri(tools.resolve('ninja$ext'));
  final toolchain = native.uri.resolve('build/cmake/ohos.toolchain.cmake');
  // 工具链已显式指定 --target、--sysroot，不能叠加外层 C 钩子的参数。
  final env = Map.of(Platform.environment)..remove('CCC_OVERRIDE_OPTIONS');
  Future<void> run(List<String> args) async {
    final result = await Process.run(
      cmake.existsSync() ? cmake.path : 'cmake',
      args,
      environment: env,
      includeParentEnvironment: false,
    );
    if (result.exitCode != 0) {
      final errors = _diagnostics(result.stdout as String).join('\n');
      throw Exception(
        '$_package: OHOS $target failed (${result.exitCode})\n'
        '$errors\n${result.stderr}',
      );
    }
  }

  await run([
    '-S',
    sourceDir.toFilePath(),
    '-B',
    outDir.toFilePath(),
    if (ninja.existsSync()) ...[
      '-G',
      'Ninja',
      '-DCMAKE_MAKE_PROGRAM=${ninja.path}',
    ],
    '-DCMAKE_TOOLCHAIN_FILE=${toolchain.toFilePath()}',
    '-DOHOS_ARCH=$arch',
    '-DOHOS_STL=c++_static',
    for (final def in defines.entries) '-D${def.key}=${def.value}',
  ]);
  await run([
    '--build',
    outDir.toFilePath(),
    '--config',
    'Release',
    '--target',
    target,
    '--parallel',
    '$_jobs',
  ]);
}

Uri _findBuiltLibrary(Uri dir, String name) {
  for (final path in [name, 'Release/$name']) {
    final file = File.fromUri(dir.resolve(path));
    if (file.existsSync()) return file.uri;
  }
  final root = Directory.fromUri(dir);
  if (root.existsSync()) {
    final matches = root
        .listSync(recursive: true)
        .whereType<File>()
        .where(
          (file) =>
              file.uri.pathSegments.isNotEmpty &&
              file.uri.pathSegments.last == name,
        )
        .toList();
    if (matches.isNotEmpty) {
      matches.sort((a, b) => a.path.length.compareTo(b.path.length));
      return matches.first.uri;
    }
  }
  throw StateError('$_package: $name missing under $dir');
}

Future<void> _build(BuildInput input, BuildOutputBuilder output) async {
  if (!input.config.buildCodeAssets) return;
  final root = input.packageRoot;
  final src = root.resolve('src/');
  output.dependencies.addAll([
    root.resolve(_manifest),
    root.resolve(_checksums),
    for (final file in Directory.fromUri(src).listSync(recursive: true))
      if (file is File) file.uri,
  ]);
  final manifest = _readManifest(root);
  final sources = await _prepareSources(input, manifest);
  final code = input.config.code;
  final ohos = _detectOhosNativeRoot(code.cCompiler?.compiler);
  final arch = code.targetArchitecture;
  final out = input.outputDirectory.resolve(
    '${manifest.hash.substring(0, 16)}/',
  );
  final jpegBuildDir = out.resolve('jpeg/');
  final mainBuildDir = out.resolve('native/');

  Future<void> compile(
    Uri sourceDir,
    Uri outDir,
    String target,
    Map<String, String> options,
  ) async {
    final defines = {
      'CMAKE_BUILD_TYPE': 'Release',
      'CMAKE_POSITION_INDEPENDENT_CODE': 'ON',
      'CMAKE_C_VISIBILITY_PRESET': 'hidden',
      'CMAKE_INSTALL_PREFIX': outDir.resolve('install/').toFilePath(),
      ...options,
    };
    if (ohos != null) {
      await _buildForOhos(ohos, arch, sourceDir, outDir, defines, target);
    } else {
      final logger = Logger.detached(_package)..level = Level.FINE;
      final errors = <String>[];
      final subscription = logger.onRecord.listen((record) {
        if (record.level == Level.FINE && errors.length < 12) {
          errors.addAll(_diagnostics(record.message));
        }
      });
      final builder = CMakeBuilder.create(
        name: target,
        sourceDir: sourceDir,
        outDir: outDir,
        targets: [target],
        defines: defines,
        parallelJobs: _jobs,
        logger: logger,
        // 让 libarchive 等实际链接探测函数。只生成静态库会误判系统 API 可用。
        appleArgs: const AppleBuilderArgs(
          enableVisibility: false,
          enableStrictTryCompile: true,
        ),
      );
      try {
        await builder.run(input: input, output: output);
      } catch (_) {
        for (final error in errors) {
          stderr.writeln(error);
        }
        rethrow;
      } finally {
        await subscription.cancel();
      }
    }
  }

  // libjpeg-turbo 不支持 add_subdirectory，先编出静态库和目标平台头文件。
  await compile(
    sources.resolve('libjpeg-turbo/'),
    jpegBuildDir,
    'jpeg-static',
    {
      'ENABLE_SHARED': 'OFF',
      'ENABLE_STATIC': 'ON',
      'WITH_TURBOJPEG': 'OFF',
      'WITH_TOOLS': 'OFF',
      'WITH_TESTS': 'OFF',
      'WITH_ARITH_ENC': 'OFF',
      'WITH_ARITH_DEC': 'ON',
      'WITH_SIMD': arch == Architecture.arm64 ? 'ON' : 'OFF',
    },
  );
  final jpeg = _findBuiltLibrary(jpegBuildDir, 'libjpeg.a');
  await compile(src, mainBuildDir, _package, {
    'SXD_SOURCES_DIR': sources.toFilePath(),
    'JPEG_BUILD_DIR': jpegBuildDir.toFilePath(),
    'JPEG_LIB_PATH': jpeg.toFilePath(),
  });
  final name = code.targetOS.dylibFileName(_package);
  output.assets.code.add(
    CodeAsset(
      package: input.packageName,
      name: '$_package.dart',
      linkMode: DynamicLoadingBundled(),
      file: _findBuiltLibrary(mainBuildDir, name),
    ),
  );
}

Future<void> main(List<String> args) async {
  if (args.length == 1 && args.first == '--check-manifest') {
    _readManifest(Platform.script.resolve('../'));
    return;
  }
  // hooks_runner 可能过滤自定义环境变量，支持离线预填缓存。
  if (args.length == 2 && args.first == '--prepare-cache') {
    final downloads = await Directory(
      args.last,
    ).absolute.create(recursive: true);
    for (final source in _readManifest(
      Platform.script.resolve('../'),
    ).sources) {
      await _archive(source, downloads.uri, offline: true);
    }
    return;
  }
  await build(args, _build);
}
