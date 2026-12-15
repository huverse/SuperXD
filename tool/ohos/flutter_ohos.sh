#!/usr/bin/env bash
set -euo pipefail

# Isolated HarmonyOS Flutter build/dev wrapper for SuperXD.
# - Keeps root pubspec.yaml / pubspec.lock untouched for official Flutter 3.47.2 CI.
# - Restores the caller's dependency files and SDK resolution on exit.
# - Cross-compiles third-party native_toolchain_c hooks (e.g. forge2d / Box2D) for OHOS musl via
#   CCC_OVERRIDE_OPTIONS without modifying upstream packages.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

FLUTTER_OHOS_DIR="${FLUTTER_OHOS_DIR:-$HOME/development/flutter-ohos}"
OHOS_CLT_DIR="${OHOS_CLT_DIR:-$HOME/.local/share/harmonyos-clt/command-line-tools}"
SIGNING_DIR="${SUPERXD_OHOS_SIGNING_DIR:-$HOME/.local/share/superxd-signing/ohos}"

if [[ ! -x "$FLUTTER_OHOS_DIR/bin/flutter" ]]; then
  echo "Error: flutter-ohos not found at $FLUTTER_OHOS_DIR/bin/flutter" >&2
  exit 1
fi
if [[ ! -d "$OHOS_CLT_DIR/sdk" ]]; then
  echo "Error: Huawei Command Line Tools not found at $OHOS_CLT_DIR" >&2
  exit 1
fi

export DEVECO_SDK_HOME="$OHOS_CLT_DIR/sdk"
export PATH="$OHOS_CLT_DIR/bin:$OHOS_CLT_DIR/tool/node/bin:$OHOS_CLT_DIR/sdk/default/openharmony/toolchains:$FLUTTER_OHOS_DIR/bin:$PATH"
# Keep upstream Flutter mirror separate from OHOS OBS artifacts, and use pub.dev
# so recently published *_harmonyos federated plugins resolve reliably.
export PUB_HOSTED_URL="${SUPERXD_OHOS_PUB_HOSTED_URL:-https://pub.dev}"
export FLUTTER_OHOS_STORAGE_BASE_URL="${FLUTTER_OHOS_STORAGE_BASE_URL:-https://flutter-ohos.obs.cn-south-1.myhuaweicloud.com}"
# GitCode rejects anonymous git-lfs smudge downloads (e.g. unused example/ assets in
# fluttertpc_chewie); skip LFS smudge so CI/Linux hosts with git-lfs check out cleanly.
export GIT_LFS_SKIP_SMUDGE=1

sandbox_stage=suite
sandbox_dir="$REPO_ROOT/build/ohos/sandbox"
if [[ "${1:-}" == storage-test || "${1:-}" == sign-sandbox ]]; then
  sandbox_stage="${2:-suite}"
  case "$sandbox_stage" in
    legacy|upgrade) sandbox_dir="$sandbox_dir/$sandbox_stage" ;;
    suite) ;;
    *) echo "Unknown storage test stage" >&2; exit 1 ;;
  esac
fi

