#!/usr/bin/env bash
# CI 与发版用：跑一条会触发原生构建钩子或插件下载的命令（flutter test、flutter build、dart run），
# 只在原生库或源码包下载校验失败时整条重跑，最多 3 次。测试、分析或编译本身失败照常立即失败。
# 用法：bash tool/ci_native_retry.sh flutter test ...
# [人工决策-2026-12-01 17:14:12] 随 CI 提速一起加（用户 12-01 选「缓存常失败的下载」）：缓存命中时不再联网，
# 但包版本一变或新作业第一次跑仍要从 GitHub 现下，12-01 当天 runner 上的下载多次被截断或返回 618，缓存第一次都建不起来。
# 识别 sqlite3、wxscan、media_kit 的 libmpv 与 superxd_manga_native 下载及校验错误。
# [人工决策-2026-12-27 20:38:55] 另认 CocoaPods 取 podspec 失败（用户选定）：12-24 main 三次 iOS 变红都是 raw.githubusercontent.com 回 429 限流，与代码无关。限流恢复慢，这类等得更久。
set -uo pipefail
log=$(mktemp)
trap 'rm -f "$log"' EXIT
status=1
for attempt in 1 2 3; do
  "$@" 2>&1 | tee "$log"
  status=${PIPESTATUS[0]}
  if [ "$status" -eq 0 ]; then exit 0; fi
  if ! grep -qE 'Hash of downloaded file|wxscan: GET .* returned|wxscan: checksum mismatch|Server returned HTTP response code|MD5 verification failed|superxd_manga_native: (download failed|checksum mismatch)|\[!\] CDN: trunk' "$log"; then exit "$status"; fi
  echo "[NativeRetry] action=download_failed attempt=$attempt status=$status"
  wait=15
  if grep -qF '[!] CDN: trunk' "$log"; then wait=60; fi
  if [ "$attempt" -lt 3 ]; then sleep $((attempt * ${NATIVE_RETRY_WAIT:-$wait})); fi
done
exit "$status"
