//
//  VCStatsPanel.swift
//  AvpViceCity
//
//  The performance panel, as in every game AVP Play builds: the numbers of the last second and the graphs of the last minute
//  (frame rate, shader compiles, GPU and CPU, memory, heat), fixed to the head just above the middle of the view. Create and
//  Options (View and Menu on an Xbox controller) held together for a second show it and hide it, and the game is not told of
//  that press. Settings › Performance panel › "Show from the start" shows it at every start.
//
//  Adapted from Klepton (MIT, Copyright (c) 2026 Max Thomas and contributors; fork https://github.com/myMartek/Klepton, tag
//  toolchain-890): the button logic is runtime/diag/kl_metrics.c kl_metrics_chord, the size and place visionos/Sources/
//  KleptonCompositor.swift (KL_STATS_CARD), the drawing KleptonMetrics.swift (copied beside this file), the GPU count
//  runtime/gfx/kl_mtl_busy.m (VCGpuBusy.m). Different here: the panel is drawn by this app's renderer as one more head-locked
//  quad through its HUD pipeline (Renderer.swift, encodeStatsPanel), and the counts come from that renderer's own frames.
//
//  A meter must not be what it measures: until the panel is first shown nothing of it is counted; its picture is drawn once a
//  second on a queue of its own into the texture no frame is reading, and a frame only samples it.
//

import CoreGraphics
import CoreText
import Foundation
import Metal
import QuartzCore
import simd

// The two buttons' logic (Klepton kl_metrics_chord, as "Skyrim VR on Apple Vision Pro" has it in Swift). Each button is in one of
// five states. A press waits (pending) before it is passed on (passing), because whether it is the first half of "both together"
// is only known a moment later, and a game that has been told "pause" has already opened its menu. A press that ends while it
// waits was a tap and is played afterwards (tap). Both down is chord for both, and stays that until both are up.
struct VCMenuChord {
    static let wait = 0.25      // how long a press waits for the other button
    static let tap = 0.10       // how long a tap is played once it is known to be one
    static let hold = 1.0       // how long both are held to switch the panel
    private enum Phase { case idle, pending, passing, tap, chord }
    private var phase: [Phase] = [.idle, .idle]
    private var since: [Double] = [0, 0]
    private var chordSince = 0.0
    private var chordSpent = false

    /// Whether a later poll could give another answer without a button changing (a press waiting, a tap playing, a chord held).
    var waiting: Bool { phase.contains { $0 == .pending || $0 == .tap } || (phase[0] == .chord && !chordSpent) }

    mutating func poll(left: Bool, right: Bool, now: Double) -> (passLeft: Bool, passRight: Bool, switched: Bool) {
        let down = [left, right]
        var switched = false
        if left && right {
            if phase[0] != .chord {
                phase = [.chord, .chord]
                chordSince = now; chordSpent = false
            } else if !chordSpent && now - chordSince >= Self.hold {
                chordSpent = true
                switched = true
            }
        } else if phase[0] == .chord {
            chordSpent = true
            if !left && !right { phase = [.idle, .idle] }
        }
        for h in 0..<2 {
            switch phase[h] {
            case .idle: if down[h] { phase[h] = .pending; since[h] = now }
            case .pending:
                if !down[h] { phase[h] = .tap; since[h] = now } else if now - since[h] >= Self.wait { phase[h] = .passing }
            case .passing: if !down[h] { phase[h] = .idle }
            case .tap: if now - since[h] >= Self.tap { phase[h] = .idle }
            case .chord: break
            }
        }
        func pass(_ h: Int) -> Bool { phase[h] == .passing || phase[h] == .tap }
        return (pass(0), pass(1), switched)
    }
}

final class VCStatsPanel: @unchecked Sendable {
    static let shared = VCStatsPanel()
    /// The setting "Show from the start" (Settings › Performance panel).
    static let settingKey = "VC_STATS_PANEL"
    /// VC_STATS_CARD_BUTTONS=0 (or Klepton's KL_STATS_CARD_BUTTONS) hands the two buttons to the game untouched.
    static let buttonsOn: Bool = {
        let env = ProcessInfo.processInfo.environment
        return (env["VC_STATS_CARD_BUTTONS"] ?? env["KL_STATS_CARD_BUTTONS"]) != "0"
    }()
    /// Size and place in the view, exactly Klepton's (KLMetricsPanel.panelSize and the pose in KleptonCompositor.swift): 0.338 m
    /// wide at 1.2 m, just left of the middle, its centre a little above it.
    static let distance: Float = 1.2
    static let offset = SIMD2<Float>(-0.05, 0.101)
    /// The texture: half the layout, about as many pixels as the panel covers on the display at that distance.
    static let pixels = (w: 640, h: 320)

    private let lock = NSLock()
    private var chord = VCMenuChord()
    private var shown = false
    private var samples: [KLMetricsSample] = []
    private var front: MTLTexture?, back: MTLTexture?
    private var drawing = false
    private let queue = DispatchQueue(label: "vc.metrics", qos: .utility)

