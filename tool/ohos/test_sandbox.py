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


class DeviceTest(unittest.TestCase):
    def test_suite_requires_background_handoff(self):
        from run_sandbox import CASES, passed_cases
        names = CASES['suite']
        self.assertIn('backgroundHandoff', names)
        report = ''.join(f'OHOS_REPORT_STATUS: test={name}\n' for name in names)
        report += (f'OHOS_REPORT_RESULT: stream=Tests run: {len(names)}, Failure: 0, Error: 0, '
                   f'Pass: {len(names)}, Ignore: 0\nOHOS_REPORT_CODE: 0\n')
        self.assertEqual(passed_cases('suite', report), names)
        with self.assertRaises(ValueError):
            passed_cases('suite', report.replace('test=backgroundHandoff', 'test=other'))


    def test_install_modules_together_and_require_same_installation(self):
        from run_sandbox import validate_install
        before = {'name': SANDBOX, 'versionCode': 1, 'installTime': 100, 'updateTime': 100}
        after = dict(before, versionCode=2, updateTime=200, hapModuleInfos=[
            {'moduleName': 'entry', 'versionCode': 2}, {'moduleName': 'entry_test', 'versionCode': 2},
        ])
        validate_install(before, after, 2)
        for change in ({'name': 'com.superxd.superxd'}, {'versionCode': 1}, {'updateTime': 100},
                       {'installTime': 200}, {'hapModuleInfos': after['hapModuleInfos'][:1]},
                       {'hapModuleInfos': [after['hapModuleInfos'][0], {'moduleName': 'entry_test', 'versionCode': 1}]}):
            with self.subTest(change=change), self.assertRaises(ValueError):
                validate_install(before, dict(after, **change), 2)

    def test_hypium_failure_ignored_or_missing_cases_are_not_passes(self):
        from run_sandbox import passed_cases
        report = ('OHOS_REPORT_STATUS: test=migrateAfterInstall\n'
                  'OHOS_REPORT_RESULT: stream=Tests run: 1, Failure: 0, Error: 0, Pass: 1, Ignore: 0\n'
                  'OHOS_REPORT_CODE: 0\n')
        self.assertEqual(passed_cases('upgrade', report), ['migrateAfterInstall'])
        for broken in (report.replace('migrateAfterInstall', 'seedUpstream'), report.replace('Failure: 0', 'Failure: 1'),
                       report.replace('Pass: 1', 'Pass: 0'), report.replace('Ignore: 0', 'Ignore: 1'), report[:60],
                       report.replace('CODE: 0', 'CODE: -1'), report + report):
            with self.subTest(broken=broken), self.assertRaises(ValueError):
                passed_cases('upgrade', broken)
