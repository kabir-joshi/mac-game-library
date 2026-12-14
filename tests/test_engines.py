import hashlib
import json
import os
import tempfile
import unittest

from support import ROOT, Sandbox, load


class Manifest(unittest.TestCase):
    def setUp(self):
        with open(os.path.join(ROOT, 'engines.json')) as f:
            self.m = json.load(f)

    def test_every_engine_is_pinned(self):
        names = set()
        for e in self.m['engines']:
            self.assertRegex(e['sha256'], r'^[0-9a-f]{64}$', e['name'])
            self.assertTrue(e['url'].startswith('https://github.com/Sikarugir-App/'), e['url'])
            self.assertTrue(e['url'].endswith('/' + e['file']), e['name'])
            self.assertNotIn(e['name'], names)
            names.add(e['name'])

    def test_default_matches_setup_download(self):
        with open(os.path.join(ROOT, 'defaults.json')) as f:
            wine = json.load(f)['wine']
        d = [e for e in self.m['engines'] if e['name'] == self.m['default']]
        self.assertEqual(len(d), 1)
        self.assertEqual(d[0]['url'], wine['engineURL'])
        self.assertEqual(d[0]['sha256'], wine['engineSHA256'])


class Pinned(unittest.TestCase):
    def setUp(self):
        self.sb = Sandbox()
        self.ec = load('enginectl', self.sb)

    def tearDown(self):
        self.sb.close()

    def test_only_well_formed_entries_are_offered(self):
        good = {'name': 'WS12WineSikarugir10.0_6', 'sha256': 'a' * 64, 'url': 'https://example.com/x.tar.xz'}
        entries = [good,
                   dict(good, name='no hash', sha256=''),
                   dict(good, name='WS12Bad', sha256='z' * 64),
                   dict(good, name='WS12Http', url='http://example.com/x.tar.xz'),
                   dict(good, name='../escape')]
        with tempfile.NamedTemporaryFile('w', suffix='.json', delete=False) as f:
            json.dump({'default': good['name'], 'engines': entries}, f)
        try:
            self.ec.MANIFEST = f.name
            self.assertEqual([e['name'] for e in self.ec.pinned()], [good['name']])
        finally:
            os.unlink(f.name)

    def test_broken_manifest_is_an_error(self):
        self.ec.MANIFEST = os.path.join(self.sb.dir, 'missing.json')
        with self.assertRaises(self.ec.EngineError):
            self.ec.pinned()

    def test_checksum(self):
        p = os.path.join(self.sb.dir, 'f')
        with open(p, 'wb') as f:
            f.write(b'game library')
        self.assertEqual(self.ec.sha256(p), hashlib.sha256(b'game library').hexdigest())


if __name__ == '__main__':
    unittest.main()
