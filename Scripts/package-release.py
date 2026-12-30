#!/usr/bin/env python3
"""Prépare l'IPA public à partir d'une app compilée sans signature.

Retire les symboles et les chemins du Mac, ajoute les licences des composants
inclus, puis refuse l'archive si une donnée personnelle ou une signature y reste.
"""
import argparse, hashlib, json, os, plistlib, re, shutil, subprocess, zipfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--derived-data", type=Path, required=True)
parser.add_argument("--output", type=Path, required=True)
args = parser.parse_args()
source = args.derived_data / "Build/Products/Release-iphoneos/CellUseDemo.app"
work = args.output / "Payload"
app = work / "CellUseDemo.app"
shutil.rmtree(work, ignore_errors=True)
shutil.copytree(source, app, symlinks=True)

old = str(root).encode()
new = b"/skydive".ljust(len(old), b"/")
binaries = [app / "CellUseDemo", app / "PlugIns/SkydiveActivity.appex/SkydiveActivity"]
for binary in binaries:
    subprocess.run(["xcrun", "strip", "-S", "-x", str(binary)], check=True)
    # Même longueur : seuls les chemins affichés dans les messages d'erreur changent.
    binary.write_bytes(binary.read_bytes().replace(old, new))

def notices(name, folder):
    found = sorted(p for p in Path(folder).iterdir()
                   if p.is_file() and re.match(r"(licen[sc]e|copying|notice|unlicense)", p.name, re.I))
    return "".join(f"\n===== {name} · {p.name} =====\n\n{p.read_text(errors='replace').strip()}\n" for p in found)

swift = ""
for folder in sorted((args.derived_data / "SourcePackages/checkouts").iterdir()):
    swift += notices(folder.name, folder)
swift += notices("WebRTC.xcframework", args.derived_data / "SourcePackages/artifacts/webrtc/WebRTC/WebRTC.xcframework")
(app / "Licenses/Swift-packages.txt").write_text(swift.lstrip())
meta = json.loads(subprocess.check_output(["cargo", "metadata", "--format-version", "1", "--locked",
    "--filter-platform", "aarch64-apple-ios", "--manifest-path", str(root / ".build/glide-pairing/Rust/Cargo.toml")]))
rust = ""
for package in sorted(meta["packages"], key=lambda p: p["name"]):
    text = notices(f"{package['name']} {package['version']}", Path(package["manifest_path"]).parent)
    rust += text or f"\n===== {package['name']} {package['version']} · {package['license']} · {package['repository']} =====\n"
(app / "Licenses/Rust-crates.txt").write_text(rust.lstrip())

private = re.compile(rb"/Users/|PRIVATE KEY-----\n|@gmail\.com|" + re.escape(os.environ.get("USER", "-").encode()))
local = root / "Config/Local.xcconfig"
values = [v.strip().encode() for v in re.findall(r"^PROBE_\w+\s*=\s*(\S+)", local.read_text(), re.M)] if local.exists() else []
for path in app.rglob("*"):
    if not path.is_file():
        continue
    data = path.read_bytes()
    if "_CodeSignature" in path.parts or path.name == "embedded.mobileprovision":
        raise SystemExit(f"Fichier de signature présent : {path.name}")
    if "Licenses" not in path.parts and private.search(data) or any(v in data for v in values):
        raise SystemExit(f"Donnée personnelle dans {path.relative_to(app)}")

info = plistlib.loads((app / "Info.plist").read_bytes())
ipa = args.output / "Skydive-unsigned.ipa"
with zipfile.ZipFile(ipa, "w", compression=zipfile.ZIP_DEFLATED) as archive:
    for path in sorted(app.rglob("*")):
        if path.is_file():
            archive.write(path, "Payload/CellUseDemo.app/" + path.relative_to(app).as_posix())
digest = hashlib.sha256(ipa.read_bytes()).hexdigest()
(args.output / "SHA256SUMS").write_text(f"{digest}  {ipa.name}\n")
print(info["CFBundleIdentifier"], info["CFBundleShortVersionString"], ipa.stat().st_size, digest)
