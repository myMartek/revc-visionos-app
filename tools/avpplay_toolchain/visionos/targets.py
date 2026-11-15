#!/usr/bin/env python3
"""The target this toolchain builds, in the shape AVP Play reads (it parses TARGETS with `ast`, plain strings only,
and calls `targets.py <target> <key>` for single values).

    targets.py revc kind          revc
    targets.py revc bundle        <user>.dev.klepton.target.revc   (AVP Play's default naming)
    targets.py revc devicetree    Documents/Game

`kind` "revc" tells AVP Play that this is not a Klepton (Android or Linux) target: the game is the reVC engine, built
from source on the Mac into this project's own visionOS app, with the data of the player's own PC copy of
GTA Vice City. Runs with the Python that comes with Xcode (3.9).
"""
import getpass
import re
import sys

TARGETS = {
    "revc": {
        "kind": "revc",
        "display": "Vice City",
        # Where stage_sync.py puts the game data in the app's data container (GameFiles.swift, gameFolder), and where
        # the game keeps what it writes (saves, gta_vc.set, reVC.ini; SaveGameTransfer.swift, userFilesName).
        "devicetree": "Documents/Game",
        "saves": "Documents/GTA Vice City User Files",
    },
}


def bundle_scope(user):
    """The user name as AVP Play puts it in front of a bundle id (BundleNaming.swift, bundleScope)."""
    return re.sub(r"[^A-Za-z0-9-]", "-", user).strip("-").lower()


def bundle_for(target, user=None):
    scope = bundle_scope(user or getpass.getuser())
    return ".".join(p for p in (scope, "dev.klepton.target", target) if p)


def resolve(target):
    if target not in TARGETS:
        raise KeyError(target)
    row = dict(TARGETS[target], name=target)
    row["bundle"] = bundle_for(target)
    return row


def main(argv):
    if len(argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        row = resolve(argv[1])
    except KeyError:
        return 1
    value = row.get(argv[2])
    if not isinstance(value, str) or not value:
        return 1
    print(value)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
