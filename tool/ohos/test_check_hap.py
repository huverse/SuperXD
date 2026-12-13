import ipaddress
from pathlib import Path
import re
import tempfile
import unittest
import zipfile

from check_hap import check_hap, ROOT


class OhosPrivacyTest(unittest.TestCase):
    def test_release_literals(self):
        school = ipaddress.ip_address('192.0.2.1')
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'entry.hap'
            with zipfile.ZipFile(path, 'w') as archive:
                archive.writestr('libs/arm64-v8a/libapp.so', b'http://192.0.2.1 http://127.0.0.1:9090 http://[::1]')
            check_hap(path, school)
            for bad in (b'http://192.0.2.10', b'HTTP://[2001:db8::1]', b'http://user@192.0.2.11:8800'):
                with zipfile.ZipFile(path, 'w', compression=zipfile.ZIP_DEFLATED) as archive:
                    archive.writestr('resources/rawfile/settings', b'x' * (1024 * 1024 - 5) + bad)
                with self.assertRaises(ValueError) as caught:
                    check_hap(path, school)
                self.assertNotIn('192.0', str(caught.exception))
                self.assertNotIn('2001:', str(caught.exception))

    def test_native_logs_do_not_dump_objects_or_paths(self):
        sources = (ROOT / 'ohos/entry/src/main/ets').rglob('*.ets')
        for path in sources:
            if path.name == 'GeneratedPluginRegistrant.ets':
                continue
            for call in re.findall(r'hilog\.\w+\(.*?\);', path.read_text(encoding='utf-8'), re.S):
                self.assertNotRegex(call, r'JSON\.stringify|\.(message|stack)\b|\b(message|targetPath|dynamicPaths(?!\.length)|rawKey|intentName|shortcutId)\b',
                                    msg=path.name)
