"""Run the real ship script in a temporary checkout, with Apple's tools and RoamRun faked."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).parents[1] / 'ship-to-phone.sh'

# Each fake appends to $FAKE/calls. The phone answers while $FAKE/reachable exists.
FAKES = {
    'xcrun': '''#!/bin/bash
echo "xcrun $*" >> "$FAKE/calls"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --json-output) out="$2"; shift ;;
        list) what=list ;;
        details) what=details ;;
        install) what=install ;;
        launch) what=launch ;;
    esac
    shift
done
if [[ -f "$FAKE/two-phones" && "$what" == list ]]; then
    one='{"hardwareProperties":{"udid":"A","deviceType":"iPhone","reality":"physical"},"connectionProperties":{"tunnelState":"unavailable","pairingState":"paired"}}'
    echo "{\\"result\\":{\\"devices\\":[$one,${one/\\"A\\"/\\"B\\"}]}}" > "$out"; exit
fi
state=unavailable; [[ -f "$FAKE/reachable" ]] && state=connected
hardware='{"udid":"PHONE","deviceType":"iPhone","reality":"physical"}'
connection="{\\"tunnelState\\":\\"$state\\",\\"pairingState\\":\\"paired\\"}"
case "$what" in
    list) echo "{\\"result\\":{\\"devices\\":[{\\"hardwareProperties\\":$hardware,\\"connectionProperties\\":$connection}]}}" > "$out" ;;
    details) echo "{\\"result\\":{\\"hardwareProperties\\":$hardware,\\"connectionProperties\\":$connection}}" > "$out" ;;
    install)
        # $FAKE/install-failures holds how many installs still have to fail.
        left="$(cat "$FAKE/install-failures" 2>/dev/null || echo 0)"
        if [[ "$left" -gt 0 ]]; then echo $((left - 1)) > "$FAKE/install-failures"; echo "CoreDeviceError error 4000"; exit 1; fi ;;
    launch) [[ ! -f "$FAKE/locked" ]] ;;
esac
''',
    'xcodebuild': '''#!/bin/bash
echo "xcodebuild $*" >> "$FAKE/calls"
# $FAKE/during-build is run as a script, to change things while a build is going.
if [[ -f "$FAKE/during-build" ]]; then mv "$FAKE/during-build" "$FAKE/now"; /bin/bash "$FAKE/now" || exit 1; fi
[[ "$*" == *-allowProvisioningDeviceRegistration* ]] && rm -f "$FAKE/build-error"
[[ -f "$FAKE/drop-during-build" ]] && rm -f "$FAKE/reachable"
if [[ -f "$FAKE/build-error" ]]; then cat "$FAKE/build-error"; exit 65; fi
''',
    'defaults': '''#!/bin/bash
cat "$FAKE/accounts"
''',
    'security': '''#!/bin/bash
cat "${@: -1}"
''',
    'gh': '''#!/bin/bash
exit 1
''',
    'roamrun': '''#!/bin/bash
echo "roamrun $*" >> "$FAKE/calls"
case "$1" in
    devices) echo '[{"name":"iPhone","udid":"PHONE"}]' ;;
    status) if [[ -f "$FAKE/bridge-stuck" ]]; then echo "[{\\"state\\":\\"error\\",\\"owner\\":\\"$(cat "$FAKE/bridge-stuck")\\"}]"; exit 1; fi ;;
    down) rm -f "$FAKE/bridge-stuck" ;;
    up) if [[ -f "$FAKE/bridge-works" && ! -f "$FAKE/bridge-stuck" ]]; then touch "$FAKE/reachable"; else exit 1; fi ;;
    doctor) echo '{"checks":[{"result":"ok","message":"Fine","fix":null},{"result":"fail","message":"Phone is asleep","fix":"Unlock it"}]}'; exit 1 ;;
esac
''',
}
SIGNED_IN = '{ "IDE.Identifiers.Prod" = ( { identifier = "someone"; } ); }'
SIGNED_OUT = '{\n    "IDE.Identifiers.Prod" =     (\n    );\n}'


class ShipTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        base = Path(temp.name).resolve()
        self.fake, self.slots, self.profiles, self.root = (
            base / name for name in ('fake', 'slots', 'profiles', 'checkout'))
        for folder in (self.fake / 'bin', self.slots, self.profiles, self.root / 'scripts'):
            folder.mkdir(parents=True)
        for name, body in FAKES.items():
            tool = self.fake / 'bin' / name
            tool.write_text(body)
            tool.chmod(0o755)
        shutil.copy(SCRIPT, self.root / 'scripts')
        (self.root / '.gitignore').write_text('build/\n')
        for args in (['init', '-qb', 'feature'], ['add', '.'],
                     ['-c', 'user.name=Test', '-c', 'user.email=test@example.com', 'commit', '-qm', 'initial']):
            subprocess.run(['git', *args], cwd=self.root, check=True, capture_output=True)
        self.set('accounts', SIGNED_IN)
        self.set('reachable')

    def set(self, name, text=''):
        (self.fake / name).write_text(text)

    def ship(self, *args):
        env = {**os.environ, 'PATH': f"{self.fake / 'bin'}:{os.environ['PATH']}", 'FAKE': str(self.fake),
               'ORCA_SLOTS_DIR': str(self.slots), 'ORCA_PROFILES_DIR': str(self.profiles),
               'ORCA_ROAMRUN': str(self.fake / 'bin/roamrun'), 'ORCA_ROAMRUN_DEVICE': 'iPhone'}
        env.pop('ORCA_DEVICE', None)
        result = subprocess.run(['/bin/bash', 'scripts/ship-to-phone.sh', *(args or ('--changed', 'A change'))],
                                cwd=self.root, env=env, text=True, capture_output=True)
        self.assertFalse((self.slots / '.lock').exists(), 'left the slot lock behind')
        return result

    def calls(self, text):
        path = self.fake / 'calls'
        return sum(text in line for line in path.read_text().splitlines()) if path.exists() else 0

    def hold(self, slot, branch='feature', worktree=None, commit='0000000'):
        text = f'branch={branch}\nworktree={worktree or self.root}\ncommit={commit}\nlabel=Held\nbuilt_epoch=1\n'
        (self.slots / str(slot)).write_text(text)
        return text

    def other_branch(self, slot):
        subprocess.run(['git', 'branch', '-f', f'other{slot}'], cwd=self.root, check=True)
        # A different path to the same repository stands in for another worktree.
        link = self.root.parent / f'other{slot}'
        if not link.exists():
            link.symlink_to(self.root)
        return self.hold(slot, f'other{slot}', link)

    def profile(self, bundle, expires):
        (self.profiles / f'{bundle}.mobileprovision').write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>ExpirationDate</key><date>{expires}</date>
<key>Entitlements</key><dict><key>application-identifier</key><string>TEAM.{bundle}</string></dict></dict></plist>''')

    def test_reachable_phone_installs_without_roamrun(self):
        result = self.ship()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('branch=feature', (self.slots / '1').read_text())
        self.assertEqual(self.calls('roamrun'), 0)
        self.assertEqual(self.calls('device install'), 1)

    def test_distant_phone_is_bridged_even_with_device_given(self):
        for args in ((), ('--device', 'PHONE', '--changed', 'A change')):
            (self.fake / 'reachable').unlink(missing_ok=True)
            self.set('bridge-works')
            result = self.ship(*args)
            self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls('roamrun up iPhone -d'), 2)

    def test_unreachable_phone_stops_before_building(self):
        (self.fake / 'reachable').unlink()
        self.set('accounts', SIGNED_OUT)
        result = self.ship()
        self.assertEqual(result.returncode, 6)
        self.assertIn('Phone is asleep. Unlock it', result.stderr)
        self.assertIn('also signed out', result.stderr)
        self.assertEqual(self.calls('xcodebuild'), 0)
        self.assertFalse((self.slots / '1').exists())

    def test_no_paired_device_says_so(self):
        result = self.ship('--ipad', '--changed', 'A change')
        self.assertEqual(result.returncode, 6)
        self.assertIn('No iPad is paired', result.stderr)

    def test_signed_out_stops_before_building_and_gives_back_the_slot(self):
        self.set('accounts', SIGNED_OUT)
        self.profile('com.liorschifrin.OrcaBrowser.dev1', '2001-01-01T00:00:00Z')
        self.profile('com.liorschifrin.OrcaBrowser', '2999-01-01T00:00:00Z')
        result = self.ship()
        self.assertEqual(result.returncode, 5)
        self.assertIn('Settings > Accounts', result.stderr)
        self.assertEqual(self.calls('xcodebuild'), 0)
        self.assertFalse((self.slots / '1').exists())

    def test_signed_out_still_builds_with_an_unexpired_profile(self):
        self.set('accounts', SIGNED_OUT)
        self.profile('com.liorschifrin.OrcaBrowser.dev1', '2999-01-01T00:00:00Z')
        result = self.ship()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_signing_failure_in_the_build_is_told_apart_from_code(self):
        self.set('build-error', 'x.xcodeproj: error: No Accounts: Add a new account in Accounts settings.\n')
        self.assertEqual(self.ship().returncode, 5)
        self.set('build-error', 'Tab.swift:1:1: error: cannot find type\n')
        result = self.ship()
        self.assertEqual(result.returncode, 1)
        self.assertNotIn('Accounts', result.stderr)
        self.assertFalse((self.slots / '1').exists())

    def test_dropped_install_is_retried_once_without_rebuilding(self):
        self.set('install-failures', '1')
        result = self.ship()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.calls('xcodebuild'), self.calls('device install')), (1, 2))
        self.set('install-failures', '5')
        self.assertEqual(self.ship().returncode, 6)
        self.assertEqual(self.calls('device install'), 4)

    def test_link_lost_during_the_build_is_reopened(self):
        self.set('drop-during-build')
        self.set('bridge-works')
        result = self.ship()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls('device install'), 1)

    def test_failed_rebuild_keeps_the_slot_already_held(self):
        held = self.hold(2)
        self.set('build-error', 'error: cannot find type\n')
        result = self.ship()
        self.assertEqual(result.returncode, 1)
        self.assertEqual((self.slots / '2').read_text(), held)
        self.assertNotIn('gave back', result.stderr)

    def test_failed_takeover_restores_both_slots(self):
        other, mine = self.other_branch(1), self.hold(2)
        self.set('build-error', 'error: cannot find type\n')
        self.assertEqual(self.ship('--takeover', '1', '--changed', 'A change').returncode, 1)
        self.assertEqual((self.slots / '1').read_text(), other)
        self.assertEqual((self.slots / '2').read_text(), mine)
        (self.fake / 'build-error').unlink()
        self.assertEqual(self.ship('--takeover', '1', '--changed', 'A change').returncode, 0)
        self.assertIn('branch=feature', (self.slots / '1').read_text())
        self.assertFalse((self.slots / '2').exists())

    def test_slot_taken_over_during_the_build_is_left_to_its_new_holder(self):
        other = self.other_branch(2)
        for build_fails in (False, True):
            (self.slots / '1').unlink(missing_ok=True)
            self.set('during-build', f'cp "{self.slots}/2" "{self.slots}/1"; exit {int(build_fails)}')
            result = self.ship()
            self.assertEqual(result.returncode, 1 if build_fails else 3, result.stderr)
            self.assertEqual((self.slots / '1').read_text(), other)
        self.assertEqual(self.calls('device install'), 0)

    def test_failed_build_leaves_the_slot_to_a_newer_run_of_the_branch(self):
        self.set('during-build', f'sed -i "" "s/^run=.*/run=newer/" "{self.slots}/1"; exit 1')
        self.assertEqual(self.ship().returncode, 1)
        self.assertIn('run=newer', (self.slots / '1').read_text())

    def test_failed_takeover_does_not_restore_over_a_newer_claim(self):
        # Moving to slot 1 frees slot 2, which a third branch claims during the build.
        newer = self.other_branch(2)
        (self.slots / '2').rename(self.fake / 'newer')
        other = self.other_branch(1)
        self.hold(2)
        self.set('during-build', f'cp "{self.fake}/newer" "{self.slots}/2"; exit 1')
        self.assertEqual(self.ship('--takeover', '1', '--changed', 'A change').returncode, 1)
        self.assertEqual((self.slots / '1').read_text(), other)
        self.assertEqual((self.slots / '2').read_text(), newer)

    def test_locked_phone_still_counts_as_installed(self):
        self.set('locked')
        result = self.ship()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("couldn't launch", result.stdout)
        self.assertTrue((self.slots / '1').exists())

    def test_stuck_bridge_is_restarted_only_when_the_command_line_runs_it(self):
        self.set('bridge-works')
        for owner, code, downs in (('RoamRun app', 6, 0), ('roamrun CLI, pid 1', 0, 1)):
            (self.fake / 'reachable').unlink(missing_ok=True)
            self.set('bridge-stuck', owner)
            self.assertEqual(self.ship().returncode, code)
            self.assertEqual(self.calls('roamrun down'), downs)

    def test_another_device_is_not_bridged_as_the_phone(self):
        (self.fake / 'reachable').unlink()
        self.set('bridge-works')
        tool = self.fake / 'bin/xcrun'
        tool.write_text(tool.read_text().replace('"udid":"PHONE"', '"udid":"PAD"').replace('"iPhone"', '"iPad"'))
        self.assertEqual(self.ship('--ipad', '--changed', 'A change').returncode, 6)
        self.assertEqual(self.calls('roamrun up'), 0)

    def test_device_name_is_bridged_and_used_by_its_identifier(self):
        (self.fake / 'reachable').unlink()
        self.set('bridge-works')
        result = self.ship('--device', 'My phone', '--changed', 'A change')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls('device install app --device PHONE'), 1)

    def test_two_phones_need_a_choice(self):
        self.set('two-phones')
        self.assertEqual(self.ship().returncode, 2)

    def test_unregistered_phone_is_registered_with_one_more_build(self):
        errors = ('x: error: Communication with Apple failed: Your team has no devices from which to generate a '
                  "provisioning profile.\nx: error: No profiles for 'x' were found\n")
        self.set('build-error', errors)
        result = self.ship()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.calls('xcodebuild'), self.calls('-destination id=PHONE')), (2, 1))

    def test_signed_in_signing_failure_does_not_ask_for_a_sign_in(self):
        for error in ("No profiles for 'x' were found", 'No signing certificate "iOS Development" found',
                      'Communication with Apple failed: The Internet connection appears to be offline.'):
            self.set('build-error', f'x: error: {error}\n')
            result = self.ship()
            self.assertEqual(result.returncode, 5)
            self.assertIn(error, result.stderr)
            self.assertNotIn('Settings > Accounts', result.stderr)

    def test_as_main_holds_the_regular_app_and_others_are_refused(self):
        self.assertEqual(self.ship('--as-main', '--changed', 'A change').returncode, 0)
        self.assertIn('branch=feature', (self.slots / 'main-holder').read_text())
        self.other_branch(1)
        held = (self.slots / '1').rename(self.slots / 'main-holder').read_text()
        (self.fake / 'reachable').unlink()  # the hold is reported before the phone
        for mode in ('--as-main', '--main'):
            if mode == '--main':
                subprocess.run(['git', 'checkout', '-qb', 'main'], cwd=self.root, check=True)
            self.assertEqual(self.ship(mode, '--changed', 'A change').returncode, 4)
        self.assertEqual((self.slots / 'main-holder').read_text(), held)
        self.assertEqual(self.calls('xcodebuild'), 1)

    def test_full_slots_are_left_alone(self):
        (self.fake / 'reachable').unlink()  # full slots are reported before the phone
        held = [self.other_branch(1), self.other_branch(2)]
        self.assertEqual(self.ship().returncode, 3)
        self.assertEqual([(self.slots / n).read_text() for n in '12'], held)
        self.assertEqual(self.calls('xcodebuild'), 0)

    def test_build_only_needs_no_phone(self):
        (self.fake / 'reachable').unlink()
        result = self.ship('--build-only', '--changed', 'A change')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls('xcrun'), 0)

    def test_main_stops_when_signed_out_and_releases_its_lock(self):
        subprocess.run(['git', 'checkout', '-qb', 'main'], cwd=self.root, check=True)
        self.set('accounts', SIGNED_OUT)
        self.assertEqual(self.ship('--main').returncode, 5)
        self.assertFalse((self.slots / '.main-lock').exists())
        self.assertFalse((self.slots / 'main').exists())


if __name__ == '__main__':
    unittest.main()
