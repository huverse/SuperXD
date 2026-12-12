import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_cmake/native_toolchain_cmake.dart';

Uri _findBuiltLibrary(Uri outputDirectory, String fileName) {
  final root = Directory.fromUri(outputDirectory);
  final matches = root
      .listSync(recursive: true)
      .whereType<File>()
      .where((file) => file.uri.pathSegments.isNotEmpty)
      .where((file) => file.uri.pathSegments.last == fileName)
      .toList();
  if (matches.isEmpty) {
    throw Exception(
      'Failed to locate built library $fileName under ${root.path}',
    );
  }
  matches.sort((left, right) => left.path.length.compareTo(right.path.length));
  return matches.first.uri;
}

Directory? _detectOhosNativeRoot(Uri? compilerUri) {
  if (compilerUri == null) return null;
  final clangFile = File.fromUri(compilerUri);
  final nativeDir = clangFile.parent.parent.parent;
  final segments = nativeDir.uri.pathSegments
      .where((s) => s.isNotEmpty)
      .toList();
  if (segments.length < 2 ||
      segments[segments.length - 2] != 'openharmony' ||
      segments[segments.length - 1] != 'native') {
    return null;
  }
  final toolchain = File(
    '${nativeDir.path}${Platform.pathSeparator}build'
    '${Platform.pathSeparator}cmake'
    '${Platform.pathSeparator}ohos.toolchain.cmake',
  );
  return toolchain.existsSync() ? nativeDir : null;
}

Future<void> _buildForOhos({
  required Directory ohosNativeRoot,
  required Uri sourceDir,
  required BuildInput input,
  required Logger logger,
}) async {
  final ohosArch = switch (input.config.code.targetArchitecture) {
    Architecture.arm64 => 'arm64-v8a',
    Architecture.arm => 'armeabi-v7a',
    Architecture.x64 => 'x86_64',
    final other => throw UnsupportedError(
      'Unsupported OHOS architecture for superxd_qjs: $other',
    ),
  };

  final sep = Platform.pathSeparator;
  final exeSuffix = Platform.isWindows ? '.exe' : '';
  final bundledCmake = File(
    '${ohosNativeRoot.path}${sep}build-tools${sep}cmake${sep}bin${sep}cmake$exeSuffix',
  );
  final bundledNinja = File(
    '${ohosNativeRoot.path}${sep}build-tools${sep}cmake${sep}bin${sep}ninja$exeSuffix',
  );
  final cmakeBin = bundledCmake.existsSync() ? bundledCmake.path : 'cmake';
  final toolchainFile =
      '${ohosNativeRoot.path}${sep}build${sep}cmake${sep}ohos.toolchain.cmake';
  final outDir = input.outputDirectory.toFilePath();
  final buildDir = '$outDir${sep}ohos_build_$ohosArch';

  // ohos.toolchain.cmake sets --target and --sysroot explicitly; strip any
  // wrapper CCC_OVERRIDE_OPTIONS injected for third-party C hooks.
  final env = Map<String, String>.from(Platform.environment)
    ..remove('CCC_OVERRIDE_OPTIONS');

  final configureArgs = <String>[
    '-S',
    sourceDir.toFilePath(),
    '-B',
    buildDir,
    if (bundledNinja.existsSync()) ...[
      '-G',
      'Ninja',
      '-DCMAKE_MAKE_PROGRAM=${bundledNinja.path}',
    ],
    '-DCMAKE_TOOLCHAIN_FILE=$toolchainFile',
    '-DOHOS_ARCH=$ohosArch',
    '-DOHOS_STL=c++_static',
    '-DCMAKE_BUILD_TYPE=Release',
    '-DQJS_SOURCE_DIR_CMAKE=${sourceDir.toFilePath()}',
    '-DCMAKE_INSTALL_PREFIX=$outDir${sep}install',
  ];
  logger.info('Configuring superxd_qjs for OHOS ($ohosArch): $cmakeBin');
  final configure = await Process.run(cmakeBin, configureArgs, environment: env);
  if (configure.exitCode != 0) {
    throw Exception(
      'OHOS CMake configure failed (${configure.exitCode}):\n'
      '${configure.stdout}\n${configure.stderr}',
    );
  }

  final buildResult = await Process.run(
    cmakeBin,
    ['--build', buildDir, '--config', 'Release', '--parallel'],
    environment: env,
  );
  if (buildResult.exitCode != 0) {
    throw Exception(
      'OHOS CMake build failed (${buildResult.exitCode}):\n'
      '${buildResult.stdout}\n${buildResult.stderr}',
    );
  }
}

void main(List<String> args) async {
  await build(args, (input, output) async {
    hierarchicalLoggingEnabled = true;

    final logger = Logger('superxd_qjs')
      ..level = Level.ALL
      ..onRecord.listen((record) {
        print('${record.level.name}: ${record.time}: ${record.message}');
      });

    if (!input.config.buildCodeAssets) {
      logger.info(
        'Skipping native build because code assets are not requested for this hook invocation.',
      );
      return;
    }

    final sourceDir = input.packageRoot.resolve('src/');
    // Directory metadata alone does not change when an existing C file is edited.
    output.dependencies.addAll(
      Directory.fromUri(
        sourceDir,
      ).listSync(recursive: true).whereType<File>().map((file) => file.uri),
    );
    output.dependencies.add(input.packageRoot.resolve('QUICKJS_SHA256SUMS'));

    final ohosNativeRoot = _detectOhosNativeRoot(
      input.config.code.cCompiler?.compiler,
    );
    if (ohosNativeRoot != null) {
      await _buildForOhos(
        ohosNativeRoot: ohosNativeRoot,
        sourceDir: sourceDir,
        input: input,
        logger: logger,
      );
    } else {
      final builder = CMakeBuilder.create(
        name: 'superxd_qjs',
        sourceDir: sourceDir,
        defines: {
          'CMAKE_BUILD_TYPE': 'Release',
          'QJS_SOURCE_DIR_CMAKE': sourceDir.toFilePath(),
          'CMAKE_INSTALL_PREFIX': '${input.outputDirectory.toFilePath()}/install',
        },
        logger: logger,
      );
      await builder.run(input: input, output: output);
    }

    final dylibName = input.config.code.targetOS.dylibFileName('superxd_qjs');
    final libraryUri = _findBuiltLibrary(input.outputDirectory, dylibName);
    output.assets.code.add(
      CodeAsset(
        package: input.packageName,
        name: 'superxd_qjs',
        linkMode: DynamicLoadingBundled(),
        file: libraryUri,
      ),
    );
    final buildJson = input.config.json;
    logger.info('Build output: $buildJson');
  });
}
