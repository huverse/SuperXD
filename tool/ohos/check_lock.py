"""Compare packages resolved through OHPM without storing host-specific HAR paths."""
import json
from pathlib import Path
import sys


def registry_lock(lock):
    packages = {key: value for key, value in lock['packages'].items() if value['registryType'] == 'ohpm'}
    if not packages or any(not item.get('integrity') for item in packages.values()):
        raise ValueError('OHPM 锁文件缺失依赖或完整性校验')
    return {
        **lock,
        'packages': packages,
        'specifiers': {key: value for key, value in lock['specifiers'].items() if value in packages},
    }


if __name__ == '__main__':
    root = Path(__file__).resolve().parents[2] / 'ohos'
    actual = registry_lock(json.loads((root / 'entry/oh-package-lock.json5').read_text()))
    if sys.argv[1:] == ['--update']:
        (root / 'locks/oh-package-lock.json5').write_text(json.dumps(actual, indent=2) + '\n')
    elif actual != json.loads((root / 'locks/oh-package-lock.json5').read_text()):
        sys.exit('OHPM 依赖发生变化，请核对版本、来源和完整性')
