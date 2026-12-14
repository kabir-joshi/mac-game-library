import os
import shutil
import subprocess
import tempfile
import time
import unittest

from support import ROOT, Sandbox, load

MARK = 'Steam\\steam.exe gl-test-marker'


class FakeWine:
    def __init__(self):
        self.dir = os.path.realpath(tempfile.mkdtemp(prefix='gl-wine-'))
        self.wrapper = os.path.join(self.dir, 'Test.app')
        self.winedir = os.path.join(self.wrapper, 'Contents', 'SharedSupport', 'wine')
        os.makedirs(os.path.join(self.winedir, 'bin'))
        self.sleep = os.path.join(self.winedir, 'bin', 'sleeper')
        self.outside = os.path.join(self.dir, 'sleeper')
        src = os.path.join(self.dir, 'sleeper.c')
        with open(src, 'w') as f:
            f.write('#include <unistd.h>\n#include <stdlib.h>\n'
                    'int main(int c, char **v) { sleep(c > 1 ? atoi(v[1]) : 30); return 0; }\n')
        subprocess.run(['/usr/bin/cc', '-O', src, '-o', self.outside], check=True, capture_output=True)
        shutil.copyfile(self.outside, self.sleep)
        os.chmod(self.sleep, 0o755)
        self.procs = []

    def start(self, exe, mark=MARK):
        p = subprocess.Popen(['/bin/zsh', '-c', f'exec -a "{mark}" "{exe}" 30'])
        self.procs.append(p)
        return p

    def spawn(self, exe):
        return self.start(exe).pid

    def close(self):
        for p in self.procs:
            p.kill()
            p.wait()
        shutil.rmtree(self.dir, ignore_errors=True)


class Matching(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.w = FakeWine()
        cls.ours = cls.w.spawn(cls.w.sleep)
        cls.other = cls.w.spawn(cls.w.outside)
        time.sleep(0.5)

    @classmethod
    def tearDownClass(cls):
        cls.w.close()

    def zsh(self, body, env=None):
        script = f'source "{ROOT}/steamlib.sh"; WINEDIR="{self.w.winedir}"; {body}'
        return subprocess.run(['/bin/zsh', '-c', script], capture_output=True, text=True, timeout=30,
                              env=env or os.environ)

    def test_shell_finds_only_our_process(self):
        r = self.zsh("ours_matching 'gl-test-marker'")
        self.assertEqual(r.stdout.split(), [str(self.ours)])

    def test_shell_running_check(self):
        self.assertEqual(self.zsh("ours_running 'gl-test-marker'").returncode, 0)
        self.assertNotEqual(self.zsh("ours_running 'gl-test-nothing-matches'").returncode, 0)

    def test_python_finds_only_our_process(self):
        sb = Sandbox()
        try:
            wp = load('winproc', sb)
            self.assertEqual(wp.in_wine([self.ours, self.other], self.w.wrapper), {self.ours})
            self.assertEqual(wp.in_wine([], self.w.wrapper), set())
        finally:
            sb.close()

    def test_kill_leaves_other_bottles_alone(self):
        mark = 'Steam\\steam.exe gl-test-kill'
        victim = self.w.start(self.w.sleep, mark)
        bystander = self.w.start(self.w.outside, mark)
        time.sleep(0.5)
        self.zsh("kill_ours 9 'gl-test-kill'")
        self.assertEqual(victim.wait(timeout=5), -9)
        time.sleep(0.3)
        self.assertIsNone(bystander.poll())


class LsofParsing(unittest.TestCase):
    def test_parse(self):
        sb = Sandbox()
        try:
            wp = load('winproc', sb)
            text = 'p10\nn/x/Test.app/Contents/SharedSupport/wine/bin/wine\np11\nn/usr/bin/other\np12\nnnot-a-path\n'
            self.assertEqual(wp.parse_lsof(text, '/x/Test.app/Contents/SharedSupport/wine/'), {10})
            self.assertEqual(wp.parse_lsof('', '/x/'), set())
        finally:
            sb.close()


class SessionEnvironment(unittest.TestCase):
    def setUp(self):
        self.dir = os.path.realpath(tempfile.mkdtemp(prefix='gl-env-'))
        self.log = os.path.join(self.dir, 'calls')
        stub = os.path.join(self.dir, 'launchctl')
        with open(stub, 'w') as f:
            f.write(f'#!/bin/zsh\nprint -r -- "$*" >> "{self.log}"\n')
        os.chmod(stub, 0o755)
        self.env = dict(os.environ, PATH=f'{self.dir}:/usr/bin:/bin:/usr/sbin:/sbin')

    def tearDown(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    def calls(self, body):
        envfile = os.path.join(self.dir, 'envfile')
        script = (f'source "{ROOT}/steamlib.sh"; ENVFILE="{envfile}"; '
                  'BASE_VARS=(D3DM_SUPPORT_DXR D3DM_MAX_FPS); ENV_VARS=($BASE_VARS DXVK_HUD); '
                  'D3DM_SUPPORT_DXR=1; D3DM_MAX_FPS=60; DXVK_HUD=; ' + body)
        r = subprocess.run(['/bin/zsh', '-c', script], capture_output=True, text=True, env=self.env, timeout=30)
        self.assertEqual(r.returncode, 0, r.stderr)
        if not os.path.exists(self.log):
            return []
        with open(self.log) as f:
            return f.read().splitlines()

    def test_push_then_clear_leaves_nothing_set(self):
        c = self.calls('push_env; clear_env')
        self.assertIn('setenv D3DM_SUPPORT_DXR 1', c)
        self.assertIn('setenv D3DM_MAX_FPS 60', c)
        last = {}
        for line in c:
            parts = line.split()
            last[parts[1]] = parts[0]
        self.assertTrue(all(v == 'unsetenv' for v in last.values()), last)

    def test_clear_also_removes_variables_from_the_last_launch(self):
        with open(os.path.join(self.dir, 'envfile'), 'w') as f:
            f.write('WINE_OLD_SETTING=1\n')
        self.assertIn('unsetenv WINE_OLD_SETTING', self.calls('clear_env'))


class SteamScript(unittest.TestCase):
    def setUp(self):
        with open(os.path.join(ROOT, 'steam.sh')) as f:
            self.src = f.read()

    def test_no_machine_wide_steam_matching(self):
        for bad in ("pgrep -f 'Steam", "pkill -9 -f 'Steam", "pgrep -f steamwebhelper", "pgrep -f 'Binaries"):
            self.assertNotIn(bad, self.src)

    def test_every_launch_that_sets_session_env_clears_it(self):
        self.assertEqual(self.src.count('push_env'), 3)
        self.assertGreaterEqual(self.src.count('clear_env'), 4)

    def test_syntax(self):
        for f in ('steam.sh', 'steamlib.sh'):
            r = subprocess.run(['/bin/zsh', '-n', os.path.join(ROOT, f)], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stderr)


if __name__ == '__main__':
    unittest.main()
