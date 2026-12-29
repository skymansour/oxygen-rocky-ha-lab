import json
import sys
import unittest
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "automation" / "bonding"))
sys.path.insert(0, str(ROOT / "automation" / "ha"))
import oxygen_bond as bond
from auth_once import AuthOnce

class TestPublicConfig(unittest.TestCase):
    def test_example_inventory(self):
        bond.load_config(ROOT / "config" / "vmware.example.json")
        self.assertEqual(set(bond.VMS), {1,2,3,4})
        self.assertEqual(len(set(bond.VMS.values())), 4)

    def test_reject_duplicate_vm(self):
        config = json.loads((ROOT / "config/vmware.example.json").read_text())
        config["vms"]["2"] = config["vms"]["1"]
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "bad.json"
            p.write_text(json.dumps(config))
            with self.assertRaises(ValueError):
                bond.load_config(p)

    def test_alert_provisioning(self):
        cfg = json.loads((ROOT / "config/grafana-alerts.json").read_text())
        group, = cfg["groups"]
        self.assertEqual(group["interval"], "10s")
        rules = group["rules"]
        self.assertEqual(len(rules), 7)
        self.assertEqual(len({r["uid"] for r in rules}), 7)
        for r in rules:
            self.assertEqual(r["for"], "30s")
            self.assertEqual(r["condition"], "B")
            self.assertEqual(r["data"][0]["datasourceUid"], "oxygen-prom")
            self.assertFalse(r["isPaused"])

    def test_password_input_validation(self):
        for invalid in ("", "abc\n123", "abc\0", "a"*1025):
            with self.assertRaises(RuntimeError):
                AuthOnce(invalid)
        auth = AuthOnce("unit-test-only")
        with auth:
            self.assertTrue(auth.helper.exists())
        self.assertFalse(any(auth.secret))

if __name__ == "__main__":
    unittest.main()
