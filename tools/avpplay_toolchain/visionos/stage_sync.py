#!/usr/bin/env python3
"""Put the Vice City game data into the app's data container on the Vision Pro, the way AVP Play asks a toolchain to.

    stage_sync.py --phase all --device <udid> --dry-run    build the mirror, say what it holds
    stage_sync.py --phase all --device <udid>              build the mirror and copy it

AVP Play (Installer.swift, the tree sync) runs the dry run first, lists the mirror to know how much belongs on the
headset, then runs the copy, up to six times when the connection drops. Environment:

    KLEPTON_TARGET      revc
    KLEPTON_BUNDLE_ID   the app's bundle id (default: targets.py's `bundle`)
    KL_LX_GAME          the player's Vice City folder: the Steam depot 12110/12111 as it comes, or any classic PC
                        installation (read only)
    KL_LX_MIRROR        where the mirror goes: a directory of its own, emptied and filled here
                        (default visionos/build/lxstage/<target>/lx)
    AVPPLAY_REVC_STATE  run.sh's work folder (default ~/.avpplay/revc); the engine's add-on files are read from
                        <work>/Source/reVC/gamefiles

The mirror is exactly what the app's own installer (AvpViceCity/GameFiles.swift, GameInstaller) would put into
Documents/Game from a ZIP of the same folder: the data folders reVC opens (GameFiles.requiredFolders and
optionalFolders; not movies/, which visionOS does not play, nor the Windows programs and Steam files beside them),
the optional gamecontrollerdb.txt, minus the ignored names; then the reVC add-on files laid over them, replacing an
original of the same name in any case. The originals are hard links (no space, no copying); the add-ons are copies.

`devicectl device copy to` skips files that are already there unchanged, so an interrupted run is resumed by
running it again. Nothing on the headset is deleted: a Documents/Game from an earlier ZIP install keeps its extra
files, which the game does not read. The app sees the data at its next start (GameFiles.isInstalled).

Runs with the Python that comes with Xcode (3.9).
"""
import argparse
import os
import pathlib
import shutil
import subprocess
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import targets as targets_mod       # noqa: E402

# GameFiles.swift, kept in step by hand (the app is the reference).
REQUIRED_FOLDERS = ["anim", "audio", "data", "models", "text", "txd"]
OPTIONAL_FOLDERS = ["mp3", "skins", "neo"]
OPTIONAL_ROOT_FILES = ["gamecontrollerdb.txt"]
IGNORED_NAMES = {"sound.cache", ".ds_store", "thumbs.db", "desktop.ini"}
REQUIRED_FILES = ["models/gta3.img", "models/gta3.dir", "data/main.scm", "text/american.gxt", "audio/sfx.raw"]


class Missing(Exception):
    pass


def work_root():
    return pathlib.Path(os.environ.get("AVPPLAY_REVC_STATE") or pathlib.Path.home() / ".avpplay" / "revc")


def find_ci(root, rel):
    """A relative path below root, matched case-insensitively per component (as reVC opens files), or None."""
    cur = root
    for comp in rel.split("/"):
        try:
            names = os.listdir(cur)
        except OSError:
            return None
        hit = next((n for n in names if n.lower() == comp.lower()), None)
        if hit is None:
            return None
        cur = cur / hit
    return cur


def link(src, dst):
    dst.parent.mkdir(parents=True, exist_ok=True)
    try:
        os.link(src, dst)
    except OSError:
        shutil.copyfile(src, dst)