    // Counts of the second running, from the renderer.
    private var gameFrames = 0, displayFrames = 0
    private var compSum = 0.0, compN = 0
    private var eye = (w: 0, h: 0)
    private var upscaled = false
    private var lastSample = CACurrentMediaTime()

    var visible: Bool { lock.lock(); defer { lock.unlock() }; return shown }

    func setVisible(_ on: Bool, why: String) {
        lock.lock()
        let changed = shown != on
        shown = on
        if changed && on {
            samples.removeAll()
            gameFrames = 0; displayFrames = 0; compSum = 0; compN = 0
        }
        lock.unlock()
        guard changed else { return }
        var counting = false
        if on { counting = vc_gpu_busy_install() != 0; _ = vc_gpu_busy_take(nil); vc_gpu_compiles_take(nil, nil); lastSample = CACurrentMediaTime() }
        print("[vc-stats-panel] shown=\(on) why=\(why) gpu_counted=\(counting)")
        if on { redraw() }
    }

    /// At the start of a game: the setting decides.
    func applySetting() {
        setVisible(UserDefaults.standard.bool(forKey: Self.settingKey), why: "setting")
    }

    /// The two menu buttons as the controller reports them now; returns what the game is told of each and whether the caller
    /// should ask again a moment later (a press is waiting to be told apart from the chord).
    func buttons(create: Bool, options: Bool, now: Double) -> (create: Bool, options: Bool, again: Bool) {
        guard Self.buttonsOn else { return (create, options, false) }
        lock.lock()
        let r = chord.poll(left: create, right: options, now: now)
        let again = chord.waiting
        let next = r.switched ? !shown : shown
        lock.unlock()
        if r.switched { setVisible(next, why: "create+options") }
        return (r.passLeft, r.passRight, again)
    }

    // ---- counts, from the renderer's thread ----------------------------------------------------------------------------------

    /// A new picture of the game reached the compositor (its size is the picture each eye is drawn at).
    func gameFrame(width: Int, height: Int) {
        lock.lock(); defer { lock.unlock() }
        guard shown else { return }
        gameFrames += 1
        eye = (width, height)
    }

    /// Whether the picture shown went through MetalFX (Renderer, every frame).
    func setUpscaled(_ on: Bool) {
        lock.lock(); upscaled = on; lock.unlock()
    }

    /// One display frame: its command buffer, whose GPU time is the compositor's share. Once a second the sample is made here.
    func displayFrame(_ cb: MTLCommandBuffer) {
        lock.lock()
        guard shown else { lock.unlock(); return }
        displayFrames += 1
        lock.unlock()
        cb.addCompletedHandler { [weak self] cb in
            let ms = (cb.gpuEndTime - cb.gpuStartTime) * 1000
            guard ms > 0, ms < 1000, let self else { return }
            self.lock.lock(); self.compSum += ms; self.compN += 1; self.lock.unlock()
        }
        let now = CACurrentMediaTime()
        if now - lastSample >= 1.0 { sample(now: now) }
    }

    /// The panel's texture while it is shown and drawn, for this frame.
    func texture() -> MTLTexture? {
        lock.lock(); defer { lock.unlock() }
        return shown ? front : nil
    }

    // ---- the sample --------------------------------------------------------------------------------------------------------

    private func sample(now: Double) {
        let dt = max(now - lastSample, 0.25)
        lastSample = now
        lock.lock()
        let games = gameFrames, displays = displayFrames, comp = compN > 0 ? compSum / Double(compN) : -1, size = eye, mfx = upscaled
        gameFrames = 0; displayFrames = 0; compSum = 0; compN = 0
        lock.unlock()
        var s = KLMetricsSample()
        s.fps = Float(Double(games) / dt)
        s.displayHz = Float(Double(displays) / dt)
        var compiled: UInt = 0, cached: UInt = 0
        vc_gpu_compiles_take(&compiled, &cached)
        s.compiles = Float(Double(compiled) / dt); s.compilesCached = Float(Double(cached) / dt)
        if comp > 0 { s.gpuCompMs = Float(comp) }
        // The GPU's working time for the app, as Klepton's panel has it: against the wall clock a utilization; less the
        // display's share and over the game's frames, the GPU time of a game frame.
        let busy = vc_gpu_busy_take(nil)
        if busy >= 0 {
            s.gpuBusy = Float(min(busy / dt, 1))
            let game = busy - max(comp, 0) * Double(displays) / 1000
            if s.fps >= 1, game > 0 { s.gpuGameMs = Float(game / Double(s.fps) * 1000) }
        }
        let c = cpu()
        s.cpuCores = c.cores; s.cpuTop = c.top; s.cpuTopName = c.name
        let m = memory()
        s.memUsedMB = m.used; s.memLeftMB = m.left
        s.thermal = ProcessInfo.processInfo.thermalState.rawValue
        s.eyeW = size.w; s.eyeH = size.h
        // The base resolution the picture is shown at, and how it gets there (Settings › Picture).
        let base = VCUpscaler.baseSize
        if base.w > 0 { s.outW = base.w; s.outH = base.h }
        let metalfx = ProcessInfo.processInfo.environment["VC_UPSCALE"] == "metalfx"
        s.upscale = mfx ? 2 : (metalfx ? 1 : 0)
        if s.upscale == 1 { s.upscaleNote = size.w >= base.w ? "nothing to upscale at 100 %" : "not available" }
        let env = ProcessInfo.processInfo.environment
        let msaa = Int(env["VC_MSAA"] ?? "") ?? 0
        s.path = "ANGLE"
            + (env["VC_MULTIVIEW"] == "1" ? " · multiview" : " · two passes")
            + (msaa > 1 ? " · MSAA \(msaa)x" : "")
        lock.lock()
        guard shown else { lock.unlock(); return }
        samples.append(s)
        if samples.count > KLMetricsPanel.history { samples.removeFirst(samples.count - KLMetricsPanel.history) }
        lock.unlock()
        redraw()
    }

