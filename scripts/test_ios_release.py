"""Run with python3 -B scripts/test_ios_release.py. No simulator, credentials or Apple writes."""
import json
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import patch

import ios_verify as verify
import testflight
import testflight_status as asc


def phone(index, model="iPhone-Air", state="Shutdown"):
    return dict(udid=str(index), name=model, deviceTypeIdentifier="type." + model,
                runtime="iOS-27-2", state=state)


class VerificationTests(unittest.TestCase):
    devices = [phone(1), phone(2)]

    def test_ignore_busy_and_non_phone_devices_but_allow_named_duo(self):
        duo = dict(phone(4, "iPhone-Duo"), name="QA")
        devices = {"runtime.iOS-27-2": [phone(1), phone(2, state="Booted"), phone(3, "iPad"), duo],
                   "runtime.iOS-26-5": [phone(5)]}
        self.assertEqual(["1"], [d["udid"] for d in verify.choose_devices(devices, None, True)])
        self.assertEqual("4", verify.choose_devices(devices, "4", True)[0]["udid"])

    def test_no_omissions_or_duplicates(self):
        cases = verify.SMOKE + [verify.PHOTO, "testA", "testB"]
        for count in (1, 2):
            lanes = verify.plan(cases, self.devices[:count], [], None, False)
            self.assertCountEqual([c for lane in lanes for c in lane["executed"]], cases + [verify.UNIT])
            self.assertIn(verify.PHOTO, lanes[0]["executed"])
            self.assertIn(verify.UNIT, lanes[0]["executed"])

    def test_reuse_requires_exact_inputs_and_device_and_never_renews_hits(self):
        lanes = verify.plan(verify.SMOKE, self.devices, [], None, False)
        history = [dict(passed=True, inputs="tree", lanes=lanes)]
        next_run = verify.plan(verify.SMOKE + ["testNew"], self.devices, history, "tree", False)
        self.assertEqual(["testNew"], [c for lane in next_run for c in lane["executed"]])
        self.assertFalse(verify.covered(history, "other", phone(1)))
        self.assertFalse(verify.covered(history, "tree", phone(3)))
        self.assertFalse(verify.covered(history, None, phone(1)))
        second = [dict(passed=True, inputs="tree", lanes=next_run)]
        self.assertNotIn(verify.UNIT, verify.covered(second, "tree", phone(1)))
        self.assertFalse(verify.covered([dict(passed=False, inputs="tree")] + history, "tree", phone(1)))

    def test_purchase_selection_cannot_be_satisfied_by_standard_run(self):
        history = [dict(passed=True, inputs="same", lanes=verify.plan(verify.SMOKE, [phone(1)], [], None, False))]
        lane, = verify.plan(verify.SMOKE, [phone(1)], history, "same", True)
        self.assertCountEqual(lane["executed"], [verify.UNIT, verify.STORE])

    def test_expiry_and_malformed_receipts(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "quick-old.json").write_text(json.dumps({"time": time.time() - 86401}))
            (root / "quick-bad.json").write_text("{")
            self.assertEqual([], list(verify.previous(root)))

    def test_skipped_ui_and_absent_units_fail(self):
        node = {"name": "testOne()", "result": "Skipped", "nodeType": "Test Case"}
        with patch.object(verify, "output", return_value=json.dumps({"testNodes": [node]})):
            for case in ("testOne", verify.UNIT, verify.STORE):
                with self.assertRaises(RuntimeError):
                    verify.test_results(Path("result"), [case])


class ReleaseTests(unittest.TestCase):
    def test_wrong_pin_or_dirty_source_blocks_release(self):
        for commit, status in [("b" * 40, ""), ("a" * 40, " M source")]:
            with patch.object(testflight, "output", side_effect=["a" * 40, status]), self.assertRaises(SystemExit):
                testflight.check_source(commit)

    def test_retry_limit_is_before_transfer(self):
        self.assertTrue(testflight.retryable("error: exportArchive TLS failure"))
        self.assertFalse(testflight.retryable("Provisioning profile mismatch"))
        self.assertFalse(testflight.retryable("Uploading to App Store Connect… TLS failure"))
        self.assertFalse(testflight.retryable("Upload succeeded. TLS failure"))

    def test_team_and_testing_are_both_required(self):
        build = dict(attributes=dict(processingState="PROCESSING"),
                     relationships=dict(buildBetaDetail=dict(data=dict(id="d")), betaGroups=dict(data=[dict(id="g")])))
        detail = dict(type="buildBetaDetails", id="d", attributes=dict(internalBuildState="READY_FOR_BETA_TESTING"))
        group = dict(type="betaGroups", id="g", attributes=dict(name="Team", isInternalGroup=True))
        response = dict(data=[build], included=[detail, group])
        self.assertEqual("PROCESSING", asc.status(response))
        build["attributes"]["processingState"] = "VALID"
        self.assertEqual("READY_FOR_BETA_TESTING", asc.status(response))
        detail["attributes"]["internalBuildState"] = "IN_BETA_TESTING"
        self.assertEqual("TESTING", asc.status(response))
        group["attributes"]["isInternalGroup"] = False
        self.assertEqual("NO_TEAM", asc.status(response))
        self.assertEqual("NOT_VISIBLE", asc.status(dict(data=[])))


if __name__ == "__main__":
    unittest.main()
