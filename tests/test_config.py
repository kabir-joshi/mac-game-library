import json
import os
import unittest

from support import ROOT, Sandbox, load, run


class Defaults(unittest.TestCase):
    def setUp(self):
        self.sb = Sandbox()
        self.g = load('gamecfg', self.sb)

    def tearDown(self):
        self.sb.close()

    def test_defaults_come_from_json(self):
        with open(os.path.join(ROOT, 'defaults.json')) as f:
            self.assertEqual(self.g.DEFAULTS, json.load(f))

    def test_required_sections(self):
        for key in ('dirs', 'library', 'wine', 'compat', 'rescue', 'legendary', 'engineTrial'):
            self.assertIn(key, self.g.DEFAULTS)

    def test_pinned_downloads_have_hashes(self):
        d = self.g.DEFAULTS
        self.assertRegex(d['wine']['engineSHA256'], r'^[0-9a-f]{64}$')
        self.assertRegex(d['legendary']['sha256'], r'^[0-9a-f]{64}$')
        self.assertTrue(d['wine']['engineURL'].startswith('https://'))

    def test_game_ids(self):
        ok = ['2511310', 'epic-03c9fe3b2869452ba8433ee7708a3e93', 'epic-Fortnite']
        bad = ['', 'abc', '12 34', 'epic-', 'epic-a/b', '../etc', 'epic-' + 'x' * 81]
        for gid in ok:
            self.assertTrue(self.g.GAME_ID.fullmatch(gid), gid)
        for gid in bad:
            self.assertFalse(self.g.GAME_ID.fullmatch(gid), gid)

    def test_user_config_overrides_one_key(self):
        m = self.g.merged({'compat': {'cacheHours': 1}, 'defaultGame': '42'})
        self.assertEqual(m['compat']['cacheHours'], 1)
        self.assertEqual(m['compat']['antiCheatInfo'], self.g.DEFAULTS['compat']['antiCheatInfo'])
        self.assertEqual(m['defaultGame'], '42')
        self.assertNotEqual(self.g.DEFAULTS['defaultGame'], '42')

    def test_shell_output_in_empty_setup(self):
        r = run(['/usr/bin/python3', '-I', 'gamecfg.py', 'shell'], self.sb)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('CFG_LOGS=', r.stdout)
        self.assertIn(self.sb.base, r.stdout)


if __name__ == '__main__':
    unittest.main()
