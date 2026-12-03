#!/usr/bin/env python3
"""Build portable Model Ticker bundles from the official Electron distributions."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tarfile
import zipfile

SOURCE = Path(__file__).resolve().parent
ROOT = SOURCE.parent
PACKAGE = json.loads((SOURCE / "package.json").read_text())
ELECTRON = PACKAGE["devDependencies"]["electron"]
RELEASE = f"https://github.com/electron/electron/releases/download/v{ELECTRON}"
CACHE = ROOT / ".build/electron"
OUTPUT = ROOT / "dist/desktop"
TARGETS = ("win32-x64", "linux-x64", "darwin-arm64")
STEMS = {
    "win32-x64": "Model-Ticker-Windows-x64",
    "linux-x64": "Model-Ticker-Linux-x64",
    "darwin-arm64": "Model-Ticker-macOS-arm64",
}


def run(*command):
    subprocess.run(command, check=True)


def download(url, destination):
    if destination.is_file():
        return
    temporary = destination.with_suffix(destination.suffix + ".download")
    run("curl", "-fLsS", "--retry", "2", "--max-time", "240", url, "-o", str(temporary))
    temporary.replace(destination)


def verified_runtime(target, checksums):
    name = f"electron-v{ELECTRON}-{target}.zip"
    archive = CACHE / name
    download(f"{RELEASE}/{name}", archive)
    with archive.open("rb") as handle:
        actual = hashlib.file_digest(handle, "sha256").hexdigest()
    if actual != checksums[name]:
        raise RuntimeError(f"Electron checksum does not match for {archive}")
    return archive


def install_source(destination):
    destination.mkdir(parents=True)
    for name in ("main.mjs", "preload.cjs", "store.mjs"):
        shutil.copy2(SOURCE / name, destination / name)
    shutil.copytree(SOURCE / "ui", destination / "ui")
    metadata = {k: v for k, v in PACKAGE.items() if k not in {"scripts", "devDependencies"}}
    (destination / "package.json").write_text(json.dumps(metadata, indent=2) + "\n")


def mac_bundle(extracted, artifact):
    app = extracted / "Electron.app"
    resources = app / "Contents/Resources"
    install_source(resources / "app")
    plist = app / "Contents/Info.plist"
    settings = plistlib.loads(plist.read_bytes())
    settings.update(
        CFBundleIdentifier="local.model-ticker.desktop",
        CFBundleDisplayName="Model Ticker",
        CFBundleName="Model Ticker",
        CFBundleVersion=PACKAGE["version"],
        CFBundleShortVersionString=PACKAGE["version"],
        CFBundleIconFile="ModelTicker.icns",
    )
    plist.write_bytes(plistlib.dumps(settings))
    iconset = extracted / "ModelTicker.iconset"
    iconset.mkdir()
    for size in (16, 32, 128, 256, 512):
        for scale, suffix in ((1, ""), (2, "@2x")):
            image = iconset / f"icon_{size}x{size}{suffix}.png"
            dimension = str(size * scale)
            subprocess.run(
                ["sips", "-z", dimension, dimension, str(SOURCE / "ui/icon.png"), "--out", str(image)],
                check=True, stdout=subprocess.DEVNULL,
            )
    run("iconutil", "-c", "icns", str(iconset), "-o", str(resources / "ModelTicker.icns"))
    renamed = OUTPUT / "Model Ticker Desktop.app"
    if renamed.exists():
        shutil.rmtree(renamed)
    app.rename(renamed)
    run("codesign", "--force", "--deep", "--sign", "-", str(renamed))
    run("codesign", "--verify", "--deep", "--strict", str(renamed))
    run("ditto", "-c", "-k", "--keepParent", str(renamed), str(artifact))


def build(target, checksums):
    archive = verified_runtime(target, checksums)
    stem = STEMS[target]
    work = CACHE / ("stage-" + target)
    if work.exists():
        shutil.rmtree(work)
    work.mkdir()
    run("unzip", "-oq", str(archive), "-d", str(work))
    extension = ".tar.gz" if target == "linux-x64" else ".zip"
    artifact = OUTPUT / (stem + extension)
    artifact.unlink(missing_ok=True)
    if target == "darwin-arm64":
        mac_bundle(work, artifact)
    else:
        install_source(work / "resources/app")
        binary, launch = ("electron.exe", "Model Ticker.exe") if target == "win32-x64" else ("electron", "model-ticker")
        (work / binary).rename(work / launch)
        if target == "win32-x64":
            with zipfile.ZipFile(artifact, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=4) as bundle:
                for file in sorted(work.rglob("*")):
                    if file.is_file():
                        bundle.write(file, Path(stem) / file.relative_to(work))
        else:
            with tarfile.open(artifact, "w:gz", compresslevel=4) as bundle:
                bundle.add(work, arcname=stem)
    print(artifact, flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("targets", nargs="*", metavar="TARGET", help="one or more of " + ", ".join(TARGETS))
    targets = parser.parse_args().targets or TARGETS
    if any(target not in TARGETS for target in targets):
        parser.error("Unknown target. Choose from " + ", ".join(TARGETS))
    targets = tuple(dict.fromkeys(targets))
    if "darwin-arm64" in targets and sys.platform != "darwin":
        parser.error("The macOS bundle must be built on macOS.")
    CACHE.mkdir(parents=True, exist_ok=True)
    OUTPUT.mkdir(parents=True, exist_ok=True)
    sums_file = CACHE / f"SHASUMS256-{ELECTRON}.txt"
    download(RELEASE + "/SHASUMS256.txt", sums_file)
    checksums = {name.lstrip("*"): digest for digest, name in
                 (line.split(maxsplit=1) for line in sums_file.read_text().splitlines() if line)}
    with ThreadPoolExecutor() as pool:
        tuple(pool.map(lambda target: build(target, checksums), targets))


if __name__ == "__main__":
    main()
