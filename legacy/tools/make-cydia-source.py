#!/usr/bin/env python3
"""Makes the files that turn a GitHub release into a Cydia source.

    legacy/tools/make-cydia-source.py legacy/packages/local.ipadjailbreak.printdeck_0.3.0_iphoneos-arm.deb -o out/

writes Packages, Packages.gz, Packages.bz2, Release and CydiaIcon.png into out/. Attach them to the release next to the
.deb. Cydia then reads the source at

    https://github.com/jeparks808/PrintDeck/releases/latest/download/

which GitHub always points at the newest release's files, so iPads that added it see each new version as an update.
It's a "flat" source (Cydia adds it as `deb <url> ./`), and each package's Filename is just the .deb's name, which
sits next to Packages in the release. Needs dpkg-deb (Theos needs it too).
"""
import argparse
import bz2
import gzip
import hashlib
import os
import shutil
import subprocess
import sys
from email.utils import formatdate

HERE = os.path.dirname(os.path.abspath(__file__))
ICON = os.path.join(HERE, "..", "Resources", "Icon@2x.png")


def control(deb):
    """The package's control fields, in order, as one string (without a trailing blank line)."""
    out = subprocess.run(["dpkg-deb", "-f", deb], check=True, capture_output=True, text=True).stdout
    return out.rstrip("\n")


def digests(data):
    return {"MD5sum": hashlib.md5(data).hexdigest(), "SHA1": hashlib.sha1(data).hexdigest(),
            "SHA256": hashlib.sha256(data).hexdigest()}


def main():
    p = argparse.ArgumentParser(description="Make a Cydia source's index files for GitHub release assets.")
    p.add_argument("debs", nargs="+", help="the .deb files the release carries")
    p.add_argument("-o", "--out", required=True, help="folder to write the index files to")
    a = p.parse_args()
    os.makedirs(a.out, exist_ok=True)

    entries = []
    for deb in a.debs:
        data = open(deb, "rb").read()
        d = digests(data)
        fields = [control(deb), f"Filename: ./{os.path.basename(deb)}", f"Size: {len(data)}",
                  f"MD5sum: {d['MD5sum']}", f"SHA1: {d['SHA1']}", f"SHA256: {d['SHA256']}"]
        entries.append("\n".join(fields) + "\n")
    packages = "\n".join(entries).encode()

    files = {"Packages": packages, "Packages.gz": gzip.compress(packages, mtime=0),
             "Packages.bz2": bz2.compress(packages)}
    for name, data in files.items():
        with open(os.path.join(a.out, name), "wb") as f:
            f.write(data)

    release = ["Origin: PrintDeck", "Label: PrintDeck", "Suite: stable", "Codename: stable",
               "Architectures: iphoneos-arm", "Components: main",
               "Description: PrintDeck for the iPad 1: an Elegoo Centauri Carbon panel, slicer and 3D modeller",
               f"Date: {formatdate(usegmt=True)}"]
    for key, label in (("MD5sum", "MD5Sum"), ("SHA1", "SHA1"), ("SHA256", "SHA256")):
        release.append(f"{label}:")
        for name, data in files.items():
            release.append(f" {digests(data)[key]} {len(data):>16} {name}")
    with open(os.path.join(a.out, "Release"), "w") as f:
        f.write("\n".join(release) + "\n")

    # The picture Cydia shows next to the source's name.
    if os.path.exists(ICON):
        shutil.copyfile(ICON, os.path.join(a.out, "CydiaIcon.png"))
    print("\n".join(sorted(os.listdir(a.out))))


if __name__ == "__main__":
    sys.exit(main())
