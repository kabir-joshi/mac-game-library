import unittest

from support import Sandbox, load


class Environment(unittest.TestCase):
    def setUp(self):
        self.sb = Sandbox()
        self.pc = load('profilectl', self.sb)

    def tearDown(self):
        self.sb.close()

    def test_settings_become_d3dmetal_variables(self):
        env = self.pc.env_for({}, {'dxr': True, 'fpsCap': 60, 'metal4': 'off', 'metalfx': True, 'metalHud': False})
        self.assertEqual(env['D3DM_SUPPORT_DXR'], '1')
        self.assertEqual(env['D3DM_MAX_FPS'], '60')
        self.assertEqual(env['D3DM_MTL4'], '0')
        self.assertEqual(env['D3DM_ENABLE_METALFX'], '1')
        self.assertEqual(env['MTL_HUD_ENABLED'], '')

    def test_no_cap_means_empty(self):
        env = self.pc.env_for({}, {'fpsCap': 0})
        self.assertEqual(env['D3DM_MAX_FPS'], '')
        self.assertEqual(env['D3DM_SUPPORT_DXR'], '0')

    def test_profile_variables_must_be_graphics_ones(self):
        self.assertEqual(self.pc.env_for({'env': {'DXVK_HUD': 'fps'}}, {})['DXVK_HUD'], 'fps')
        for bad in ('PATH', 'DYLD_INSERT_LIBRARIES', 'HOME', 'd3dm_lower'):
            with self.assertRaises(ValueError, msg=bad):
                self.pc.env_for({'env': {bad: 'x'}}, {})


class Verdicts(unittest.TestCase):
    def setUp(self):
        self.sb = Sandbox()
        self.lc = load('libraryctl', self.sb)

    def tearDown(self):
        self.sb.close()

    def test_unknown_game(self):
        self.assertEqual(self.lc.verdict_for(None)['verdict'], 'unknown')

    def test_only_harmless_anticheat_is_ok(self):
        self.assertEqual(self.lc.verdict_for({'anticheats': ['VAC'], 'status': 'Supported'})['verdict'], 'ok')

    def test_denied_kernel_anticheat_is_blocked(self):
        v = self.lc.verdict_for({'anticheats': ['Easy Anti-Cheat'], 'status': 'Denied'})
        self.assertEqual(v['verdict'], 'blocked')
        self.assertIn('Easy Anti-Cheat', v['note'])

    def test_supported_on_linux_still_warns_on_mac(self):
        v = self.lc.verdict_for({'anticheats': ['BattlEye'], 'status': 'Supported'})
        self.assertEqual(v['verdict'], 'warn')


if __name__ == '__main__':
    unittest.main()
