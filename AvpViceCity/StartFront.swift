//
//  StartFront.swift
//  AvpViceCity
//
//  The front of the launcher, in the look of the start window of the games AVP Play builds
//  (github.com/myMartek/avp-play): the game's picture over the whole window, its name, Start and
//  Settings. Everything the launcher had before (picture settings, save games, game files) is
//  behind Settings, unchanged.
//
//  The picture is StartHero.png in the app's resources. AVP Play puts it there when it builds the
//  app (tools/avpplay_toolchain/visionos/run.sh copies the player's own Steam library art or a
//  picture they chose); a build from Xcode has none and shows a plain dark backdrop instead.
//

import GameController
import UIKit
import SwiftUI

/// English, and German where the device's first preferred language is German. `VC_LANG=en|de`
/// in the scheme overrides it, so that either language can be looked at on any device.
enum VCText {
    static let german: Bool = {
        if let forced = ProcessInfo.processInfo.environment["VC_LANG"] { return forced.lowercased().hasPrefix("de") }
        return Locale.preferredLanguages.first?.lowercased().hasPrefix("de") ?? false
    }()
}

func vcT(_ en: String, _ de: String) -> String { VCText.german ? de : en }

struct StartFront<RoomStatus: View>: View {
    let gameInstalled: Bool
    let starting: Bool
    let onStart: () -> Void
    let onSettings: () -> Void
    // The play area (Room/, from Klepton): "Measure room" beside Settings, greyed out rather than hidden where it cannot be
    // used; the quick row under Start; what the room check is doing (ContentView.roomStatus).
    var canMeasureRoom = false
    var roomBusy = false
    var onMeasureRoom: () -> Void = {}
    @ViewBuilder var roomStatus: () -> RoomStatus

    @State private var controllerConnected = !GCController.controllers().isEmpty

    static var productTitle: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? "reVC"
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if let hero = UIImage(named: "StartHero") {
                Image(uiImage: hero)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .overlay(LinearGradient(colors: [.clear, .black.opacity(0.8)],
                                            startPoint: .center, endPoint: .bottom))
            } else {
                LinearGradient(colors: [Color(white: 0.18), .black], startPoint: .top, endPoint: .bottom)
            }
            VStack(spacing: 22) {
                Spacer()
                Text(Self.productTitle)
                    .font(.extraLargeTitle.bold())
                    .shadow(radius: 10)
                if !gameInstalled {
                    Label(vcT("The game files are not on this Vision Pro yet.",
                              "Die Spieldateien sind noch nicht auf dieser Vision Pro."),
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .foregroundStyle(.yellow)
                    Text(vcT("Install the game with AVP Play on your Mac, or choose a ZIP of your PC copy under Settings → Game Files.",
                             "Installiere das Spiel mit AVP Play auf deinem Mac, oder wähle unter Einstellungen → Game Files ein ZIP deiner PC-Fassung."))
                        .font(.callout).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                } else if !controllerConnected {
                    Label(vcT("Connect a game controller (Xbox or PlayStation) to play.",
                              "Verbinde einen Controller (Xbox oder PlayStation), um zu spielen."),
                          systemImage: "gamecontroller")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 18) {
                    Button(action: onStart) {
                        Label(starting ? vcT("Starting…", "Startet …") : vcT("Start", "Start"), systemImage: "play.fill")
                            .frame(minWidth: 180)
                            .foregroundStyle(starting || !gameInstalled ? Color.secondary : Color.black)
                    }
                    // White, whatever the picture behind it: the one button that has to be found first.
                    .buttonStyle(.borderedProminent)
                    .tint(.white)
                    .controlSize(.extraLarge)
                    .disabled(starting || !gameInstalled || roomBusy)
                    Button(action: onSettings) {
                        Label(vcT("Settings", "Einstellungen"), systemImage: "gearshape")
                    }
                    .controlSize(.extraLarge)
                    .disabled(starting || roomBusy)
                    // Beside Settings, as a Quest asks for its boundary before a game.
                    Button(action: onMeasureRoom) {
                        Label(vcT("Measure room", "Raum vermessen"), systemImage: "square.dashed")
                    }
                    .controlSize(.extraLarge)
                    .disabled(!canMeasureRoom || starting || roomBusy)
                    if starting { ProgressView() }
                }
                // Room scale / stationary / off, and what is shown at the edge, without going into Settings.
                RoomQuickSettings()
                    .disabled(starting || roomBusy)
                roomStatus()
            }
            .padding(40)
        }
        .frame(width: 1100, height: 620)
        .onReceive(NotificationCenter.default.publisher(for: .GCControllerDidConnect)) { _ in
            controllerConnected = !GCController.controllers().isEmpty
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCControllerDidDisconnect)) { _ in
            controllerConnected = !GCController.controllers().isEmpty
        }
    }
}

#Preview(windowStyle: .automatic) {
    StartFront(gameInstalled: true, starting: false, onStart: {}, onSettings: {}, roomStatus: { EmptyView() })
}
