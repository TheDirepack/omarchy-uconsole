#!/usr/bin/env python3
import json
from pathlib import Path
import runpy
import tempfile
import unittest

DOCTOR = runpy.run_path(str(Path(__file__).resolve().parent / "sdr/aio-doctor"))


class Diagnostics(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.calls = []
        self.write("etc/uconsole-compute-module", "cm5")
        self.write("etc/default/gpsd", 'DEVICES="/dev/ttyAMA0"')
        self.write("sys/class/rtc/rtc0/name", "rp1-rtc")
        self.write("sys/class/rtc/rtc2/name", "rtc-pcf85063")
        self.write("sys/bus/usb/devices/1-2/idVendor", "0bda")
        self.write("sys/bus/usb/devices/1-2/idProduct", "2838")
        self.write("dev/ttyAMA0", "")
        self.write("dev/rtc2", "")

    def write(self, name, content):
        p = self.root / name
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(content)

    def run_command(self, argv, timeout=3):
        self.calls.append(argv)
        if argv == ["aio-run", "--inspect"]:
            return 0, json.dumps({"ownership": "known", "rails": {
                "GPS": {"status": "off", "pin": 27, "holders": 0, "restore_pending": False}}}), ""
        if argv[:2] == ["systemctl", "is-active"]:
            return 0, "active", ""
        if argv[0] == "gpspipe":
            return None, '{"class":"TPV","mode":1}\n', "timed out"
        self.fail(f"unexpected command: {argv}")

    def test_default_read_only(self):
        data = DOCTOR["collect"](self.root, self.run_command)
        self.assertEqual(data["module"]["status"], "cm5")
        self.assertEqual(data["gps_serial"]["devices"][0]["path"], str(self.root / "dev/ttyAMA0"))
        self.assertEqual(data["rtc"]["devices"][0]["path"], str(self.root / "dev/rtc2"))
        self.assertEqual(data["rtl_sdr"]["status"], "detected")
        self.assertEqual(data["rails"]["GPS"]["status"], "off")
        self.assertEqual(data["gps_fix"]["status"], "not_sampled")
        self.assertEqual(data["result"]["status"], "ok")
        self.assertFalse(any(x[0] == "gpspipe" for x in self.calls))

    def test_gps_no_fix(self):
        data = DOCTOR["collect"](self.root, self.run_command, gps_sample=True)
        self.assertEqual(data["gps_fix"]["status"], "no_fix")

    def test_unknown_ownership_and_module(self):
        (self.root / "etc/uconsole-compute-module").unlink()
        def broken(argv, timeout=3):
            if argv == ["aio-run", "--inspect"]:
                return 1, "", "permission denied"
            return self.run_command(argv, timeout)
        data = DOCTOR["collect"](self.root, broken)
        self.assertEqual(data["rail_ownership"]["status"], "unknown")
        self.assertEqual(data["result"]["status"], "attention")


if __name__ == "__main__":
    unittest.main()