# Helper subcommand: sign an unsigned HAP using local AGC debug cert/profile.
if [[ "${1:-}" == "sign" || "${1:-}" == "sign-sandbox" ]]; then
  operation="$1"
  shift
  INPUT_HAP="${1:-$REPO_ROOT/ohos/entry/build/default/outputs/default/entry-default-unsigned.hap}"
  OUTPUT_HAP="${2:-$REPO_ROOT/ohos/entry/build/default/outputs/default/entry-default-signed.hap}"
  SIGN_JAR="$OHOS_CLT_DIR/sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar"
  P12="$SIGNING_DIR/superxd_debug.p12"
  CER="$SIGNING_DIR/superxd_debug.cer"
  P7B="$SIGNING_DIR/superxd_debug.p7b"
  if [[ "$operation" == "sign-sandbox" ]]; then
    P7B="$SIGNING_DIR/sandbox.p7b"
    python3 -B "$SCRIPT_DIR/sandbox.py" check-pair "$sandbox_dir" "$sandbox_stage"
  fi
  PWD_FILE="$SIGNING_DIR/keystore_password"
  ALIAS="${SUPERXD_OHOS_KEY_ALIAS:-superxd-ohos-debug}"

  sign_hap() {
    local INPUT_HAP="$1" OUTPUT_HAP="$2"
    for f in "$INPUT_HAP" "$SIGN_JAR" "$P12" "$CER" "$P7B" "$PWD_FILE"; do
      if [[ ! -f "$f" ]]; then
        echo "Error: missing required signing input: $f" >&2
        exit 1
      fi
    done
    # Java expands a single @file before launching the jar. Keep the passwords out of argv.
    python3 - "$PWD_FILE" "$SIGN_JAR" sign-app \
      -keyAlias "$ALIAS" \
      -signAlg SHA256withECDSA \
      -mode localSign \
      -appCertFile "$CER" \
      -profileFile "$P7B" \
      -inFile "$INPUT_HAP" \
      -keystoreFile "$P12" \
      -outFile "$OUTPUT_HAP" <<'PY_SIGN'
import os, subprocess, sys
from pathlib import Path

password = Path(sys.argv[1]).read_text().rstrip('\r\n')
args = ['-jar', *sys.argv[2:], '-keyPwd', password, '-keystorePwd', password]
with os.fdopen(os.memfd_create('hap-sign'), 'w+') as stream:
    for arg in args:
        stream.write('"' + arg.replace('\\', '\\\\').replace('"', '\\"') + '"\n')
    stream.seek(0)
    sys.exit(subprocess.run(['java', '@/proc/self/fd/' + str(stream.fileno())],
                            pass_fds=(stream.fileno(),)).returncode)
PY_SIGN
    echo "Signed HAP written to: $OUTPUT_HAP"
  }
  if [[ "$operation" == "sign-sandbox" ]]; then
    for module in entry-default entry-ohosTest; do
      sign_hap "$sandbox_dir/$module-unsigned.hap" "$sandbox_dir/$module-signed.hap"
    done
  else
    sign_hap "$INPUT_HAP" "$OUTPUT_HAP"
  fi
  exit 0
fi

cd "$REPO_ROOT"

mkdir -p .dart_tool
exec 9>.dart_tool/ohos.lock
flock -n 9 || { printf 'Another HarmonyOS build is running.\n' >&2; exit 1; }
source "$SCRIPT_DIR/revisions.env"
if [[ "$(git -C "$FLUTTER_OHOS_DIR" rev-parse HEAD)" != "$FLUTTER_OHOS_REVISION" ]]; then
  printf '请使用 tool/ohos/revisions.env 指定的鸿蒙 Flutter SDK。\n' >&2
  exit 1
fi
OVERRIDES_SRC="$REPO_ROOT/tool/ohos/pubspec_overrides.ohos.yaml"
OVERRIDES_DST="$REPO_ROOT/pubspec_overrides.yaml"

# Sparse-checkout only material_ui, cupertino_ui, and file_selector_ohos (~4MB vs >1GB mirror).
FLUTTER_PKGS_DIR="$REPO_ROOT/.dart_tool/ohos_vendor/flutter_packages"
if [[ ! -e "$FLUTTER_PKGS_DIR" ]]; then
  mkdir -p "$(dirname "$FLUTTER_PKGS_DIR")"
  vendor_stage="$(mktemp -d "${FLUTTER_PKGS_DIR}.XXXXXXXX")"
  git -C "$vendor_stage" init -q
  git -C "$vendor_stage" remote add origin https://gitcode.com/CPF-Flutter/flutter_packages.git
  git -C "$vendor_stage" config remote.origin.promisor true
  git -C "$vendor_stage" config remote.origin.partialclonefilter blob:none
  git -C "$vendor_stage" sparse-checkout set packages/material_ui packages/cupertino_ui packages/file_selector/file_selector_ohos
  git -C "$vendor_stage" fetch --depth 1 --filter=blob:none origin "$FLUTTER_PACKAGES_REVISION"
  git -C "$vendor_stage" checkout -q --detach "$FLUTTER_PACKAGES_REVISION"
  mv "$vendor_stage" "$FLUTTER_PKGS_DIR"
fi
if [[ "$(git -C "$FLUTTER_PKGS_DIR" rev-parse HEAD)" != "$FLUTTER_PACKAGES_REVISION" ]]; then
  printf '鸿蒙 UI 包缓存版本不符，请移开 .dart_tool/ohos_vendor/flutter_packages 后重试。\n' >&2
  exit 1
