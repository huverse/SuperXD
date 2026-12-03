import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_cmake/native_toolchain_cmake.dart';
import 'package:logging/logging.dart';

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