    private func redraw() {
        lock.lock()
        guard !drawing, let device = MTLCreateSystemDefaultDevice() as MTLDevice? else { lock.unlock(); return }
        drawing = true
        let list = samples
        var target = back
        lock.unlock()
        queue.async { [self] in
            if target == nil { target = Self.makeTexture(device) }
            if let tex = target { Self.render(list, into: tex) }
            lock.lock()
            if let tex = target { back = front; front = tex }
            drawing = false
            lock.unlock()
        }
    }

    private static func makeTexture(_ device: MTLDevice) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pixels.w, height: pixels.h, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = .shared
        let t = device.makeTexture(descriptor: d)
        t?.label = "Performance panel"
        return t
    }

    private static func render(_ samples: [KLMetricsSample], into tex: MTLTexture) {
        let w = pixels.w, h = pixels.h
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue),
              let data = ctx.data else { return }
        // KLMetricsPanel draws top-down on its layout units. The quad samples texture row 0 at its BOTTOM edge (v = 0, as for
        // the game's GL textures), and a bitmap context's row 0 is its top (largest y): so layout y goes straight to context y,
        // which puts the layout's bottom into row 0, and the glyphs are turned as in Klepton's top-down context.
        let unit = CGFloat(w) / CGFloat(KLMetricsPanel.panelLayout.w)
        ctx.scaleBy(x: unit, y: unit)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        KLMetricsPanel.drawPanel(ctx, samples: samples)
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: w * 4)
    }

    /// The quad's corners in head space (x right, y up, -z ahead), with texture coordinates: the layout of
    /// Renderer.gameQuadVertices.
    static func quadVertices() -> [Float] {
        let hw = KLMetricsPanel.panelSize.x / 2, hh = KLMetricsPanel.panelSize.y / 2
        let cx = offset.x, cy = offset.y, z = -distance
        return [
            cx - hw, cy - hh, z, 0, 0,
            cx + hw, cy - hh, z, 1, 0,
            cx - hw, cy + hh, z, 0, 1,
            cx + hw, cy + hh, z, 1, 1,
        ]
    }

    // ---- CPU and memory (as in Klepton's panel) -------------------------------------------------------------------------------

    private func cpu() -> (cores: Float, top: Float, name: String) {
        var threads: thread_act_array_t?
        var count = mach_msg_type_number_t(0)
        guard task_threads(mach_task_self_, &threads, &count) == KERN_SUCCESS, let list = threads else { return (-1, -1, "") }
        defer { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), vm_size_t(Int(count) * MemoryLayout<thread_t>.stride)) }
        var total = 0.0, top = 0.0, name = ""
        for i in 0..<Int(count) {
            var info = thread_basic_info()
            var n = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
            let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { thread_info(list[i], thread_flavor_t(THREAD_BASIC_INFO), $0, &n) } }
            if kr == KERN_SUCCESS && info.flags & TH_FLAGS_IDLE == 0 {
                let share = Double(info.cpu_usage) / Double(TH_USAGE_SCALE)
                total += share
                if share > top {
                    top = share
                    var buf = [CChar](repeating: 0, count: 64)
                    if let pt = pthread_from_mach_thread_np(list[i]), pthread_getname_np(pt, &buf, buf.count) == 0 { name = String(cString: buf) } else { name = "" }
                }
            }
            mach_port_deallocate(mach_task_self_, list[i])
        }
        return (Float(total), Float(min(top, 1)), name)
    }

    private func memory() -> (used: Int, left: Int) {
        var info = task_vm_info_data_t()
        var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        let used = kr == KERN_SUCCESS ? Int(info.phys_footprint >> 20) : -1
        return (used, Int(os_proc_available_memory() >> 20))
    }
}
