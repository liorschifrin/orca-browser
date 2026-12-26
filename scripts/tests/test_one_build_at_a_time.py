"""Check that builds take turns, using short shell commands in place of builds."""
import os
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import time
import unittest

SCRIPT = Path(__file__).parents[1] / 'one-build-at-a-time.sh'


def default_signals():
    """A test run started in the background ignores Ctrl-C, and would pass that on."""
    for number in (signal.SIGINT, signal.SIGHUP, signal.SIGTERM):
        signal.signal(number, signal.SIG_DFL)


@unittest.skipUnless(shutil.which('lockf'), 'needs the lockf command')
class OneBuildAtATimeTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name)
        self.env = {k: v for k, v in os.environ.items() if k != 'ORCA_BUILD_LOCK_HELD'}
        self.env['ORCA_SLOTS_DIR'] = str(self.base / 'slots')

    def start(self, command, **env):
        process = subprocess.Popen([SCRIPT, 'bash', '-c', command], cwd=self.base, env={**self.env, **env},
                                   text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                   start_new_session=True, preexec_fn=default_signals)
        self.addCleanup(process.communicate)
        return process

    def wait_for(self, name):
        deadline = time.time() + 60
        while not (self.base / name).exists():
            self.assertLess(time.time(), deadline, f'{name} never appeared')
            time.sleep(0.05)

    def test_second_build_waits_for_the_first(self):
        first = self.start('touch on; until [ -e go ]; do sleep 0.1; done; echo first >> order')
        self.wait_for('on')
        second = self.start('echo second >> order')
        self.assertIn('Waiting for another build', second.stderr.readline())
        self.assertFalse((self.base / 'order').exists())
        (self.base / 'go').touch()
        self.assertEqual((first.wait(60), second.wait(60)), (0, 0))
        self.assertEqual((self.base / 'order').read_text().split(), ['first', 'second'])

    def test_gives_up_without_running(self):
        first = self.start('touch on; until [ -e go ]; do sleep 0.1; done')
        self.wait_for('on')
        self.assertEqual(self.start('touch ran', ORCA_BUILD_WAIT='1').wait(60), 75)
        self.assertFalse((self.base / 'ran').exists())
        (self.base / 'go').touch()
        first.wait(60)

    def test_passes_on_the_exit_code_and_nests(self):
        self.assertEqual(self.start('exit 7').wait(60), 7)
        self.assertEqual(self.start(f'"{SCRIPT}" bash -c "exit 5"').wait(60), 5)

    def test_stopping_a_waiting_build_means_it_never_runs(self):
        first = self.start('touch on; until [ -e go ]; do sleep 0.1; done')
        self.wait_for('on')
        waiting = self.start('touch ran')
        waiting.stderr.readline()
        time.sleep(1)
        waiting.send_signal(signal.SIGTERM)
        self.assertEqual(waiting.wait(60), 143)
        (self.base / 'go').touch()
        first.wait(60)
        self.assertEqual(self.start('true').wait(60), 0)
        self.assertFalse((self.base / 'ran').exists())

    def test_stopping_a_build_ends_all_of_it_before_the_next_starts(self):
        # The innermost shell stands in for xcodebuild under run-tests.sh, slow to stop.
        inner = "trap 'sleep 2; echo stopped >> order; exit' TERM; touch on; while :; do sleep 0.1; done"
        # To the script alone, and to its whole group as Ctrl-C or a closed terminal does.
        for send, number in [(os.kill, signal.SIGTERM), (os.killpg, signal.SIGTERM),
                             (os.killpg, signal.SIGHUP), (os.killpg, signal.SIGINT)]:
            with self.subTest(send=send.__name__, signal=number.name):
                for name in ('on', 'order'):
                    (self.base / name).unlink(missing_ok=True)
                first = self.start(f'bash -c "{inner}"; true')
                self.wait_for('on')
                second = self.start('echo second >> order')
                second.stderr.readline()
                send(first.pid, number)
                self.assertEqual((first.wait(60), second.wait(60)), (143, 0))
                self.assertEqual((self.base / 'order').read_text().split(), ['stopped', 'second'])

    def test_stopping_just_as_the_lock_comes_free_means_it_never_runs(self):
        # Holds up the shell that starts the command, which already has the lock.
        slow = self.base / 'bin' / 'bash'
        slow.parent.mkdir()
        slow.write_text('#!/bin/bash\ntouch starting\nuntil [ -e go ]; do sleep 0.1; done\n'
                        '/bin/bash "$@"\ntouch finished\n')
        slow.chmod(0o755)
        first = self.start('touch ran', PATH=f'{slow.parent}:{os.environ["PATH"]}')
        self.wait_for('starting')
        first.send_signal(signal.SIGTERM)
        self.assertEqual(first.wait(60), 143)
        (self.base / 'go').touch()
        self.wait_for('finished')
        self.assertFalse((self.base / 'ran').exists())


if __name__ == '__main__':
    unittest.main()
