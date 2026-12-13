import json
from pathlib import Path
import tempfile
import unittest
import zipfile

from sandbox import SANDBOX, verify


class SandboxTest(unittest.TestCase):
    def test_only_own_sandbox_can_be_signed(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'testing.hap'
            for bundle, debug, module in [(SANDBOX, True, 'entry_test'), ('com.superxd.superxd', True, 'entry_test'),
                                          (SANDBOX, False, 'entry_test'), (SANDBOX, True, 'entry')]:
                with zipfile.ZipFile(path, 'w') as archive:
                    archive.writestr('module.json', json.dumps({'app': {'bundleName': bundle, 'debug': debug},
                                                                'module': {'name': module}}))
                if bundle == SANDBOX and debug and module == 'entry_test':
                    verify(path)
                else:
                    with self.assertRaises(ValueError):
                        verify(path)
    def test_entry_is_checked_separately_from_the_test_feature(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'entry.hap'
            for bundle, debug, module in [(SANDBOX, True, 'entry'), ('com.superxd.superxd', True, 'entry'),
                                          (SANDBOX, False, 'entry'), (SANDBOX, True, 'entry_test')]:
                with zipfile.ZipFile(path, 'w') as archive:
                    archive.writestr('module.json', json.dumps({'app': {'bundleName': bundle, 'debug': debug},
                                                                'module': {'name': module}}))
                if bundle == SANDBOX and debug and module == 'entry':
                    verify(path, 'entry')
                else:
                    with self.assertRaises(ValueError):
                        verify(path, 'entry')

    def test_upgrade_rejects_mixed_builds(self):
        from sandbox import check_pair
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            for name, module, code in [('default', 'entry', 1), ('ohosTest', 'entry_test', 2)]:
                with zipfile.ZipFile(root / f'entry-{name}-unsigned.hap', 'w') as archive:
                    archive.writestr('module.json', json.dumps({
                        'app': {'bundleName': SANDBOX, 'debug': True, 'versionCode': code},
                        'module': {'name': module},
                    }))
            with self.assertRaises(ValueError):
                check_pair(root, 'legacy')
            with self.assertRaises(ValueError):
                check_pair(root, 'upgrade')
