#!/usr/bin/env python3
"""Isolated subprocess lifecycle tests; never invoke the real Security CLI."""
import fcntl
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest

SIGNER = Path(__file__).with_name('signing.py').resolve()
MOCK = r'''#!/usr/bin/env python3
import fcntl, json, os, shlex, sys, time
from pathlib import Path
root = Path(os.environ['MODEL_ROOT'])
state_file = root/'state.json'
state = json.loads(state_file.read_text())
args = sys.argv[1:]
if args == ['-i']:
    args = shlex.split(sys.stdin.read())
command = args[0]
if command in ('unlock-keychain', 'lock-keychain'):
    with (root/'signing.lock').open('a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            pass
        else:
            raise AssertionError('unlock/relock occurred outside serialized scope')
state['events'].append(command)
mode = os.environ['MODE']
code = 0
output = ''
if command == 'find-generic-password':
    output = 'private-test-secret'
elif command == 'unlock-keychain':
    state['locked'] = False
elif command == 'find-certificate':
    output = 'SHA-1 hash: ' + 'A'*40
    if mode == 'unlock-failure': code = 9
elif command == 'list-keychains':
    if '-s' in args:
        entries = args[args.index('-s')+1:]
        if mode == 'cleanup-failure' and state['sign_started'] and state['dedicated'] not in entries:
            code = 9
        else:
            state['search'] = entries
    else:
        output = '\n'.join('"'+entry+'"' for entry in state['search'])
elif command == 'lock-keychain':
    assert args[1] == state['dedicated'], 'must not lock login keychain'
    if mode == 'lock-failure':
        code = 9
    else:
        state['locked'] = True
elif command == '--force':
    assert not state['locked']
    assert state['dedicated'] in state['search']
    state['sign_started'] = True
    state['search'].append('/external-concurrent.keychain-db')
    state_file.write_text(json.dumps(state))
    (root/'started').write_text(str(os.getpid()))
    if mode == 'sigterm':
        time.sleep(60)
    code = 7 if mode in ('sign-failure', 'cleanup-failure') else 0
else:
    raise AssertionError(command)
state_file.write_text(json.dumps(state))
print(output)
sys.exit(code)
'''
WORKER = r'''
import importlib.util, json, os, signal
from pathlib import Path
spec = importlib.util.spec_from_file_location('signing', os.environ['SIGNER'])
s = importlib.util.module_from_spec(spec)
spec.loader.exec_module(s)
s.ROOT = Path(os.environ['MODEL_ROOT'])
s.SECURITY = s.CODESIGN = str(s.ROOT/'mock')
s.verify = lambda *args: None
previous = signal.getsignal(signal.SIGTERM)
try:
    config = {'sha1':'A'*40, 'keychain':str(s.ROOT/'dedicated.keychain-db')}
    if os.environ['MODE'] == 'provision-failure':
        with s.signing_search_list(config, provisioning=True):
            path = s.ROOT/'state.json'
            model = json.loads(path.read_text())
            model['search'].append(config['keychain'])
            model['locked'] = False
            path.write_text(json.dumps(model))
            raise RuntimeError('modeled provisioning failure after keychain creation')
    else:
        s.sign(s.ROOT/'fixture', config)
finally:
    assert signal.getsignal(signal.SIGTERM) == previous
'''


class SigningCleanup(unittest.TestCase):
    def exercise(self, mode, preexisting=False, block_lock=False):
        with tempfile.TemporaryDirectory(prefix='clarity-cleanup-model-') as directory:
            root = Path(directory)
            dedicated = str(root/'dedicated.keychain-db')
            search = ['/login.keychain-db'] + ([dedicated] if preexisting else [])
            (root/'state.json').write_text(json.dumps(dict(search=search, dedicated=dedicated,
                locked=True, events=[], sign_started=False)))
            (root/'mock').write_text(MOCK)
            (root/'mock').chmod(0o700)
            env = dict(os.environ, MODEL_ROOT=str(root), SIGNER=str(SIGNER), MODE=mode)
            held_lock = (root/'signing.lock').open('a')
            if block_lock:
                fcntl.flock(held_lock, fcntl.LOCK_EX)
            process = subprocess.Popen([sys.executable, '-c', WORKER], env=env,
                                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            try:
                if block_lock:
                    time.sleep(.2)
                    self.assertIsNone(process.poll())
                    self.assertEqual(json.loads((root/'state.json').read_text())['events'], [])
                    fcntl.flock(held_lock, fcntl.LOCK_UN)
                child_pid = None
                if mode == 'sigterm':
                    deadline = time.monotonic()+10
                    while not (root/'started').exists():
                        if process.poll() is not None or time.monotonic() > deadline:
                            self.fail('signing subprocess never reached codesign')
                        time.sleep(.02)
                    child_pid = int((root/'started').read_text())
                    process.send_signal(signal.SIGTERM)
                stdout, stderr = process.communicate(timeout=10)
            finally:
                held_lock.close()
                if process.poll() is None:
                    process.kill()
                    process.communicate()
            self.assertNotIn('private-test-secret', stdout+stderr)
            state = json.loads((root/'state.json').read_text())
            self.assertEqual(state['events'][0], 'list-keychains' if mode == 'provision-failure' else 'find-generic-password')
            self.assertEqual(state['events'][-1], 'lock-keychain')
            expected = search + ([] if mode in ('unlock-failure', 'provision-failure') else ['/external-concurrent.keychain-db'])
            if mode == 'cleanup-failure':
                expected = ['/login.keychain-db', dedicated, '/external-concurrent.keychain-db']
                self.assertIn('user search-list cleanup failed', stderr)
            self.assertEqual(state['search'], expected)
            self.assertEqual(state['locked'], mode != 'lock-failure')
            self.assertEqual(process.returncode, 143 if mode == 'sigterm' else (0 if mode == 'success' else 1))
            if mode == 'lock-failure':
                self.assertIn('dedicated signing keychain relock failed', stderr)
            if child_pid is not None:
                with self.assertRaises(ProcessLookupError):
                    os.kill(child_pid, 0)

    def test_waiting_signer_does_not_unlock(self): self.exercise('success', block_lock=True)
    def test_provisioning_scope_cleans_created_chain_after_failure(self): self.exercise('provision-failure')
    def test_success(self): self.exercise('success')
    def test_preexisting_entry_preserved(self): self.exercise('success', preexisting=True)
    def test_unlock_verification_failure_still_locks(self): self.exercise('unlock-failure')
    def test_signing_failure(self): self.exercise('sign-failure')
    def test_cleanup_failure_still_locks(self): self.exercise('cleanup-failure')
    def test_lock_failure_is_reported(self): self.exercise('lock-failure')
    def test_sigterm_unwinds_and_reaps_child(self): self.exercise('sigterm')


if __name__ == '__main__':
    unittest.main(verbosity=2)