fi

# Prepare OHOS-aware native_toolchain_c so third-party C hooks (e.g. forge2d / Box2D) pass
# --target=aarch64-linux-ohos --sysroot=... to OpenHarmony LLVM clang.
NTC_VER="0.19.5"
NTC_DIR="$REPO_ROOT/.dart_tool/ohos_vendor/native_toolchain_c"
NTC_MARKER="$NTC_DIR/.ohos_patched_$NTC_VER"
if [[ ! -f "$NTC_MARKER" ]]; then
  echo "Preparing OHOS-patched native_toolchain_c-$NTC_VER..."
  rm -rf "$NTC_DIR"
  mkdir -p "$NTC_DIR"
  PUB_CACHE_DIR="${PUB_CACHE:-$HOME/.pub-cache}"
  CACHED_NTC="$PUB_CACHE_DIR/hosted/pub.dev/native_toolchain_c-$NTC_VER"
  if [[ -d "$CACHED_NTC" ]]; then
    cp -a "$CACHED_NTC/." "$NTC_DIR/"
  else
    archive="$(mktemp "$REPO_ROOT/.dart_tool/ntc.XXXXXXXX")"
    curl -fsSL --max-time 90 "https://pub.dev/api/archives/native_toolchain_c-$NTC_VER.tar.gz" -o "$archive"
    echo "90eaad8059ebc2004a63810a4696ea9acdb02473e47ed3b6b3bafb100ac77e31  $archive" | sha256sum -c -
    tar -xzf "$archive" -C "$NTC_DIR"
    rm -- "$archive"
  fi
  python3 - "$NTC_DIR/lib/src/cbuilder/run_cbuilder.dart" << 'PYEOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
src = p.read_text()
needle = """        if (codeConfig.targetOS == .linux &&
            OS.current != .linux &&
            toolInstance.tool.isClang)
          '--target=${clangLinuxTargetFlags[architecture]!}',"""
patch = """        if (codeConfig.targetOS == .linux &&
            toolInstance.uri.toFilePath().contains('openharmony/native/llvm/')) ...[
          '--target=${switch (architecture) {
            Architecture.arm64 => 'aarch64-linux-ohos',
            Architecture.arm => 'arm-linux-ohos',
            Architecture.x64 => 'x86_64-linux-ohos',
            _ => 'aarch64-linux-ohos',
          }}',
          '--sysroot=${toolInstance.uri.resolve('../../sysroot/').toFilePath()}',
        ] else """ + needle
assert needle in src, 'native_toolchain_c run_cbuilder.dart anchor not found'
p.write_text(src.replace(needle, patch, 1))
PYEOF
  touch "$NTC_MARKER"
fi

# Determine OHOS target triple for third-party C build hooks (e.g. forge2d / Box2D).
SUBCMD="${1:-}"
if [[ "$SUBCMD" == "build" || "$SUBCMD" == "run" || "$SUBCMD" == "storage-test" ]]; then
  TARGET_ARCH="ohos-arm64"
  for ((i=1; i<=$#; i++)); do
    arg="${!i}"
    case "$arg" in
      --target-platform=*)
        TARGET_ARCH="${arg#--target-platform=}"
        ;;
      --target-platform)
        next_idx=$((i + 1))
        if [[ $next_idx -le $# ]]; then
          TARGET_ARCH="${!next_idx}"
        fi
        ;;
    esac
  done
  case "$TARGET_ARCH" in
    ohos-arm64) TRIPLE="aarch64-linux-ohos" ;;
    ohos-arm)   TRIPLE="arm-linux-ohos" ;;
    ohos-x64)   TRIPLE="x86_64-linux-ohos" ;;
    *)          TRIPLE="aarch64-linux-ohos" ;;
  esac
  OHOS_NATIVE="$DEVECO_SDK_HOME/default/openharmony/native"
  export CCC_OVERRIDE_OPTIONS="#+--target=$TRIPLE +--sysroot=$OHOS_NATIVE/sysroot"
fi

