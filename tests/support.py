import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
ROOT = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))


class Sandbox:
    def __init__(self):
        self.dir = os.path.realpath(tempfile.mkdtemp(prefix='gl-test-'))
        self.base = os.path.join(self.dir, 'base')
        os.makedirs(self.base)
        self.config = os.path.join(self.dir, 'config.json')
        with open(self.config, 'w') as f:
            json.dump({'version': 1, 'base': self.base}, f)
        self.env = dict(os.environ, GAMELIBRARY_CONFIG=self.config, HOME=self.dir)

    def close(self):
        shutil.rmtree(self.dir, ignore_errors=True)


def load(name, sandbox):
    old = os.environ.get('GAMELIBRARY_CONFIG')
    os.environ['GAMELIBRARY_CONFIG'] = sandbox.config
    try:
        spec = importlib.util.spec_from_file_location(f'{name}_under_test', os.path.join(ROOT, f'{name}.py'))
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod
    finally:
        if old is None:
            os.environ.pop('GAMELIBRARY_CONFIG', None)
        else:
            os.environ['GAMELIBRARY_CONFIG'] = old


def run(args, sandbox, **kw):
    return subprocess.run(args, cwd=ROOT, env=sandbox.env, capture_output=True, text=True, timeout=60, **kw)
