#!/usr/bin/env bash
# CI 与发版用：跑一条会触发原生构建钩子或插件下载的命令（flutter test、flutter build、dart run），
# 只在预编译库下载失败时整条重跑，最多 3 次；测试、分析或编译本身失败照常立即失败。
# 用法：bash tool/ci_native_retry.sh flutter test ...
# [人工决策-2026-12-01 17:14:12] 随 CI 提速一起加（用户 12-01 选「缓存常失败的下载」）：缓存命中时不再联网，
# 但包版本一变或新作业第一次跑仍要从 GitHub 现下，12-01 当天 runner 上的下载多次被截断或返回 618，缓存第一次都建不起来。
# 认的报错：sqlite3 钩子的哈希不符、wxscan 钩子的非 200 与校验不符、media_kit 的 libmpv 下载非 200 与 md5 不符。
set -uo pipefail
log=$(mktemp)
status=1
for attempt in 1 2 3; do
  "$@" 2>&1 | tee "$log"
  status=${PIPESTATUS[0]}
  if [ "$status" -eq 0 ]; then exit 0; fi
  if ! grep -qE 'Hash of downloaded file|wxscan: GET .* returned|wxscan: checksum mismatch|Server returned HTTP response code|MD5 verification failed' "$log"; then exit "$status"; fi
  echo "[NativeRetry] action=download_failed attempt=$attempt status=$status"
  if [ "$attempt" -lt 3 ]; then sleep $((attempt * 15)); fi
done
exit "$status"
