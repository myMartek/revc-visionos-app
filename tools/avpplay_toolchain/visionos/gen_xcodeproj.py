#!/usr/bin/env python3
"""Not a project generator: the app's Xcode project is AvpViceCity.xcodeproj at the top of this repository.

AVP Play decides which of its build options a toolchain supports by looking for the option's variable name in this
file (Toolchain.swift, supports...). So this file names exactly the variables run.sh honours, and nothing else:

    KLEPTON_BUNDLE_ID          the app's bundle id
    KLEPTON_APP_VERSION        CFBundleShortVersionString
    KLEPTON_APP_BUILD          CFBundleVersion (AVP Play's stamp: <game build>.<toolchain number>)
    KLEPTON_DISPLAY_OVERRIDE   the app's name on the Home View
    KLEPTON_DISPLAY_SUFFIX     added to the name
    KLEPTON_EVA                "0" for a free Apple team. The app asks for no entitlement a free team cannot have,
                               so run.sh builds the same app either way (a free team's profile lasts seven days).
    KLEPTON_ROOM_GUARD         whether the play area (Measure room, the wall at its edge) is on from the start: 1 or 0 (the
                               app's Info.plist KLRoomGuardDefault; what is chosen in the app wins afterwards)

Deliberately absent, because this app cannot do them (AVP Play then leaves the option out instead of building
something that does not work): Surreal Touch controllers, test switches, MetalFX and the render-scale preset and
the game-language preset (the game's language is chosen in its own menu).
Add a name here only together with the code in run.sh that honours it.
"""
import sys

if __name__ == "__main__":
    print(__doc__, file=sys.stderr)
    sys.exit(2)
