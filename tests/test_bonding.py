import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "automation/bonding"))
import unittest
from unittest.mock import patch
import oxygen_bond as b

def vmx():
    lines = []
    for n in range(3):
        lines.extend([f'ethernet{n}.present = "TRUE"', f'ethernet{n}.connectionType = "'+("nat" if n==0 else "custom")+'"',
                      f'ethernet{n}.generatedAddress = "00:0c:29:11:22:0{n}"'])
        if n: lines.append(f'ethernet{n}.vnet = "VMnet2"')
    return "\n".join(lines)

class Test(unittest.TestCase):
    def test_mac_order(self):
        self.assertEqual(b.parse_vmx(vmx()), ["00:0c:29:11:22:00","00:0c:29:11:22:01","00:0c:29:11:22:02"])
    def test_wrong_net(self):
        with self.assertRaises(RuntimeError): b.parse_vmx(vmx().replace("VMnet2","VMnet1"))
    def test_duplicate(self):
        with self.assertRaises(RuntimeError): b.parse_vmx(vmx().replace("22:02","22:01"))
    def test_pending_mac(self):
        s=vmx().replace('ethernet2.generatedAddress = "00:0c:29:11:22:02"',"")
        self.assertIsNone(b.parse_vmx(s, False)[2])
        with self.assertRaises(RuntimeError): b.parse_vmx(s)
    def test_ip_guard(self):
        self.assertTrue(b.valid_ip("192.168.119.101"))
        for ip in ["192.168.10.11","192.168.119.1","192.168.119.2","192.168.119.255","x"]:
            self.assertFalse(b.valid_ip(ip))
    def test_ssh_scope(self):
        with patch("oxygen_bond.subprocess.run") as r:
            b.guest(2,"192.168.119.102",b.parse_vmx(vmx()),"configure","user")
            cmd=r.call_args.args[0]
            self.assertIn("user@192.168.119.102",cmd)
            self.assertIn("192.168.10.12",cmd[-1])
            self.assertNotIn("StrictHostKeyChecking=no",cmd)
            self.assertTrue(r.call_args.kwargs["check"])
if __name__ == "__main__":
    unittest.main()
