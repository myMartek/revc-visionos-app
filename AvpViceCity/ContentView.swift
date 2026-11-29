//
//  ContentView.swift
//  AvpViceCity
//
//  Created by Christian Schmid on 10.08.2026.
//

import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {

    @Environment(AppModel.self) private var appModel
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace
    @Environment(\.dismissWindow) private var dismissWindow

    // The play area (Room/, from Klepton: KleptonApp.swift BootView, startOrCheckRoom/openRoom): the room space's state, "no play
    // area yet", and the two settings "Measure room" follows. Rooms are the ones every AVP Play game shares.
    @ObservedObject private var roomFlow = KLRoomFlow.shared
    @State private var roomMissing = false
    @State private var roomFailed = ""
    @AppStorage(KLRoomGuard.enabledKey) private var roomOn = KLRoomGuard.installDefault
    @AppStorage(KLRoomGuard.styleKey) private var roomStyle = KLRoomGuard.Style.roomscale.rawValue
    private var canMeasureRoom: Bool { _ = roomOn; _ = roomStyle; return KLRoomGuard.enabled && KLRoomGuard.style == .roomscale }

    // Persisted across launches. Keys == env-var names the renderer reads
    // (see GameSettings). Changing these here writes UserDefaults immediately;
    // GameSettings.applyToEnvironment() pushes them to the environment on start.
    @AppStorage("VC_HUD_SIZE") private var hudSize: Double = GameSettings.hudSizeDefault
    @AppStorage("VC_MSAA") private var msaa: Int = GameSettings.msaaDefault
    @AppStorage("VC_BASE_WIDTH") private var baseWidth: Int = 0
    @AppStorage("VC_RENDER_SCALE") private var renderScale: Double = GameSettings.renderScaleDefault
    @AppStorage("VC_UPSCALE") private var upscaleMode: String = GameSettings.upscaleDefault
    @AppStorage("VC_AIM_SENSITIVITY") private var aimSensitivity: Double = GameSettings.aimSensitivityDefault

    // Save-game export / import (SaveGameTransfer.swift). Folder pickers via fileImporter;
    // the import shows its plan first and takes settings only when the toggle is on.
    @State private var showExportPicker = false
    @State private var showImportPicker = false
    @State private var importPlan: SaveImportPlan? = nil
    @State private var importSettingsToo = false
    @State private var transferMessage: String? = nil
    // "Last export: …" next to the Export button (local only; 0 = never exported).
    @AppStorage("VC_LAST_EXPORT_DATE") private var lastExportTimestamp: Double = 0

    // Game files (GameFiles.swift): install from a folder or ZIP into Documents/Game/.
    @State private var installer = GameInstaller()
    @State private var showInstallPicker = false
    @State private var showInstallProgress = false
    @State private var showInstructions = false
    @State private var installMessage: String? = nil
    @State private var gameInstalled = GameFiles.isInstalled()
    @State private var gameSize: Int64 = GameFiles.installedSize()

    private var lastExportText: String {
        guard lastExportTimestamp > 0 else { return vcT("Never exported", "Noch nie gesichert") }
        let d = Date(timeIntervalSince1970: lastExportTimestamp)
        return vcT("Last export: ", "Zuletzt gesichert: ") + d.formatted(date: .abbreviated, time: .shortened)
    }

    // The front (StartFront.swift) or the settings behind it.
    @State private var showSettings = false
    @State private var advancedOpen = false
    @AppStorage(VCStatsPanel.settingKey) private var statsPanelAtStart = false

    private var running: Bool { appModel.immersiveSpaceState != .closed }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    /// The settings, laid out as those of every game AVP Play builds (Klepton's BootView.settingsPage and PlayerSettingsView):
    /// in the window rather than over it, what a player may change in sections with a grey sentence each, then Advanced, and
    /// Done to go back to the front. The settings themselves are the ones this launcher always had.
    private var settingsPage: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    note(vcT("The game's own options (draw distance, controls, language, radio, subtitles) are in its menu: press Options (Menu) while you play.",
                             "Die eigenen Optionen des Spiels (Sichtweite, Steuerung, Sprache, Radio, Untertitel) sind in seinem Menü: im Spiel Options (Menü) drücken."))
                    GroupBox(vcT("Picture", "Bild")) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(vcT("Base resolution per eye", "Basisauflösung je Auge"))
                                Spacer()
                                Picker(vcT("Base resolution per eye", "Basisauflösung je Auge"), selection: $baseWidth) {
                                    ForEach(GameSettings.baseWidths, id: \.self) { w in
                                        let b = GameSettings.baseSize(width: w)
                                        Text(w == 0 ? "Standard (\(b.w) × \(b.h))" : "\(b.w) × \(b.h)").tag(w)
                                    }
                                }
                                .labelsHidden()
                            }
                            note(vcT("The picture each eye is shown at; Resolution below is a share of it, and MetalFX enlarges to it. Standard matches the Vision Pro's display one to one in the middle. Higher is sharper and costs graphics time: the game draws about as many more pixels as the number grows, squared.",
                                     "Das Bild, in dem jedes Auge gezeigt wird; die Auflösung darunter ist ein Anteil davon, und MetalFX vergrößert darauf. Standard entspricht in der Mitte eins zu eins dem Display der Vision Pro. Höher ist schärfer und kostet Grafikzeit: Das Spiel zeichnet etwa so viel mehr Pixel, wie die Zahl wächst, im Quadrat."))
                            HStack {
                                Text(vcT("Resolution", "Auflösung"))
                                Slider(value: $renderScale, in: GameSettings.renderScaleRange, step: 0.05)
                                Text(String(format: "%.0f %%", renderScale * 100)).monospacedDigit().frame(width: 70)
                            }
                            let size = GameSettings.renderSize(baseWidth: baseWidth, scale: renderScale)
                            note(vcT("How finely the game is drawn, as a share of the base resolution: now \(size.w) × \(size.h) per eye. Lower it if the picture stutters. 100 % is the default.",
                                     "Wie fein das Spiel gezeichnet wird, als Anteil der Basisauflösung: jetzt \(size.w) × \(size.h) je Auge. Verringern, wenn das Bild ruckelt. Üblich sind 100 %."))
                            Picker(vcT("Upscaling", "Hochskalieren"), selection: $upscaleMode) {
                                Text("MetalFX").tag("metalfx")
                                Text(vcT("Plain", "Einfach")).tag("plain")
                            }
                            .pickerStyle(.segmented)
                            note(renderScale >= 0.999
                                 ? vcT("At 100 % there is nothing to enlarge; below it, MetalFX or plain stretching brings the picture up to the base resolution.",
                                       "Bei 100 % gibt es nichts zu vergrößern; darunter bringt MetalFX oder einfaches Strecken das Bild auf die Basisauflösung.")
                                 : upscaleMode == "metalfx"
                                 ? vcT("Apple's MetalFX brings the game's picture up to the base resolution: sharper than plain scaling.",
                                       "Apples MetalFX bringt das Bild des Spiels auf die Basisauflösung: schärfer als einfaches Skalieren.")
                                 : vcT("The picture is simply stretched: softer, with no extra work.",
                                       "Das Bild wird nur gestreckt: weicher, ohne zusätzliche Arbeit."))
                            Text(vcT("Edge smoothing (MSAA)", "Kantenglättung (MSAA)"))
                            Picker("MSAA", selection: $msaa) {
                                ForEach(GameSettings.msaaOptions, id: \.self) { n in
                                    Text(n == 0 ? vcT("Off", "Aus") : "\(n)x").tag(n)
                                }
                            }
                            .pickerStyle(.segmented).labelsHidden()
                            note(vcT("Smooths the stair steps on edges. 4x is the default on a Vision Pro with M5, 2x on one with M2.",
                                     "Glättet die Treppenstufen an Kanten. 4x ist der Standard auf einer Vision Pro mit M5, 2x auf einer mit M2."))
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    GroupBox(vcT("HUD", "Anzeigen im Spiel")) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(vcT("Size", "Größe"))
                                Slider(value: $hudSize, in: 0...1, step: 0.05)
                                Text(String(format: "%.2fx", hudSize)).monospacedDigit().foregroundStyle(.secondary).frame(width: 60)
                            }
                            note(vcT("How large the map, health, money and the game's texts appear in front of you.",
                                     "Wie groß Karte, Gesundheit, Geld und die Texte des Spiels vor dir erscheinen."))
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    GroupBox(vcT("Controls", "Steuerung")) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(vcT("Aim and look speed", "Ziel- und Blickgeschwindigkeit"))
                                Slider(value: $aimSensitivity, in: 0.1...2.0, step: 0.05)
                                Text(String(format: "%.2fx", aimSensitivity)).monospacedDigit().foregroundStyle(.secondary).frame(width: 60)
                            }
                            note(vcT("How fast the right stick turns the camera and the aim. 1.00x is the game's own speed.",
                                     "Wie schnell der rechte Stick Kamera und Zielen dreht. 1.00x ist die Geschwindigkeit des Spiels."))
                            note(vcT("The game uses its PlayStation 2 layout, shown in the game under Options → Controller Setup. In a vehicle, View (Create) switches the camera, first person included. Aiming is easiest with a rifle: press RB (R1) for the scope and aim with your head.",
                                     "Das Spiel nutzt seine PlayStation-2-Belegung, im Spiel in den Optionen bei der Controller-Belegung zu sehen. Im Fahrzeug schaltet View (Create) die Kamera um, auch in die Ich-Perspektive. Zielen geht am leichtesten mit einem Gewehr: RB (R1) für das Zielfernrohr, dann mit dem Kopf zielen."))
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    // The play area (Room/KleptonRoomSpace.swift RoomSettingsView, from Klepton): "Measure room" goes back to the
                    // front, which opens the room space.
                    RoomSettingsView(measure: { showSettings = false; openRoom(.setup) })
                        .disabled(running || roomFlow.active)
                    note(vcT("Vice City is shown in a full space, where the room cannot show through: Fade out shows the wall instead.",
                             "Vice City läuft in einem vollen Raum, durch den das Zimmer nicht scheinen kann: Ausblenden zeigt stattdessen die Wand."))
                    GroupBox(vcT("Performance panel", "Leistungsanzeige")) {
                        VStack(alignment: .leading, spacing: 10) {
                            Toggle(vcT("Show from the start", "Von Anfang an zeigen"), isOn: $statsPanelAtStart)
                            note(vcT("Frame rate, graphics and processor time, memory and heat, above the middle of the view. In the game, hold Create and Options (View and Menu) together for a second to show it or hide it.",
                                     "Bildrate, Grafik- und Prozessorzeit, Speicher und Wärme, über der Mitte des Blickfelds. Im Spiel Create und Options (View und Menü) eine Sekunde zusammen halten, um sie zu zeigen oder auszublenden."))
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    GroupBox(vcT("Saved games", "Spielstände")) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(vcT("\(SaveGameStore.localSaves().count) slot(s) used", "\(SaveGameStore.localSaves().count) Platz/Plätze belegt"))
                                Spacer()
                                Text(lastExportText).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                            }
                            HStack(spacing: 10) {
                                Button { showExportPicker = true } label: {
                                    Label(vcT("Export…", "Sichern …"), systemImage: "square.and.arrow.up")
                                }
                                .disabled(running || SaveGameStore.localSaves().isEmpty)
                                Button { showImportPicker = true } label: {
                                    Label(vcT("Import…", "Einspielen …"), systemImage: "square.and.arrow.down")
                                }
                                .disabled(running)
                            }
                            note(vcT("Export copies the saves and settings into a dated folder of your choice. Import takes saves only, unless you also choose settings. Deleting the app deletes the saves too: export first.",
                                     "Sichern kopiert Spielstände und Einstellungen in einen datierten Ordner deiner Wahl. Einspielen übernimmt nur Spielstände, außer du wählst die Einstellungen dazu. Wer die App löscht, löscht auch die Spielstände: vorher sichern."))
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    GroupBox(vcT("Game files", "Spieldateien")) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                if gameInstalled {
                                    Label(vcT("Installed, \(ByteCountFormatter.string(fromByteCount: gameSize, countStyle: .file))",
                                              "Installiert, \(ByteCountFormatter.string(fromByteCount: gameSize, countStyle: .file))"),
                                          systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                                } else {
                                    Label(vcT("Not installed", "Nicht installiert"), systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                }
                                Spacer()
                                Button { showInstallPicker = true } label: {
                                    Label(gameInstalled ? vcT("Replace from a ZIP…", "Aus einem ZIP ersetzen …") : vcT("Install from a ZIP…", "Aus einem ZIP installieren …"),
                                          systemImage: "folder.badge.plus")
                                }
                                .disabled(running)
                                Button { showInstructions = true } label: { Image(systemName: "info.circle") }
                                    .buttonStyle(.borderless)
                                    .popover(isPresented: $showInstructions, arrowEdge: .trailing) { instructionsPopover }
                            }
                            note(vcT("AVP Play copies the game files from your own Steam copy when it installs the app. A ZIP of another classic PC copy works too; the Definitive Edition does not.",
                                     "AVP Play kopiert die Spieldateien aus deiner eigenen Steam-Fassung, wenn es die App installiert. Ein ZIP einer anderen klassischen PC-Fassung geht auch, die Definitive Edition nicht."))
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Label(vcT("Changes apply the next time you start the game. Resolution and upscaling: if the game already ran since the app opened, the next time you open the app.",
                               "Änderungen gelten beim nächsten Start des Spiels. Auflösung und Hochskalieren: Lief das Spiel seit dem Öffnen der App schon, beim nächsten Öffnen der App."),
                          systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                    DisclosureGroup(vcT("Advanced", "Erweitert"), isExpanded: $advancedOpen) {
                        VStack(alignment: .leading, spacing: 14) {
                            GroupBox(vcT("Defaults", "Standardwerte")) {
                                VStack(alignment: .leading, spacing: 10) {
                                    Button {
                                        hudSize = GameSettings.hudSizeDefault
                                        msaa = GameSettings.msaaDefault
                                        baseWidth = 0
                                        renderScale = GameSettings.renderScaleDefault
                                        upscaleMode = GameSettings.upscaleDefault
                                        aimSensitivity = GameSettings.aimSensitivityDefault
                                    } label: {
                                        Label(vcT("Reset to the \(GameSettings.isM2Device ? "M2" : "M5") defaults", "Auf die Standardwerte für \(GameSettings.isM2Device ? "M2" : "M5") zurücksetzen"),
                                              systemImage: "arrow.counterclockwise")
                                    }
                                    .disabled(running)
                                    note(vcT("Picture, HUD and controls above. The game's own options have their own reset in its menu.",
                                             "Bild, Anzeigen und Steuerung von oben. Die eigenen Optionen des Spiels haben ihr eigenes Zurücksetzen in seinem Menü."))
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                            GroupBox(vcT("About this app", "Über diese App")) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("reVC for visionOS · LowRiderXR · github.com/LowRiderXR/revc-visionos-app").font(.callout)
                                    Text(vcT("Version", "Version") + " \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"))")
                                        .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(.top, 10)
                    }
                }
                .padding(.horizontal, 40).padding(.vertical, 24)
            }
            .navigationTitle(vcT("Settings", "Einstellungen"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(vcT("Done", "Fertig")) { showSettings = false }
                }
            }
        }
        .frame(width: 1100, height: 620)
    }

    var body: some View {
        Group {
            if showSettings {
                settingsPage
            } else {
                StartFront(gameInstalled: gameInstalled,
                           starting: appModel.immersiveSpaceState != .closed,
                           onStart: startOrCheckRoom,
                           onSettings: { showSettings = true },
                           canMeasureRoom: canMeasureRoom,
                           roomBusy: roomFlow.active,
                           onMeasureRoom: { openRoom(.setup) },
                           roomStatus: { roomStatus })
            }
        }
        .onAppear(perform: refreshGameStatus)
        // The room check before a start: recognised, measured and saved, or stationary chosen — then the game starts. The room
        // space has to be gone before the game's opens (Klepton, 2026-10-17: opening the game's while it was up failed).
        .onChange(of: roomFlow.phase) { _, phase in
            switch phase {
            case .done(let outcome):
                // (the room space closes itself when it is done: KleptonRoomSpace)
                guard roomFlow.purpose == .check, [.saved, .recognised, .stationary].contains(outcome) else { return }
                roomMissing = false
                Task {
                    await dismissImmersiveSpace()
                    try? await Task.sleep(for: .milliseconds(300))
                    startGame()
                }
            case .failed(let message): roomFailed = message
            default: break
            }
        }
        .fileImporter(isPresented: $showInstallPicker, allowedContentTypes: [.zip]) { result in
            handleInstallSelection(result)
        }
        .sheet(isPresented: $showInstallProgress) { installProgressSheet.interactiveDismissDisabled() }
        .alert("Game Files", isPresented: Binding(get: { installMessage != nil }, set: { if !$0 { installMessage = nil } })) {
            Button("OK", role: .cancel) { installMessage = nil }
        } message: {
            Text(installMessage ?? "")
        }
        .fileImporter(isPresented: $showExportPicker, allowedContentTypes: [.folder]) { result in
            handleExport(result)
        }
        .fileImporter(isPresented: $showImportPicker, allowedContentTypes: [.folder]) { result in
            handleImportSelection(result)
        }
        .sheet(item: $importPlan) { plan in
            importSheet(plan)
        }
        .alert("Save Games", isPresented: Binding(get: { transferMessage != nil }, set: { if !$0 { transferMessage = nil } })) {
            Button("OK", role: .cancel) { transferMessage = nil }
        } message: {
            Text(transferMessage ?? "")
        }
    }

    // MARK: save-game transfer

    private func handleExport(_ result: Result<URL, Error>) {
        switch result {
        case .success(let folder):
            do {
                let r = try SaveGameStore.export(to: folder)
                lastExportTimestamp = Date().timeIntervalSince1970
                transferMessage = "\(r.files) file(s) exported to \(r.folder.lastPathComponent)."
            } catch {
                transferMessage = "Export failed: \(error.localizedDescription)"
            }
        case .failure(let error):
            transferMessage = "Export cancelled: \(error.localizedDescription)"
        }
    }

    private func handleImportSelection(_ result: Result<URL, Error>) {
        switch result {
        case .success(let folder):
            do {
                importSettingsToo = false
                importPlan = try SaveGameStore.planImport(from: folder)
            } catch {
                transferMessage = "Import: \(error.localizedDescription)"
            }
        case .failure(let error):
            transferMessage = "Import cancelled: \(error.localizedDescription)"
        }
    }

    @ViewBuilder
    private func importSheet(_ plan: SaveImportPlan) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import Save Games").font(.title3).fontWeight(.bold)
            Text("From: \(plan.source.lastPathComponent)").font(.caption).foregroundStyle(.secondary)
            Text("Slots found: \(plan.slotNumbers.map(String.init).joined(separator: ", "))")
            if plan.conflictingSlots.isEmpty {
                Text("No existing slot will be replaced.").foregroundStyle(.secondary)
            } else {
                Text("Replaces existing slot(s): \(plan.conflictingSlots.map(String.init).joined(separator: ", ")). The current files are copied to a backup folder first.")
                    .foregroundStyle(.orange)
            }
            if !plan.settingsFiles.isEmpty {
                Toggle("Also import settings (\(plan.settingsFiles.map { $0.lastPathComponent }.joined(separator: ", ")))", isOn: $importSettingsToo)
                Text("Settings hold device-specific values (draw distance, map memory). Leave this off when moving saves between an M5 and an M2.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Cancel", role: .cancel) { importPlan = nil }
                Spacer()
                Button(plan.conflictingSlots.isEmpty ? "Import" : "Replace \(plan.conflictingSlots.count) and Import") {
                    do {
                        let r = try SaveGameStore.performImport(plan, includeSettings: importSettingsToo)
                        var msg = "\(r.importedSaves) save(s) imported"
                        if r.importedSettings > 0 { msg += ", \(r.importedSettings) settings file(s)" }
                        if let b = r.backupFolder { msg += ". Previous files backed up to \(b.lastPathComponent)" }
                        transferMessage = msg + "."
                    } catch {
                        transferMessage = "Import failed: \(error.localizedDescription)"
                    }
                    importPlan = nil
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 420)
    }

    // MARK: game files

    private func refreshGameStatus() {
        gameInstalled = GameFiles.isInstalled()
        gameSize = gameInstalled ? GameFiles.installedSize() : 0
    }

    private func handleInstallSelection(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            showInstallProgress = true
            Task { @MainActor in
                do {
                    try await installer.install(from: url)
                    refreshGameStatus()
                    installMessage = "Game files installed (\(ByteCountFormatter.string(fromByteCount: gameSize, countStyle: .file)))."
                } catch {
                    refreshGameStatus()
                    installMessage = error.localizedDescription
                }
                showInstallProgress = false
            }
        case .failure(let error):
            installMessage = "Install cancelled: \(error.localizedDescription)"
        }
    }

    private var installProgressSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Installing Game Files").font(.title3).fontWeight(.bold)
            Text(installer.progress.phase.isEmpty ? "Preparing…" : installer.progress.phase)
            if let f = installer.progress.fraction {
                ProgressView(value: f)
            } else {
                ProgressView()
            }
            Text(installer.progress.detail)
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                .lineLimit(2).frame(minHeight: 32, alignment: .top)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { installer.cancel() }
                    .disabled(installer.cancelRequested)
            }
        }
        .padding(24)
        .frame(width: 420)
    }

    private var instructionsPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Where to find the game files").font(.headline)
            Text("You need the original PC version of GTA Vice City. The Definitive Edition does not work. The original is sold as [Grand Theft Auto: The Trilogy](https://store.rockstargames.com/game/buy-grand-theft-auto-the-trilogy) in the Rockstar Store.")
            Text("Rockstar Games Launcher: Settings → My installed games → Grand Theft Auto: Vice City → View installation folder.")
            Text("Retail disc: the installation folder, usually C:\\Program Files\\Rockstar Games\\Grand Theft Auto Vice City.")
            Text("Compress that folder into a ZIP file and bring it to the Vision Pro via iCloud Drive (recommended) or AirDrop. Then tap Install and select the ZIP.")
            Text("Save games and settings are stored separately and survive a Replace.")
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(20)
        .frame(width: 400)
    }

    // MARK: play area

    /// Start, with the play area first where it is on: no game without a play area for the room the player is in.
    private func startOrCheckRoom() {
        guard appModel.immersiveSpaceState == .closed, !roomFlow.active else { return }
        guard KLRoomGuard.enabled else { startGame(); return }
        if KLRoomGuard.style == .stationary { roomLog("[room] Start: stationary play area — no room check"); startGame(); return }
        if KLRoomStore.load().isEmpty {
            roomMissing = true
            roomLog("[room] Start: no play area measured yet — asked for one first")
            return
        }
        openRoom(.check)
    }

    private func openRoom(_ purpose: KLRoomFlow.Purpose) {
        guard !roomFlow.active, appModel.immersiveSpaceState == .closed else { return }
        roomFailed = ""
        roomFlow.begin(purpose)
        Task {
            let r = await openImmersiveSpace(id: KLRoomFlow.spaceID)
            roomLog("[room] openImmersiveSpace(room) -> \(r)")
            if case .opened = r { return }
            roomFlow.close()
            roomFailed = vcT("The room space could not be opened. Close the app and open it again.",
                             "Der Raum konnte nicht geöffnet werden. App schließen und wieder öffnen.")
        }
    }

    /// Under the quick row: what the room check is doing, or why the game has not started yet. A fixed place, so nothing
    /// above it moves.
    @ViewBuilder private var roomStatus: some View {
        if roomFlow.active && roomFlow.quiet {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(vcT("Finding the room …", "Raum wird erkannt …")).font(.callout).foregroundStyle(.secondary)
                }
                HStack(spacing: 14) {
                    Button(vcT("Play stationary / seated", "Stationär / sitzend spielen")) { roomFlow.useStationary() }
                    Button(vcT("Cancel", "Abbrechen"), role: .cancel) { roomFlow.cancel() }
                }
                .controlSize(.small)
            }
        } else if roomFlow.active {
            Label(vcT("The room is being measured — follow the card in the room.", "Der Raum wird vermessen – folge der Karte im Raum."),
                  systemImage: "square.dashed")
                .font(.callout).foregroundStyle(.secondary)
        } else if roomMissing {
            VStack(spacing: 10) {
                Label(vcT("There is no play area yet. Set one up first — once, for all games — then the game starts.",
                          "Es gibt noch keinen Spielbereich. Leg zuerst einen an – einmal, für alle Spiele –, dann startet das Spiel."),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.headline).foregroundStyle(.yellow).multilineTextAlignment(.center)
                HStack(spacing: 14) {
                    Button(vcT("Set up the play area", "Spielbereich anlegen")) { openRoom(.check) }.buttonStyle(.borderedProminent)
                    Button(vcT("Play stationary / seated", "Stationär / sitzend spielen")) {
                        KLRoomGuard.setStyle(.stationary)
                        roomMissing = false
                        startGame()
                    }
                }
            }
        } else if !roomFailed.isEmpty {
            Text(roomFailed).font(.callout).foregroundStyle(.yellow).multilineTextAlignment(.center)
        }
    }

    private func startGame() {
        // Persisted settings -> environment, so the render loop + reVC read the chosen
        // values for THIS session (they read env after the immersive space opens).
        GameSettings.applyToEnvironment()
        // Performance panel: shown at the start when the setting says so (Create + Options switch it in the game).
        VCStatsPanel.shared.applySetting()
        // The play area's edge for this run (Room/VCRoomBoundary.swift), from the settings and rooms as they are now.
        VCRoomBoundary.prepareForStart()
        showSettings = false

        Task { @MainActor in
            guard appModel.immersiveSpaceState == .closed else { return }
            appModel.immersiveSpaceState = .inTransition
            switch await openImmersiveSpace(id: appModel.immersiveSpaceID) {
            case .opened:
                appModel.immersiveSpaceState = .open
                dismissWindow(id: "main")        // hide the launcher window
            case .userCancelled, .error:
                appModel.immersiveSpaceState = .closed
            @unknown default:
                appModel.immersiveSpaceState = .closed
            }
        }
    }
}

#Preview(windowStyle: .automatic) {
    ContentView()
        .environment(AppModel())
}
