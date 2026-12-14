"""Prepare the isolated storage test application. Operates on a temporary project copy."""
import json
from pathlib import Path
import re
import sys
import tarfile
import zipfile

SANDBOX = 'com.superxd.superxd.sandbox'


# The two builds have separate application versions, while the ordinary debug suite
# continues to use the checked-in pubspec version.
VERSIONS = {'legacy': 1, 'upgrade': 2}


def prepare(directory, sdk, stage='suite'):
    if stage not in ('suite', *VERSIONS):
        raise ValueError('未知测试阶段')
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
    # Do not register the synthetic test application for normal system shares.
    manifest = directory / 'ohos/entry/src/main/module.json5'
    data = json.loads(manifest.read_text())
    for ability in data['module']['abilities']:
        if 'skills' in ability:
            ability['skills'] = [item for item in ability['skills']
                                 if 'ohos.want.action.sendData' not in item['actions']]
    manifest.write_text(json.dumps(data, ensure_ascii=False, indent=2) + '\n')
    (main / 'rawfile/arkdata/utd/utd.json5').unlink()
    # Notifications, widgets, and scheduled work must target the test installation.
    for source in (directory / 'ohos/entry/src/main/ets/plugins').glob('*.ets'):
        original = source.read_text()
        updated = original.replace("'com.superxd.superxd'", f"'{SANDBOX}'")
        if updated != original:
            source.write_text(updated)
    if stage in VERSIONS:
        spec = directory / 'pubspec.yaml'
        text, count = re.subn(r'^version: .+$', f'version: 1.0.0+{VERSIONS[stage]}',
                              spec.read_text(), flags=re.MULTILINE)
        if count != 1:
            raise ValueError('测试副本的版本声明异常')
        spec.write_text(text)
        test = directory / 'ohos/entry/src/ohosTest/ets/test/Ability.test.ets'
        anchor = "const phase: string = 'suite';"
        if test.read_text().count(anchor) != 1:
            raise ValueError('测试入口缺少阶段声明')
        test.write_text(test.read_text().replace(anchor, f"const phase: string = '{stage}';"))
        if stage == 'legacy':
            # GeneratedPluginRegistrant keeps the upstream plugin in this build.
            entry = directory / 'ohos/entry/src/main/ets/entryability/EntryAbility.ets'
            entry.write_text(entry.read_text().replace('plugins.add(new SuperXdSecureStoragePlugin());', ''))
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

    return manifest['app'].get('versionCode')


def check_pair(directory, stage, *, signed=False):
    suffix = 'signed' if signed else 'unsigned'
    first = verify(directory / f'entry-default-{suffix}.hap', 'entry')
    second = verify(directory / f'entry-ohosTest-{suffix}.hap', 'entry_test')
    if (stage not in ('suite', *VERSIONS) or type(first) is not int or type(second) is not int or first != second
            or (stage in VERSIONS and first != VERSIONS[stage])):
        raise ValueError('拒绝混用不同阶段的入口包与测试包')
    return first


if __name__ == '__main__':
    if sys.argv[1] == 'verify':
        verify(Path(sys.argv[2]), *sys.argv[3:])
    elif sys.argv[1] == 'prepare':
        prepare(Path(sys.argv[2]), Path(sys.argv[3]), *sys.argv[4:])
    elif sys.argv[1] == 'check-pair':
        check_pair(Path(sys.argv[2]), sys.argv[3])
    else:
        sys.exit('expected prepare or verify')
