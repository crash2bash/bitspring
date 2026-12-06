#!/bin/bash
set -euo pipefail
stage=$(cd "$(dirname "$0")" && pwd)
repo=$1
bridge_app="$stage/bridge/developer-id/BitSpring.app"
swift_app="$stage/native/export-final/BitSpring.app"
mkdir -p "$stage/final"/{bridge,swift}
for artifact in "$bridge_app" "$swift_app"; do
  xcrun stapler validate "$artifact"
  codesign --verify --strict --deep --all-architectures "$artifact"
  /usr/sbin/spctl --assess --type execute --verbose=2 "$artifact"
done
bridge="$stage/final/bridge"
swift="$stage/final/swift"
COPYFILE_DISABLE=1 /usr/bin/tar -czf "$bridge/BitSpring-mac.app.tar.gz" -C "$stage/bridge/developer-id" BitSpring.app
COPYFILE_DISABLE=1 /usr/bin/tar -czf "$swift/BitSpring-mac-swift.app.tar.gz" -C "$stage/native/export-final" BitSpring.app
python3 - "$bridge/BitSpring-mac.app.tar.gz" "$swift/BitSpring-mac-swift.app.tar.gz" <<'PYARCHIVE'
from pathlib import Path
from tempfile import TemporaryDirectory
import subprocess,sys
for archive in sys.argv[1:]:
    with TemporaryDirectory(prefix='bitspring-ticket-check.') as target:
        subprocess.run(['/usr/bin/tar','-xzf',archive,'-C',target],check=True)
        contents=Path(target)/'BitSpring.app'
        subprocess.run(['xcrun','stapler','validate',str(contents)],check=True)
        subprocess.run(['/usr/sbin/spctl','--assess','--type','execute','--verbose=2',str(contents)],check=True)
PYARCHIVE
python3 "$stage/sign-tauri-package.py" "$stage" "$repo" "$bridge/BitSpring-mac.app.tar.gz" 0.27.2
python3 "$stage/sign-tauri-package.py" "$stage" "$repo" "$swift/BitSpring-mac-swift.app.tar.gz" 0.27.3
node "$repo/apps/desktop/scripts/updater-manifest.mjs" --version 0.27.3 --mac-swift-sig "$swift/BitSpring-mac-swift.app.tar.gz.sig" > "$swift/darwin-swift.json"
# Start from the live appcast so the versions already in it stay, and name the output: without
# -o generate_appcast writes its own default file name, and the check below reads sparkle.xml.
# (On 2026-12-04 this step produced no sparkle.xml, and an appcast signed for the archive from
# before notarisation nearly went out.)
# A failed fetch stops the run: an appcast built without it would drop the published versions.
curl -fsS https://bitspring.app/updates/sparkle.xml -o "$swift/sparkle.xml"
# --maximum-versions 0: keep every published version (Sparkle keeps 3 per branch by default).
"$stage/native/sparkle-tools/bin/generate_appcast" --account bitspring-macos-website --maximum-deltas 0 --maximum-versions 0 \
  --download-url-prefix https://github.com/crash2bash/bitspring/releases/download/v0.27.3/ --link https://bitspring.app/ \
  -o "$swift/sparkle.xml" "$swift"
python3 - "$stage" <<'PY'
from pathlib import Path
import hashlib,json,subprocess,sys,xml.etree.ElementTree as ET
stage=Path(sys.argv[1]); destination=stage/'final'; bridge=destination/'bridge'; swift=destination/'swift'
archive='BitSpring-mac.app.tar.gz'
signature=(bridge/(archive+'.sig')).read_text().strip()
entry={'signature':signature,'url':'https://github.com/crash2bash/bitspring/releases/download/v0.27.2/'+archive,'changed_in':'0.27.2'}
(bridge/'darwin.json').write_text(json.dumps({'version':'0.27.2','platforms':{name:entry for name in ('darwin','darwin-aarch64','darwin-x86_64')}},indent=2)+'\n')
ns={'sp':'http://www.andymatuschak.org/xml-namespaces/sparkle'}
# The appcast lists newer versions too (it starts from the published one): check this archive's item.
item=next(i for i in ET.parse(swift/'sparkle.xml').findall('./channel/item') if i.findtext('sp:version',namespaces=ns)=='0.27.3')
assert item.findtext('sp:minimumSystemVersion',namespaces=ns)=='14.0'
enclosure=item.find('enclosure')
archive=swift/'BitSpring-mac-swift.app.tar.gz'
assert int(enclosure.attrib['length'])==archive.stat().st_size
assert enclosure.attrib['url']=='https://github.com/crash2bash/bitspring/releases/download/v0.27.3/'+archive.name
signature=enclosure.attrib[f'{{{ns["sp"]}}}edSignature']
subprocess.run(['swift',str(stage/'verify-sparkle.swift'),str(stage/'native/sparkle-public-key'),str(archive),signature],check=True)
output=[]
for artifact in sorted((*bridge.glob('*.tar.gz'), *swift.glob('*.tar.gz'), *bridge.glob('*.json'), *swift.glob('*.json'), *swift.glob('*.xml'))):
    output.append(f'{hashlib.file_digest(artifact.open("rb"),"sha256").hexdigest()}  {artifact.relative_to(destination)}')
(destination/'SHA256SUMS.txt').write_text('\n'.join(output)+'\n')
print('Final packages, separate manifests and SHA-256 checksums ready.')
PY
