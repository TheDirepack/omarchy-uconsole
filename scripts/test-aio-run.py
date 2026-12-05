#!/usr/bin/env python3
"""Use fake pinctrl/aiov2_ctl and real processes; no GPIO or root required."""
import json
import os
import pwd
import shutil
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest

RUNNER = Path(__file__).resolve().parent / "sdr/aio-run"


class Rails(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.state = self.root / "state"
        self.state.mkdir()
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.env = dict(os.environ, AIO_RUN_STATE=str(self.state),
                        MOCK=str(self.root), PATH=str(self.bin) + ":" + os.environ["PATH"])
        for rail in ("USB", "LORA", "GPS", "SDR"):
            (self.root / rail).write_text("lo")
        for name, script in {
            "pinctrl": """#!/bin/sh
case "$2" in 23) r=USB;; 16) r=LORA;; 27) r=GPS;; 7) r=SDR;; *) exit 1;; esac
[ ! -e "$MOCK/hang-read" ] || exec sleep 30
[ ! -e "$MOCK/fail-read" ] || exit 1
mode=op
[ ! -f "$MOCK/$r.mode" ] || mode=$(cat "$MOCK/$r.mode")
printf '%s: %s -- pd | %s\\n' "$2" "$mode" "$(cat "$MOCK/$r")"
""",
            "aiov2_ctl": """#!/bin/sh
echo "$1 $2" >> "$MOCK/log"
if [ -e "$MOCK/hang-$1-$2" ]; then
    (sleep 4; echo hi > "$MOCK/late-toggle") &
    wait
fi
[ ! -e "$MOCK/fail-$1-$2" ] || exit 1
[ ! -e "$MOCK/silent-$1-$2" ] || exit 0
[ ! -f "$MOCK/$1.mode" ] || echo op > "$MOCK/$1.mode"
case "$2" in on) echo hi > "$MOCK/$1";; off) echo lo > "$MOCK/$1";; esac
""",
        }.items():
            path = self.bin / name
            path.write_text(script)
            path.chmod(0o755)

    def run_aio(self, *args):
        return subprocess.run([sys.executable, str(RUNNER), *args], env=self.env,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=10)

    def assert_rail(self, rail, state):
        self.assertEqual((self.root / rail).read_text().strip(), state)

    def start(self, *args):
        process = subprocess.Popen([sys.executable, str(RUNNER), *args], env=self.env)
        self.addCleanup(lambda: (process.kill(), process.wait()) if process.poll() is None else None)
        return process

    def wait_file(self, path):
        for _ in range(200):
            if path.exists():
                return
            time.sleep(.025)
        self.fail(f"not created: {path}")

    def test_overlap_and_original_state(self):
        ready = self.root / "ready"
        first = self.start("USB", "--", "sh", "-c", 'touch "$MOCK/ready"; sleep 2')
        self.wait_file(ready)
        self.assert_rail("USB", "hi")
        self.assertEqual(self.run_aio("USB,USB", "--", "true").returncode, 0)
        self.assert_rail("USB", "hi")
        self.assertEqual(first.wait(timeout=5), 0)
        self.assert_rail("USB", "lo")
        (self.root / "USB").write_text("hi")
        self.assertEqual(self.run_aio("USB", "--", "true").returncode, 0)
        self.assert_rail("USB", "hi")

    @unittest.skipUnless(os.geteuid() == 0 and shutil.which("runuser"),
                         "actual cross-UID test requires root")
    def test_cross_user_overlap(self):
        account = pwd.getpwnam("nobody")
        # Share a setgid state directory just as systemd-tmpfiles does on device.
        self.root.chmod(0o755)
        os.chown(self.state, 0, account.pw_gid)
        self.state.chmod(0o2770)
        for rail in ("USB", "LORA", "GPS", "SDR"):
            os.chown(self.root / rail, 0, account.pw_gid)
            (self.root / rail).chmod(0o660)
        log = self.root / "log"
        log.touch()
        os.chown(log, 0, account.pw_gid)
        log.chmod(0o660)
        # Copy the executable outside the potentially non-traversable checkout.
        script = self.root / "aio-run"
        shutil.copyfile(RUNNER, script)
        script.chmod(0o755)
        first = self.start("USB", "--", "sh", "-c", 'touch "$MOCK/ready"; sleep 3')
        self.wait_file(self.root / "ready")
        second = subprocess.run(
            ["runuser", "-u", "nobody", "--", sys.executable, str(script),
             "USB", "--", "true"], env=self.env, capture_output=True, timeout=10)
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assert_rail("USB", "hi")
        self.assertEqual(first.wait(timeout=6), 0)
        self.assert_rail("USB", "lo")
        self.assertEqual(log.read_text().splitlines(), ["USB on", "USB off"])

    def test_partial_and_silent_failure(self):
        (self.root / "silent-LORA-on").touch()
        result = self.run_aio("USB,LORA", "--", "sh", "-c", 'touch "$MOCK/ran"')
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.root / "ran").exists())
        self.assert_rail("USB", "lo")
        self.assert_rail("LORA", "lo")

    def test_failed_restore_retries(self):
        (self.root / "fail-USB-off").touch()
        self.assertNotEqual(self.run_aio("USB", "--", "true").returncode, 0)
        self.assert_rail("USB", "hi")
        self.assertTrue((self.state / "USB.restore").exists())
        (self.root / "fail-USB-off").unlink()
        self.assertEqual(self.run_aio("--reap").returncode, 0)
        self.assert_rail("USB", "lo")

    def test_descendant_and_killed_launcher(self):
        ready = self.root / "ready"
        process = self.start("USB", "--", "sh", "-c", 'sleep 2 & touch "$MOCK/ready"; wait')
        self.wait_file(ready)
        process.kill()
        process.wait()
        self.assertEqual(self.run_aio("--reap").returncode, 0)
        self.assert_rail("USB", "hi")
        time.sleep(2.2)
        self.assertEqual(self.run_aio("--reap").returncode, 0)
        self.assert_rail("USB", "lo")

    def test_failed_session_publication_does_not_launch(self):
        # Execute the real wrapper with a fault injected at session publication.
        code = """
import runpy, sys
mod = runpy.run_path(sys.argv[1])
main = mod["main"]
original = main.__globals__["write_record"]
def fail_session(path, record):
    if "session" in record:
        raise OSError("simulated failed lease publication")
    return original(path, record)
main.__globals__["write_record"] = fail_session
sys.argv = [sys.argv[1], "USB", "--", "sh", "-c", 'touch "$MOCK/ran"']
try:
    main()
except OSError:
    sys.exit(1)
sys.exit(0)
"""
        result = subprocess.run([sys.executable, "-c", code, str(RUNNER)],
                                env=self.env, capture_output=True, timeout=10)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertFalse((self.root / "ran").exists())
        self.assert_rail("USB", "lo")
        self.assertFalse(list(self.state.glob("*.lease")))

    def test_descendant_after_direct_child_exits(self):
        result = self.run_aio("USB", "--", "sh", "-c", 'sleep 2 >/dev/null 2>&1 &')
        self.assertEqual(result.returncode, 0)
        self.assert_rail("USB", "hi")
        time.sleep(2.2)
        self.assertEqual(self.run_aio("--reap").returncode, 0)
        self.assert_rail("USB", "lo")

    def test_atomic_instance_reservation(self):
        args = ("--single-instance", "radio-test", "USB", "--", "sh", "-c",
                'echo launched >> "$MOCK/launches"; sleep 1')
        first = self.start(*args)
        second = self.start(*args)
        self.assertEqual(first.wait(timeout=5), 0)
        self.assertEqual(second.wait(timeout=5), 0)
        self.assertEqual((self.root / "launches").read_text().splitlines(), ["launched"])
        self.assert_rail("USB", "lo")
        self.assertEqual(self.run_aio(*args).returncode, 0)
        self.assertEqual(len((self.root / "launches").read_text().splitlines()), 2)

    def test_instance_survives_direct_child(self):
        args = ("--single-instance", "radio-test", "USB", "--")
        self.assertEqual(self.run_aio(*args, "sh", "-c",
                                     'sleep 2 >/dev/null 2>&1 &').returncode, 0)
        self.assertEqual(self.run_aio(*args, "sh", "-c",
                                     'touch "$MOCK/duplicate"').returncode, 0)
        self.assertFalse((self.root / "duplicate").exists())
        self.assert_rail("USB", "hi")
        time.sleep(2.2)
        self.assertEqual(self.run_aio("--reap").returncode, 0)
        self.assert_rail("USB", "lo")

    def test_alternate_function_high_is_not_enabled(self):
        (self.root / "USB").write_text("hi")
        (self.root / "USB.mode").write_text("a0")
        self.assertEqual(self.run_aio("USB", "--", "true").returncode, 0)
        self.assertEqual((self.root / "log").read_text().splitlines(), ["USB on", "USB off"])
        (self.root / "USB").write_text("hi")
        (self.root / "USB.mode").write_text("a0")
        (self.root / "silent-USB-on").touch()
        result = self.run_aio("USB", "--", "sh", "-c", 'touch "$MOCK/ran"')
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.root / "ran").exists())
        self.assert_rail("USB", "lo")

    def test_hung_read_releases_lock(self):
        (self.root / "hang-read").touch()
        result = self.run_aio("USB", "--", "true")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"hardware command timed out", result.stderr)
        (self.root / "hang-read").unlink()
        self.assertEqual(self.run_aio("USB", "--", "true").returncode, 0)
        self.assert_rail("USB", "lo")

    def test_hung_switch_kills_descendants(self):
        (self.root / "hang-USB-on").touch()
        result = self.run_aio("USB", "--", "sh", "-c", 'touch "$MOCK/ran"')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"hardware command timed out", result.stderr)
        self.assertFalse((self.root / "ran").exists())
        time.sleep(1.5)
        self.assertFalse((self.root / "late-toggle").exists())
        self.assert_rail("USB", "lo")
        (self.root / "hang-USB-on").unlink()
        self.assertEqual(self.run_aio("USB", "--", "true").returncode, 0)

    def test_corrupt_lease_fails_closed(self):
        bad = self.state / "broken.lease"
        (self.state / "USB.restore").write_text('{"restore":"off"}')
        (self.root / "USB").write_text("hi")
        for content in ("{", "[]", '{"owner":1,"owner_start":0,"rails":["BAD"]}'):
            bad.write_text(content)
            result = self.run_aio("--reap")
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(b"broken.lease", result.stderr)
            self.assertIn(b"preserving hardware state", result.stderr)
            self.assert_rail("USB", "hi")
            self.assertTrue(bad.exists())
        bad.unlink()
        self.assertEqual(self.run_aio("--reap").returncode, 0)
        self.assert_rail("USB", "lo")

    def test_inspection_is_read_only(self):
        result = self.run_aio("--inspect")
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout)
        self.assertEqual(data["ownership"], "not_initialized")
        self.assertEqual(data["rails"]["USB"]["status"], "off")
        self.assertFalse(list(self.state.iterdir()))
        self.assertFalse((self.root / "log").exists())
        self.assertEqual(self.run_aio("USB", "--", "true").returncode, 0)
        stale = self.state / "stale.lease"
        stale.write_text('{"owner":0,"owner_start":0,"rails":["USB"]}')
        result = self.run_aio("--inspect")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)["rails"]["USB"]["holders"], 0)
        self.assertTrue(stale.exists())

    def test_read_failure_and_status(self):
        (self.root / "fail-read").touch()
        self.assertNotEqual(self.run_aio("USB", "--", "true").returncode, 0)
        self.assertFalse((self.root / "log").exists())
        (self.root / "fail-read").unlink()
        self.assertEqual(self.run_aio("USB", "--", "sh", "-c", "exit 7").returncode, 7)


if __name__ == "__main__":
    unittest.main()
