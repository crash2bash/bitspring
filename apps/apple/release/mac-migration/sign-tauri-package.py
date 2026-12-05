from pathlib import Path
import base64
import json
import os
import subprocess
import sys

stage, repo, archive = map(Path, sys.argv[1:4])
version = sys.argv[4]
assert archive.is_file() and archive.parent in (stage / "bridge", stage / "native", stage / "final" / "bridge", stage / "final" / "swift")
key = Path.home() / ".tauri/hifi-updater.key"
config = json.loads((repo / "apps/desktop/src-tauri/tauri.conf.json").read_text())
public_key = config["plugins"]["updater"]["pubkey"]
pub = stage / "update-key.pub"
pub.write_bytes(base64.b64decode(public_key, validate=True))
assert key.with_suffix(".key.pub").read_text().strip() in (public_key, pub.read_text().strip())
secret = subprocess.check_output(["security", "find-generic-password", "-s", "hifi-updater-key", "-w"], text=True).rstrip("\n")
cli = repo / "apps/desktop/node_modules/@tauri-apps/cli/tauri.js"
subprocess.run(["node", str(cli), "signer", "sign", "--private-key-path", str(key), "--app-version", version, str(archive)],
               env={**os.environ, "TAURI_SIGNING_PRIVATE_KEY_PASSWORD": secret}, check=True, stdout=subprocess.DEVNULL)
signature = Path(str(archive) + ".sig")
assert signature.is_file()
decoded = Path(str(archive) + ".minisign")
decoded.write_bytes(base64.b64decode(signature.read_text().strip(), validate=True))
verifier = stage / "signature-verifier/target/debug/verify-bitspring-update"
subprocess.run([str(verifier), str(pub), str(decoded), str(archive), version], check=True)
