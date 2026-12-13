"""Prepare the isolated storage test application. Operates on a temporary project copy."""
import json
from pathlib import Path
import sys
import tarfile
import zipfile

SANDBOX = 'com.superxd.superxd.sandbox'


def prepare(directory, sdk):
    app = directory / 'ohos/AppScope/app.json5'
    config = json.loads(app.read_text())
    if config['app']['bundleName'] != 'com.superxd.superxd':
        raise ValueError('请核对测试包的原始应用标识')
    config['app']['bundleName'] = SANDBOX
    app.write_text(json.dumps(config, ensure_ascii=False, indent=2) + '\n')
    # Make the two installations distinguishable. Shortcuts must never leave the sandbox.
    main = directory / 'ohos/entry/src/main/resources'
    for resources in (directory / 'ohos/AppScope/resources', main):
        for file in resources.glob('*/element/string.json'):
            strings = json.loads(file.read_text())
            for string in strings['string']:
                if string['name'] in ('app_name', 'EntryAbility_label'):
                    string['value'] = 'SuperXD Sandbox'
            file.write_text(json.dumps(strings, ensure_ascii=False, indent=2) + '\n')
    shortcuts = main / 'base/profile/shortcuts_config.json'
    profiles = json.loads(shortcuts.read_text())
    for shortcut in profiles['shortcuts']:
        for want in shortcut['wants']:
            want['bundleName'] = SANDBOX
    shortcuts.write_text(json.dumps(profiles, ensure_ascii=False, indent=2) + '\n')
    # Use the Hypium shipped with this SDK. Only the test copy resolves it as a development dependency.
    hypium = sdk / 'default/openharmony/ets/build-tools/ets-loader/node_modules/@ohos/hypium'
    archive = directory / '.dart_tool/ohos_vendor/hypium.tgz'
    with tarfile.open(archive, 'w:gz') as package:
        for name in ('src', 'index.js', 'index.d.ts'):
            package.add(hypium / name, arcname='package/' + name)
        package.add(hypium / 'package.json', arcname='package/oh-package.json5')
    deps = directory / 'ohos/oh-package.json5'
    text = deps.read_text()
    if text.count('"devDependencies": {}') != 1:
        raise ValueError('请核对鸿蒙测试依赖')
    deps.write_text(text.replace('"devDependencies": {}',
                                 '"devDependencies": {"@ohos/hypium": "file:../.dart_tool/ohos_vendor/hypium.tgz"}'))


def verify(hap, module='entry_test'):
    with zipfile.ZipFile(hap) as archive:
        manifest = json.loads(archive.read('module.json'))
    if (manifest['app']['bundleName'] != SANDBOX or manifest['app']['debug'] is not True
            or module not in ('entry', 'entry_test') or manifest['module']['name'] != module):
        raise ValueError('测试包标识、调试模式或模块不符，拒绝签名')


if __name__ == '__main__':
    if sys.argv[1] == 'verify':
        verify(Path(sys.argv[2]), *sys.argv[3:])
    elif sys.argv[1] == 'prepare':
        prepare(Path(sys.argv[2]), Path(sys.argv[3]))
    else:
        sys.exit('expected prepare or verify')
