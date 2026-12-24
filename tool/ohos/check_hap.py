"""Verify the unmodified Release HAP before signing. Never print matching URLs."""

import ipaddress
from pathlib import Path
import re
import sys
import zipfile


ROOT = Path(__file__).resolve().parents[2]
# arm64, unsigned, no obfuscation. Baseline 77.6 MB before removing unused QR models;
# +1.37 MB for 2.0.0-spring.1 7-day limited dynamic splash video & poster (78.7 MB un-obfuscated in CI);
# +2.43 MiB raw for superxd_manga_native ([人工决策-2026-12-18 17:20:23] 6C, libsuperxd_manga_native.so
# 2,550,752 B uncompressed in HAP -> measured 81,325,015 B / 77.56 MiB);
# +2.67 MB cumulative Dart AOT across manga M1-M7-2 (PR #470 M7-1: 83.8 MB -> PR #471 M7-2: 84.0 MB, zero new deps/assets);
# +4.77 MB cumulative Dart AOT + 790 KiB MIT Anime4K GLSL assets across anime A0-A7 (PR #507/#509/#510, zero new deps;
# CI Release HAP measured 88,768,211 B / 84.66 MiB): raise ratchet to 86 MiB (90,177,536 B);
# +1.55 MiB cumulative across brand icons (PR #521), Roman Christmas splash (191 KiB WebP + GLSL, PR #522),
# 9 shared lib/theme/ module components (PR #523), Wave 1 Core reliability/28 ports (PR #524) & Wave 2 full UI rebuild
# (zero new deps; CI Pack C Release HAP measured 90,403,936 B / 86.22 MiB): raise ratchet to 89 MiB (93,323,264 B).
RELEASE_LIMIT = 89 * 1024 * 1024
HTTP_LITERAL = re.compile(rb'http://(?:[^\s/@?#"\x00]{1,256}@)?(\[[0-9a-f:.]+\]|(?:[0-9]{1,3}\.){3}[0-9]{1,3})(?![0-9.])', re.I)


def check_hap(path, school):
    size = path.stat().st_size
    if size > RELEASE_LIMIT:
        raise ValueError(f'Release HAP 实际 {size} 字节，超过 {RELEASE_LIMIT} 字节，请先检查新增资源和依赖')
    with zipfile.ZipFile(path) as archive:
        for item in archive.infolist():
            if item.filename.endswith(('/assets/qr_models/detect.tflite', '/assets/qr_models/sr.tflite')):
                raise ValueError('鸿蒙使用系统扫码，Release 不应包含未使用的扫码模型')
            # The application binary contains the built-in school's cleartext origin.
            # Network settings, libraries and bundled Flutter resources are all scanned.
            with archive.open(item) as source:
                tail = b''
                while block := source.read(1024 * 1024):
                    data = tail + block
                    for match in HTTP_LITERAL.finditer(data):
                        try:
                            host = ipaddress.ip_address(match[1].strip(b'[]').decode('ascii'))
                        except ValueError:
                            continue
                        if host.is_loopback or host == school:
                            continue
                        raise ValueError('Release HAP 含未获准的明文 HTTP 地址，请检查构建配置')
                    tail = data[-384:]


if __name__ == '__main__':
    origin = (ROOT / 'lib/edu/builtin_schools.dart').read_text(encoding='utf-8')
    match = re.search(r"^const builtinKingoOrigin = 'http://([0-9.]+)';", origin, re.M)
    try:
        check_hap(Path(sys.argv[1]), ipaddress.ip_address(match[1]) if match else None)
    except ValueError as error:
        sys.exit(str(error))
    print('Release HAP 网络地址检查通过')
