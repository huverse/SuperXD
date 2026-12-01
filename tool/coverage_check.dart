import 'dart:io';

// CI 的覆盖率门槛（.github/workflows/ci.yml 的 Flutter 作业调用，也可手动运行）：读 flutter test --coverage 写出的 lcov，
// 只算 lib 下的文件，合计行覆盖率低于门槛就失败。
// CI 分片跑测试时每片一份 lcov，传多个 --lcov 按「文件 + 行」合并：同一行在任一片里执行过就算覆盖，结果与一次跑全量相同。
// 运行：
//   flutter test --coverage
//   dart run tool/coverage_check.dart [--lcov coverage/lcov.info ...]

// [人工决策-2026-11-10 12:58:48] CI 加覆盖率门槛（用户同意按最佳实践处理）：只守 lib 合计行覆盖率不往下掉，门槛取比现状略低的整数，
// 留一点余量给正常的增删；没选按文件或按改动行设门槛（单文件波动大，误报多）。覆盖率实打实涨上去后再调高，不为过线调低。
const minimumLinePercent = 85;

void main(List<String> args) {
  final lcovPaths = [
    for (var index = 0; index + 1 < args.length; index += 2)
      if (args[index] == '--lcov') args[index + 1],
  ];
  if (lcovPaths.isEmpty) lcovPaths.add('coverage/lcov.info');
  // 文件 → 行号 → 是否执行过
  final covered = <String, Map<int, bool>>{};
  for (final lcovPath in lcovPaths) {
    final lcov = File(lcovPath);
    if (!lcov.existsSync()) {
      stderr.writeln('[Coverage] failed reason=missing_lcov path=$lcovPath');
      exitCode = 2;
      return;
    }
    Map<int, bool>? fileLines;
    for (final line in lcov.readAsLinesSync()) {
      if (line.startsWith('SF:')) {
        final source = line.substring(3).replaceAll(r'\', '/');
        fileLines = source.startsWith('lib/') ? covered.putIfAbsent(source, () => {}) : null;
      } else if (fileLines != null && line.startsWith('DA:')) {
        final fields = line.substring(3).split(',');
        final lineNumber = int.parse(fields[0]);
        fileLines[lineNumber] = (fileLines[lineNumber] ?? false) || int.parse(fields[1]) > 0;
      }
    }
  }
  final lines = covered.values.fold(0, (sum, fileLines) => sum + fileLines.length);
  final hit = covered.values.fold(0, (sum, fileLines) => sum + fileLines.values.where((executed) => executed).length);
  if (lines == 0) {
    stderr.writeln('[Coverage] failed reason=no_lib_lines paths=${lcovPaths.length}');
    exitCode = 2;
    return;
  }
  final percent = hit * 100 / lines;
  stdout.writeln('[Coverage] files=${covered.length} lines=$lines hit=$hit percent=${percent.toStringAsFixed(2)} minimum=$minimumLinePercent shards=${lcovPaths.length}');
  if (percent < minimumLinePercent) {
    stderr.writeln('[Coverage] failed reason=below_minimum percent=${percent.toStringAsFixed(2)} minimum=$minimumLinePercent');
    exitCode = 1;
  }
}
