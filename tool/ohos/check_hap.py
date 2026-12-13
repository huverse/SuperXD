"""Verify the unmodified Release HAP before signing. Never print matching URLs."""

import ipaddress
from pathlib import Path
import re
import sys
import zipfile


ROOT = Path(__file__).resolve().parents[2]
HTTP_LITERAL = re.compile(rb'http://(?:[^\s/@?#"\x00]{1,256}@)?(\[[0-9a-f:.]+\]|(?:[0-9]{1,3}\.){3}[0-9]{1,3})(?![0-9.])', re.I)


def check_hap(path, school):
    with zipfile.ZipFile(path) as archive:
        for item in archive.infolist():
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
