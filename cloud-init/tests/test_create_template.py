#!/usr/bin/env python3
"""Testa o script sem executar comandos ou criar VMs no Proxmox."""

import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "create-template.sh"
MOCK = r'''#!/usr/bin/env python3
import hashlib
import json
import os
from pathlib import Path
import sys

name = Path(sys.argv[0]).name
args = sys.argv[1:]
with open(os.environ["MOCK_LOG"], "a") as log:
    log.write(json.dumps([name, *args]) + "\n")

if name == "pvesh" and os.environ.get("FAIL_ID"):
    print("ID indisponível", file=sys.stderr)
    sys.exit(1)
if name == "wget":
    output = Path(args[args.index("-O") + 1])
    url = args[-1]
    if os.environ.get("FAIL_DOWNLOAD"):
        output.write_bytes(b"parcial")
        sys.exit(1)
    if url.endswith("/SHA256SUMS"):
        version = url.split("/")[-3]
        checksum = hashlib.sha256(b"imagem de teste").hexdigest()
        if os.environ.get("BAD_CHECKSUM"):
            checksum = "0" * 64
        output.write_text(f"{checksum} *ubuntu-{version}-server-cloudimg-amd64.img\n")
    else:
        output.write_bytes(b"imagem de teste")
if name == "pveum" and args[:2] == ["role", "list"]:
    print('[{"roleid":"TemplateCloneRole"}]')
'''


class TemplateTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.work = self.root / "tmp"
        self.work.mkdir()
        self.log = self.root / "commands.jsonl"
        for name in ("pvesh", "qm", "pveum", "wget"):
            path = self.bin / name
            path.write_text(MOCK)
            path.chmod(0o755)
        self.env = os.environ.copy()
        self.env.update(PATH=f"{self.bin}:{self.env['PATH']}", TMPDIR=str(self.work), MOCK_LOG=str(self.log))

    def run_script(self, *args, **env):
        return subprocess.run(
            ["bash", str(SCRIPT), *args],
            env={**self.env, **env}, text=True, capture_output=True, check=False,
        )

    def calls(self, command):
        if not self.log.exists():
            return []
        return [entry for line in self.log.read_text().splitlines()
                if (entry := json.loads(line))[0] == command]

    def test_default_and_legacy_arguments(self):
        result = self.run_script("9010", "ubuntu-custom", "storage-x", "vmbr1")
        self.assertEqual(result.returncode, 0, result.stderr)
        create = self.calls("qm")[0]
        self.assertIn("9010", create)
        self.assertIn("ubuntu-custom", create)
        self.assertIn("virtio,bridge=vmbr1", create)
        self.assertIn("cloud-template,ubuntu-2404", create)
        self.assertTrue(any("storage-x:cloudinit" in call for call in self.calls("qm")))
        self.assertIn("/24.04/release/ubuntu-24.04-server-cloudimg-amd64.img", self.calls("wget")[0][-1])
        self.assertEqual(list(self.work.iterdir()), [])

    def test_2604_with_explicit_id(self):
        result = self.run_script("--ubuntu", "26.04", "--id", "9002")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls("pvesh")[0][-1], "9002")
        create = self.calls("qm")[0]
        self.assertIn("ubuntu-2604-cloud", create)
        self.assertIn("cloud-template,ubuntu-2604", create)
        self.assertIn("/26.04/release/ubuntu-26.04-server-cloudimg-amd64.img", self.calls("wget")[0][-1])
        self.assertEqual(list(self.work.iterdir()), [])

    def test_default_ids_and_names(self):
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("9000", self.calls("qm")[0])
        self.assertIn("ubuntu-2404-cloud", self.calls("qm")[0])

    def test_2604_default_id(self):
        result = self.run_script("--ubuntu", "26.04")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls("pvesh")[0][-1], "9001")

    def test_invalid_args_do_not_call_proxmox(self):
        for args in (("--ubuntu", "25.04"), ("--ubuntu",), ("--id", "99"),
                     ("--id", "9001", "9002"), ("--bad",), ("1", "2", "3", "4", "5")):
            with self.subTest(args=args):
                self.assertNotEqual(self.run_script(*args).returncode, 0)
                self.assertEqual(self.calls("qm"), [])
                self.assertEqual(self.calls("pvesh"), [])

    def test_unavailable_id_stops_before_download(self):
        self.assertNotEqual(self.run_script(FAIL_ID="1").returncode, 0)
        self.assertEqual(self.calls("wget"), [])
        self.assertEqual(self.calls("qm"), [])

    def test_checksum_failure_stops_before_creation(self):
        result = self.run_script(BAD_CHECKSUM="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.calls("qm"), [])
        self.assertEqual(list(self.work.iterdir()), [])

    def test_interrupted_download_cleans_up(self):
        result = self.run_script(FAIL_DOWNLOAD="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.calls("qm"), [])
        self.assertEqual(list(self.work.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
