import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class BuildIsolationTest(unittest.TestCase):
    def test_restore_dependencies(self):
        for result, code in (("ok", 0), ("error", 17), ("term", 143)):
            with self.subTest(result=result), tempfile.TemporaryDirectory() as folder:
                root = Path(folder)
                tool = root / "tool/ohos"
                tool.mkdir(parents=True)
                wrapper = Path(__file__).with_name("flutter_ohos.sh")
                shutil.copy(wrapper, tool)
                (tool / "pubspec_overrides.ohos.yaml").write_text("ohos")
                vendor = root / ".dart_tool/ohos_vendor"
                for name in ("material_ui", "cupertino_ui", "file_selector/file_selector_ohos"):
                    package = vendor / "flutter_packages/packages" / name
                    package.mkdir(parents=True)
                    (package / "pubspec.yaml").touch()
                native = vendor / "native_toolchain_c"
                native.mkdir()
                (native / ".ohos_patched_0.19.5").touch()
                (root / "ohos/entry").mkdir(parents=True)
                (root / "ohos/locks").mkdir()
                (root / "ohos/pubspec.lock").write_text("ohos")
                (root / "ohos/locks/oh-package-lock.json5").write_text("registry")
                (root / "ohos/entry/oh-package-lock.json5").write_text("local")
                subprocess.run(["git", "init", "-q", folder], check=True)
                subprocess.run(["git", "-C", folder, "-c", "user.name=fixture", "-c",
                                "user.email=test@example.invalid", "commit", "--allow-empty", "-qm", "fixture"], check=True)
                head = subprocess.check_output(["git", "-C", folder, "rev-parse", "HEAD"], text=True).strip()
                (tool / "revisions.env").write_text(f"FLUTTER_OHOS_REVISION={head}\nFLUTTER_PACKAGES_REVISION={head}\n")
                (root / "sdk").mkdir()
                (root / "bin").mkdir()
                flutter = root / "bin/flutter"
                flutter.write_text("""#!/bin/bash
set -e
test "$(cat pubspec_overrides.yaml)" = ohos
test "$(cat pubspec.lock)" = ohos
test "$(cat ohos/entry/oh-package-lock.json5)" = registry
test "$GIT_LFS_SKIP_SMUDGE" = 1
printf 'changed' > ohos/entry/oh-package-lock.json5
printf 'ohos' > .dart_tool/package_config.json
printf 'ohos' > .dart_tool/package_graph.json
printf 'ohos' > .flutter-plugins-dependencies
case "$1" in
  term) kill -TERM "$PPID";;
  error) exit 17;;
esac
""")
                flutter.chmod(0o755)
                (root / "pubspec.lock").write_text("original")
                (root / ".dart_tool/package_config.json").write_text("official")
                (root / "local.yaml").write_text("local")
                override = root / "pubspec_overrides.yaml"
                override.symlink_to("local.yaml")
                proc = subprocess.run(["bash", tool / wrapper.name, result], cwd=root,
                                      env={**os.environ, "FLUTTER_OHOS_DIR": folder, "OHOS_CLT_DIR": folder},
                                      timeout=10)
                self.assertEqual(proc.returncode, code)
                self.assertEqual((root / "pubspec.lock").read_text(), "original")
                self.assertEqual((root / ".dart_tool/package_config.json").read_text(), "official")
                self.assertFalse((root / ".dart_tool/package_graph.json").exists())
                self.assertFalse((root / ".flutter-plugins-dependencies").exists())
                self.assertEqual((root / "ohos/entry/oh-package-lock.json5").read_text(), "local")
                self.assertTrue(override.is_symlink())
                self.assertEqual(override.read_text(), "local")