if [[ "${1:-}" == "storage-test" ]]; then
  # [人工决策-2026-12-13 16:13:37] 独立测试包，不改日常版的标识、签名与数据。测试包不注入联网配置。
  mkdir -p "$sandbox_dir"
  sandbox="$(mktemp -d "${TMPDIR:-/tmp}/superxd-test.XXXXXXXX")"
  trap 'rm -rf -- "$sandbox"' EXIT
  git ls-files -z | rsync -a --from0 --files-from=- ./ "$sandbox/"
  mkdir -p "$sandbox/.dart_tool"
  cp -a .dart_tool/ohos_vendor "$sandbox/.dart_tool/"
  python3 -B "$SCRIPT_DIR/sandbox.py" prepare "$sandbox" "$DEVECO_SDK_HOME" "$sandbox_stage"
  (
    cd "$sandbox"
    cp tool/ohos/pubspec_overrides.ohos.yaml pubspec_overrides.yaml
    cp ohos/pubspec.lock pubspec.lock
    cp ohos/locks/oh-package-lock.json5 ohos/entry/oh-package-lock.json5
    "$FLUTTER_OHOS_DIR/bin/flutter" build hap --debug --no-codesign
    entry=build/ohos/hap/entry-default-unsigned.hap
    python3 -B "$SCRIPT_DIR/sandbox.py" verify "$entry" entry
    # FlutterTask writes a second debug kernel for ohosTest. Only the entry HAP runs Dart.
    # Avoid packaging duplicate assets or reusing stale CRCs from the previous build.
    sed -i 's/"ignoreResourcePattern": \[/"ignoreResourcePattern": ["flutter_assets", /' ohos/entry/build-profile.json5
    (cd ohos && hvigorw --mode module -p module=entry@ohosTest -p product=default -p buildMode=debug -p TARGET_PLATFORM=ohos-arm64 assembleHap --no-daemon)
    output=ohos/entry/build/default/outputs/ohosTest/entry-ohosTest-unsigned.hap
    python3 -B "$SCRIPT_DIR/sandbox.py" verify "$output"
    cp "$entry" "$output" "$sandbox_dir/"
    python3 -B "$SCRIPT_DIR/sandbox.py" check-pair "$sandbox_dir" "$sandbox_stage"
  )
  exit 0
fi

snapshot="$(mktemp -d "${TMPDIR:-/tmp}/superxd-pub.XXXXXXXX")"
files=(ohos/entry/oh-package-lock.json5 pubspec.lock pubspec_overrides.yaml .flutter-plugins-dependencies
  .dart_tool/package_config.json .dart_tool/package_graph.json .dart_tool/version)
mkdir -p "$snapshot/.dart_tool" "$snapshot/ohos/entry"
for file in "${files[@]}"; do
  if [[ -e "$file" || -L "$file" ]]; then
    cp -a "$file" "$snapshot/$file"
  fi
done
cleanup() {
  local exit_code=$? file
  trap - EXIT INT TERM HUP
  mkdir -p .dart_tool
  for file in "${files[@]}"; do
    rm -f "$file"
    if [[ -e "$snapshot/$file" || -L "$snapshot/$file" ]]; then
      cp -a "$snapshot/$file" "$file"
    fi
  done
  rm -rf "$snapshot"
  exit "$exit_code"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
rm -f "$OVERRIDES_DST"
cp "$OVERRIDES_SRC" "$OVERRIDES_DST"
# Copy only the registry subset of OHPM's lock. Local paths depend on the SDK and build mode.
rm -f .dart_tool/package_config.json pubspec.lock ohos/entry/oh-package-lock.json5
cp ohos/pubspec.lock pubspec.lock
cp ohos/locks/oh-package-lock.json5 ohos/entry/oh-package-lock.json5

"$FLUTTER_OHOS_DIR/bin/flutter" "$@"
if [[ "$SUBCMD" == build && "${2:-}" == hap ]]; then
  cmp -s pubspec.lock ohos/pubspec.lock || { echo '鸿蒙 Dart 依赖偏离锁文件' >&2; exit 1; }
  python3 -B "$SCRIPT_DIR/check_lock.py"
  # flutter build hap defaults to Release unless a debug or profile mode was requested.
  case " $* " in
    *" --debug "*|*" --profile "*) ;;
    *) python3 -B "$SCRIPT_DIR/check_hap.py" "$REPO_ROOT/build/ohos/hap/entry-default-unsigned.hap" ;;
  esac
fi