def build_mirror(game, mirror, addons):
    """{relative path: size} of what was put into the mirror."""
    if find_ci(game, "models/gta3.img") is None:
        if find_ci(game, "Gameface") is not None:
            raise Missing("KL_LX_GAME holds GTA Vice City - The Definitive Edition; only the classic PC version works")
        raise Missing("KL_LX_GAME does not point at a Vice City folder (no models/gta3.img in '%s')" % game)
    missing = [r for r in REQUIRED_FILES if find_ci(game, r) is None]
    if missing:
        raise Missing("the Vice City folder is incomplete, missing: %s" % ", ".join(missing))
    if not addons.is_dir():
        raise Missing("the engine's add-on files are not at %s - run run.sh device first" % addons)
    shutil.rmtree(mirror, ignore_errors=True)
    mirror.mkdir(parents=True)
    for top in sorted(os.listdir(game)):
        src = game / top
        low = top.lower()
        if src.is_dir() and low in REQUIRED_FOLDERS + OPTIONAL_FOLDERS:
            for d, dirs, files in os.walk(src):
                dirs.sort()
                for f in sorted(files):
                    if f.lower() in IGNORED_NAMES or f.startswith("._"):
                        continue
                    p = pathlib.Path(d) / f
                    link(p, mirror / p.relative_to(game))
        elif src.is_file() and low in OPTIONAL_ROOT_FILES:
            link(src, mirror / top)
    n = 0
    for d, dirs, files in os.walk(addons):
        dirs.sort()
        for f in sorted(files):
            if f.lower() in IGNORED_NAMES or f.startswith("._"):
                continue
            src = pathlib.Path(d) / f
            rel = src.relative_to(addons).as_posix()
            dst = find_ci(mirror, rel) or mirror / rel
            if dst.exists():
                dst.unlink()              # a link to the player's original: replace the link, never the file
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(src, dst)
            n += 1
    sizes = {}
    for d, _, files in os.walk(mirror):
        for f in files:
            p = pathlib.Path(d) / f
            sizes[p.relative_to(mirror).as_posix()] = p.stat().st_size
    return sizes, n


def copy(device, bundle, source, destination):
    return subprocess.run(["xcrun", "devicectl", "device", "copy", "to", "--device", device,
                           "--domain-type", "appDataContainer", "--domain-identifier", bundle,
                           "--source", str(source), "--destination", destination]).returncode


def parts_of(mirror):
    """What goes in one devicectl call each: the loose files first, then each folder (the largest, audio, is about
    0.8 GB), so that an interrupted run has finished whole parts."""
    files = sorted(p.name for p in mirror.iterdir() if p.is_file())
    return files + sorted(p.name for p in mirror.iterdir() if p.is_dir())


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--phase", choices=("base", "start", "all"), default="all")
    ap.add_argument("--device")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    try:
        row = targets_mod.resolve(os.environ.get("KLEPTON_TARGET") or "revc")
    except KeyError as e:
        print("!! this toolchain has no target %s" % e, file=sys.stderr)
        return 1
    bundle = os.environ.get("KLEPTON_BUNDLE_ID") or row["bundle"]
    dest = row["devicetree"]
    game = pathlib.Path(os.environ.get("KL_LX_GAME") or "")
    mirror = HERE / "build" / "lxstage" / row["name"] / "lx"
    if os.environ.get("KL_LX_MIRROR"):
        mirror = pathlib.Path(os.environ["KL_LX_MIRROR"])
    addons = work_root() / "Source" / "reVC" / "gamefiles"

    try:
        sizes, n_addons = build_mirror(game, mirror, addons)
    except Missing as e:
        print("!! %s" % e, file=sys.stderr)
        return 1
    print("[stage] %d files (%d of them reVC add-ons), %.2f GB -> %s" % (len(sizes), n_addons, sum(sizes.values()) / 1e9, dest))
    if args.dry_run:
        print("[stage] dry run - the mirror is at %s" % mirror)
        return 0

    device = args.device or os.environ.get("KLEPTON_DEVICE")
    if not device:
        print("!! no physical Vision Pro - pass --device", file=sys.stderr)
        return 1
    t0 = time.time()
    for part in parts_of(mirror):
        print("[stage] -> %s/%s" % (dest, part), flush=True)
        if copy(device, bundle, mirror / part, "%s/%s" % (dest, part)) != 0:
            print("!! staging %s failed - run this again to resume" % part, file=sys.stderr)
            return 1
    print("[stage] done in %.0f s" % (time.time() - t0))
    return 0


if __name__ == "__main__":
    sys.exit(main())
