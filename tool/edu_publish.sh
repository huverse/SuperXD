#!/usr/bin/env bash
# 维护者本机发布教务目录。仓库根目录运行，参数为配置型学校表、插件包目录。
# RELAY_URL 是中转地址，RELAY_TARGET 是 rsync 的 主机:发布目录（该目录下已有 edu/plugins）。
# 首次发布在公网目录回 404 时显式加 --first，其余使用公网的上一份签名目录作对照。
# EDU_SIGNING_KEY 可指定仓库外私钥。先传内容寻址的包，再原子替换目录，最后从公网核对。
set -euo pipefail
: "${RELAY_URL:?需要中转地址}" "${RELAY_TARGET:?需要中转发布目录}"
[[ $# == 2 || ( $# == 3 && $3 == --first ) ]] || exit 64
export PUB_HOSTED_URL=https://pub.dev
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
status=$(curl -sS --max-time 30 -o "$out/old.json" -w '%{http_code}' "$RELAY_URL/v1/app/edu/catalog")
if [[ $status == 200 && $# == 2 ]]; then
  previous=(--previous "$out/old.json")
elif [[ $status == 404 && ${3:-} == --first ]]; then
  python3 -I -c 'import json, sys; sys.exit(0 if json.load(open(sys.argv[1]))["code"] == "RELEASE_NOT_FOUND" else 1)' "$out/old.json"
  previous=(--first)
else
  echo '公网目录状态与发布方式不符' >&2
  exit 1
fi
dart run tool/edu_catalog.dart --input "$1" --packages "$2" --output "$out/edu" "${previous[@]}" --signing-key "${EDU_SIGNING_KEY:-$HOME/.local/share/superxd-signing/content_signing_eduplugin.pem}"
dart run tool/content_signing.dart check-edu "$out/edu/catalog.json"
rsync -rt --chmod=D755,F644 "$out/edu/plugins/" "${RELAY_TARGET%/}/edu/plugins/"
rsync -t --chmod=F644 "$out/edu/catalog.json" "${RELAY_TARGET%/}/edu/"
curl -fsS --max-time 30 -o "$out/served.json" "$RELAY_URL/v1/app/edu/catalog"
cmp "$out/edu/catalog.json" "$out/served.json"
for package in "$out"/edu/plugins/*.sxdedu; do
  [[ -f $package ]] || continue
  curl -fsS --max-time 60 -o "$out/served.sxdedu" "$RELAY_URL/v1/app/edu/plugins/${package##*/}"
  cmp "$package" "$out/served.sxdedu"
done
