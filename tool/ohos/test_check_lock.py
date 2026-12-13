import copy
import json
from pathlib import Path
import unittest

from check_lock import registry_lock


class OhosLockTest(unittest.TestCase):
    def test_local_har_paths_are_transient_but_package_identity_is_not(self):
        root = Path(__file__).resolve().parents[2]
        original = json.loads((root / 'ohos/locks/oh-package-lock.json5').read_text())
        data = copy.deepcopy(original)
        data['packages']['engine@local'] = {'registryType': 'local', 'resolved': '../sdk/flutter.har'}
        data['specifiers']['engine'] = 'engine@local'
        self.assertEqual(registry_lock(data), original)
        entry = next(iter(data['packages'].values()))
        entry['integrity'] = 'changed'
        self.assertNotEqual(registry_lock(data), original)
        del entry['integrity']
        with self.assertRaises(ValueError):
            registry_lock(data)
