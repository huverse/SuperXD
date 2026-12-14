"""Install and run the signed, independent HarmonyOS storage fixture on one test device."""

import argparse
import json
from pathlib import Path
import re
import subprocess
import uuid

from device_walk import StopWalk, current_pid, guard, shell
from sandbox import SANDBOX, VERSIONS, check_pair

ROOT = Path(__file__).resolve().parents[2] / 'build/ohos/sandbox'
CASES = {
    'legacy': ['seedUpstream'],
    'upgrade': ['migrateAfterInstall'],
    'suite': ['backgroundHandoff', 'stateOwner', 'legacyImport', 'isolatedConcurrentWrites', 'lostKeyAndScopedReset',
              'backupAndRestoreBoundaries'],
}


def validate_install(before, after, version):
    modules = after.get('hapModuleInfos', [])
    if (after.get('name') != SANDBOX or after.get('versionCode') != version or len(modules) != 2
            or {m['moduleName']: m['versionCode'] for m in modules} != {'entry': version, 'entry_test': version}):
        raise ValueError('未确认两个独立测试模块均已更新')
    if before and (before.get('name') != SANDBOX or not before.get('installTime')
                   or before['installTime'] != after.get('installTime')
                   or before.get('updateTime', 0) >= after.get('updateTime', 0)):
        raise ValueError('未确认保留原有安装的覆盖更新')


def passed_cases(stage, report):
    expected = CASES[stage]
    names = set(re.findall(r'^OHOS_REPORT_STATUS: test=(\w+)\s*$', report, re.M))
    summary = re.findall(r'^OHOS_REPORT_RESULT: stream=Tests run: (\d+), Failure: (\d+), '
                         r'Error: (\d+), Pass: (\d+), Ignore: (\d+)\s*$', report, re.M)
    count = str(len(expected))
    if (names != set(expected) or summary != [(count, '0', '0', count, '0')]
            or re.findall(r'^OHOS_REPORT_CODE: (-?\d+)\s*$', report, re.M) != ['0']):
        raise ValueError('Hypium 用例失败、跳过或缺少结果')
    return expected


def run(*args):
    # Do not echo device identifiers, application metadata or raw test output.
    result = subprocess.run(['hdc', *map(str, args)], capture_output=True, text=True, timeout=100)
    if result.returncode or '[Fail]' in result.stdout or 'error:' in result.stderr.lower():
        raise StopWalk('hdc 执行失败')
    return result.stdout


def check_device():
    targets = run('list', 'targets').splitlines()
    if len(targets) != 1 or targets[0].startswith('['):
        raise StopWalk('请只连接一台测试设备')
    if 'Current State: AWAKE' not in shell('hidumper', '-s', 'PowerManagerService', '-a', '-s'):
        raise StopWalk('测试设备未亮屏')
    windows = shell('hidumper', '-s', 'WindowManagerService', '-a', '-a')
    focus = re.search(r'^Focus window:\s*(\d+)', windows, re.M)
    if focus and re.search(r'^SCBDesktop\w*\s+\d+\s+\d+\s+' + focus[1] + r'\s', windows, re.M):
        return
    guard(current_pid())


def installed():
    raw = shell('bm', 'dump', '-n', SANDBOX)
    if '{' not in raw:
        if SANDBOX not in shell('bm', 'dump', '-a') and re.search(r'not found|not exist|failed|error', raw, re.I):
            return None
        raise ValueError('无法确定独立测试包状态')
    info = json.loads(raw[raw.index('{'):])
    if info.get('name') != SANDBOX:
        raise ValueError('无法确认独立测试包标识')
    return info


def install(stage, directory):
    version = check_pair(directory, stage, signed=True)
    check_device()
    before = installed()
    if stage == 'upgrade' and (before is None or before.get('versionCode') != VERSIONS['legacy']):
        raise ValueError('覆盖升级前必须先运行旧版写入')
    if before and (stage == 'legacy' or before['versionCode'] > version):
        raise ValueError('不能覆盖现有的测试结果或降级，请使用空白测试环境')
    remote = '/data/local/tmp/superxd-' + uuid.uuid4().hex
    shell('mkdir', remote)
    try:
        paths = []
        for module in ('default', 'ohosTest'):
            hap = directory / f'entry-{module}-signed.hap'
            dest = f'{remote}/{hap.name}'
            run('file', 'send', hap, dest)
            paths.append(dest)
        check_device()
        # hdc install with two files can update entry separately, dropping entry_test on upgrade.
        response = run('shell', 'bm', 'install', '-r', '-p', *paths)
        if 'success' not in response.lower() or 'fail' in response.lower():
            raise ValueError('系统未确认两个测试模块安装成功')
        validate_install(before, installed() or {}, version)
    finally:
        shell('rm', '-rf', remote)
    return version


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('stage', choices=CASES)
    args = parser.parse_args()
    version = install(args.stage, ROOT / args.stage if args.stage in VERSIONS else ROOT)
    check_device()
    report = run('shell', 'aa', 'test', '-b', SANDBOX, '-m', 'entry_test',
                 '-s', 'unittest', 'OpenHarmonyTestRunner', '-w', '60000')
    names = passed_cases(args.stage, report)
    print(json.dumps(dict(stage=args.stage, versionCode=version, passed=names)))


if __name__ == '__main__':
    try:
        main()
    except (StopWalk, OSError, ValueError, KeyError, subprocess.TimeoutExpired) as exc:
        raise SystemExit(str(exc) if type(exc) in (ValueError, StopWalk) else '独立包验证未完成') from None
