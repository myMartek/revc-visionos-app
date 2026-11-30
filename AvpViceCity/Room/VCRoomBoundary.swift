// The play area in the game: how near the player is to its edge, and a see-through wall there. Adapted from Klepton (MIT,
// Copyright (c) 2026 Max Thomas; license text in THIRD_PARTY_NOTICES.md), fork https://github.com/myMartek/Klepton branch
// avp-play, toolchain 973 (0530d51), visionos/Sources/KleptonBoundary.swift, by way of Skyrim VR's VXRoomBoundary.swift
// (myMartek/Skyrim-VR-Vision-Pro, branch feat/play-area). The same rules and the same look; what differs:
//
//  - Drawn in Renderer.renderFrame as one pass over the finished frame, both eyes at once through vertex amplification
//    into the layered drawable (as the stats bars and the performance panel are), through the drawable's rate map. No depth
//    test: the wall lies over the game's picture, as Klepton's does over the game and its panels. It is drawn with the pose
//    the frame is reported with (drawable.deviceAnchor, which the reprojection fix may set to the pose the game's picture was
//    made with), so it stays put in the room when the compositor reprojects.
//  - Vice City's space is a full one: the room never shows, so "show the room" (Klepton's fade) draws the wall instead, as
//    a Klepton game does in a full space. No passthrough, so the rule "no wall or fade while the room shows" never applies.
//  - Only the head counts: the game is played with a gamepad, there are no tracked hands or controllers to watch.
//  - This app's Swift is MainActor by default, and Klepton's room types with it; the render loop runs on its own executor.
//    So everything about the rooms is worked out once on the main actor (make, at Start), and the render thread only does
//    the C distance lookups and the drawing.
//
//  - wall: a see-through grid on the edge of the area, barely there when the head comes within 35 cm of it, clearer the
//    nearer, and lit only round the part that is near; never more than about half opaque.
//
// Only the distance across the floor counts: the area is a shape on the floor. The room is found through this app's own
// world anchor for it (KLRoomStore.anchors), which the start window's check (KLRoomFlow, purpose .check) has made sure
// exists. Until it comes back nothing is shown.
import ARKit
import Foundation
import Metal
import QuartzCore
import simd

nonisolated final class VCRoomBoundary: @unchecked Sendable {
    /// One measured room, ready for the render thread: its grid, the distance field of its play area, its walls.
    fileprivate nonisolated struct Room {
        let id: UUID
        let grid: kl_room_grid
        let sdf: [Float]
        let walls: MTLBuffer?
        let wallCount: Int
        let areaM2: Float
    }
    fileprivate nonisolated struct Active {
        let room: Room
        var rawFromRoom: simd_float4x4
    }

    /// The boundary of this run: made at Start (VCRoomBoundary.prepareForStart), read by the render loop.
    private static let sharedLock = NSLock()
    nonisolated(unsafe) private static var _current: VCRoomBoundary?
    static var current: VCRoomBoundary? {
        sharedLock.lock(); defer { sharedLock.unlock() }
        return _current
    }

    private let lock = NSLock()
    private var active: Active?
    private let device: MTLDevice
    private let rooms: [Room]
    private let anchorRoom: [UUID: UUID]
    private let stationaryCircle: Room?
    private var pipes: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    private var library: MTLLibrary?
    private var placed: [UUID: simd_float4x4] = [:]
    private var lastHead: SIMD3<Float>?
    private var nextRoomCheck = 0
    private var lastNear: Float = 0
    private var centred = false
    private var lastHeadAt: (p: SIMD3<Float>, t: CFTimeInterval)?
    private var saidWall = false

    /// At Start, on the main actor: the boundary for the game about to run, or none where there is nothing to show (the play
    /// area off, its edge set to show nothing, or no room measured).
    @MainActor static func prepareForStart() {
        let b = make()
        sharedLock.lock(); _current = b; sharedLock.unlock()
    }

    @MainActor private static func make() -> VCRoomBoundary? {
        guard KLRoomGuard.enabled else { roomLog("[room] play area: off in this game"); return nil }
        let mode = KLRoomGuard.mode
        guard mode != .off else { roomLog("[room] play area: shown as nothing (the setting)"); return nil }
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        if mode == .room { roomLog("[room] play area: Vice City's space is a full one, the room cannot show — the wall is drawn instead") }
        if KLRoomGuard.style == .stationary {
            let r = KLRoomGuard.stationaryRadius
            let g = kl_room_grid_make(0, 0, r + 0.6, 0.05)
            var mask = [UInt8](repeating: 0, count: Int(kl_room_cells(g)))
            var ring: [Float] = []
            for k in 0..<96 { let a = Float(k) / 96 * 2 * .pi; ring += [r * cos(a), r * sin(a)] }
            mask.withUnsafeMutableBufferPointer { m in ring.withUnsafeMutableBufferPointer { p in kl_room_fill_polygon(g, m.baseAddress, p.baseAddress, 96, 1) } }
            let circle = room(UUID(), g, mask, area: .pi * r * r, device: device)
            roomLog("[room] play area: stationary, a circle of %.2f m round the player, shown as a wall", r)
            return VCRoomBoundary(device: device, rooms: [], anchors: [:], stationary: circle)
        }
        let records = KLRoomStore.load()
        guard !records.isEmpty else { roomLog("[room] play area: no room measured — nothing to show"); return nil }
        let rooms = records.map { rec in room(rec.id, rec.grid, rec.playMask(), area: rec.areaM2, device: device) }
        var map: [UUID: UUID] = [:]
        for (room, anchor) in KLRoomStore.anchors { map[anchor] = room }
        roomLog("[room] play area: shown as a wall, %d measured room(s), this app knows %d of them", rooms.count, map.count)
        return VCRoomBoundary(device: device, rooms: rooms, anchors: map, stationary: nil)
    }

    private static func room(_ id: UUID, _ g: kl_room_grid, _ mask: [UInt8], area: Float, device: MTLDevice) -> Room {
        var sdf = [Float](repeating: 0, count: mask.count)
        mask.withUnsafeBufferPointer { m in sdf.withUnsafeMutableBufferPointer { s in kl_room_sdf(g, m.baseAddress, s.baseAddress) } }
        let (buf, count) = makeWalls(g, mask: mask, device: device)
        return Room(id: id, grid: g, sdf: sdf, walls: buf, wallCount: count, areaM2: area)
    }

    private init(device: MTLDevice, rooms: [Room], anchors: [UUID: UUID], stationary: Room?) {
        self.device = device
        self.rooms = rooms
        self.anchorRoom = anchors
        self.stationaryCircle = stationary
        do { library = try device.makeLibrary(source: Self.msl, options: nil) }
        catch { Self.log("play area: the shaders failed to build: \(error) — nothing shown") }
    }

    /// roomLog is the main actor's (Klepton's room files); from the render thread it is handed over.
    private static func log(_ s: String) { Task { @MainActor in roomLog("[room] %@", s) } }

    private func pipeline(_ format: MTLPixelFormat, amplification: Int) -> MTLRenderPipelineState? {
        if let p = pipes[format] { return p }
        guard let lib = library else { return nil }
        let d = MTLRenderPipelineDescriptor()
        d.label = "VC play area"
        d.vertexFunction = lib.makeFunction(name: "vcb_wall_v")
        d.fragmentFunction = lib.makeFunction(name: "vcb_wall_f")
        d.rasterSampleCount = 1
        d.maxVertexAmplificationCount = max(1, amplification)
        let c = d.colorAttachments[0]!
        c.pixelFormat = format
        c.isBlendingEnabled = true
        c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
        c.sourceRGBBlendFactor = .one; c.sourceAlphaBlendFactor = .one
        c.destinationRGBBlendFactor = .oneMinusSourceAlpha; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let p = try? device.makeRenderPipelineState(descriptor: d) else {
            Self.log("play area: the pipeline failed to build for format \(format.rawValue) — nothing shown")
            library = nil
            return nil
        }
        pipes[format] = p
        return p
    }

    /// The anchors visionOS hands back to the game's world tracking: one of ours means we are in that room. Once for each
    /// world tracking provider (Renderer: one a compositor layer).
    func watch(_ world: WorldTrackingProvider) {
        guard stationaryCircle == nil else { return }
        Task.detached { [weak self] in
            for await u in world.anchorUpdates {
                guard let self else { return }
                self.anchorUpdate(id: u.anchor.id, transform: u.anchor.originFromAnchorTransform,
                                  tracked: u.anchor.isTracked, removed: u.event == .removed)
            }
        }
    }

    private func anchorUpdate(id: UUID, transform: simd_float4x4, tracked: Bool, removed: Bool) {
        guard let roomID = anchorRoom[id], let room = rooms.first(where: { $0.id == roomID }) else { return }
        lock.lock(); let current = active; lock.unlock()
        if removed || !tracked {
            if current?.room.id == roomID { Self.log("play area: the room's anchor is not tracked now — the edge holds where it was") }
            return
        }
        // on this space's floor (its origin is on it): the anchor's own height was 2 m off once in Klepton (2026-10-17)
        var m = transform
        if abs(m.columns.3.y) > 0.05 { Self.log(String(format: "play area: the room's anchor is %.2f m above this space's floor — put on the floor", m.columns.3.y)) }
        m.columns.3.y = 0
        lock.lock(); placed[roomID] = m; let head = lastHead; lock.unlock()
        if let cur = current, cur.room.id == roomID {
            lock.lock(); if active?.room.id == roomID { active?.rawFromRoom = m }; lock.unlock()
            return
        }
        // another measured room: only when the head is in it and not in the current one (Klepton: Spatial Zombies, 2026-10-28)
        if let cur = current {
            guard let head, contains(room, m, head), !contains(cur.room, cur.rawFromRoom, head) else { return }
        }
        activate(room, m)
    }

    private func contains(_ room: Room, _ rawFromRoom: simd_float4x4, _ head: SIMD3<Float>) -> Bool {
        let r = rawFromRoom.inverse * SIMD4<Float>(head, 1)
        return room.sdf.withUnsafeBufferPointer { kl_room_sdf_at(room.grid, $0.baseAddress, r.x, r.z) } > 0
    }

    private func activate(_ room: Room, _ m: simd_float4x4) {
        lock.lock(); active = Active(room: room, rawFromRoom: m); lock.unlock()
        Self.log(String(format: "play area: in room %@ (%.1f m², %d wall vertices)", room.id.uuidString, room.areaM2, room.wallCount))
    }

    private func roomCheck(_ head: SIMD3<Float>, _ a: Active) {
        lock.lock()
        lastHead = head
        nextRoomCheck -= 1
        let due = nextRoomCheck <= 0
        if due { nextRoomCheck = 45 }
        let others = placed.filter { $0.key != a.room.id }
        lock.unlock()
        guard due, stationaryCircle == nil, !others.isEmpty, !contains(a.room, a.rawFromRoom, head) else { return }
        for (id, m) in others {
            guard let o = rooms.first(where: { $0.id == id }), contains(o, m, head) else { continue }
            Self.log("play area: the head is in room \(o.id.uuidString), not in \(a.room.id.uuidString) — switching")
            activate(o, m)
            return
        }
    }

    /// The edge of the area as walls 2.6 m high, in the room's frame: x, y, z and the distance along the edge (for the grid).
    private static func makeWalls(_ g: kl_room_grid, mask: [UInt8], device: MTLDevice) -> (MTLBuffer?, Int) {
        var pts = [Float](repeating: 0, count: 2 * 40000)
        var lens = [Int32](repeating: 0, count: 256)
        let loops = mask.withUnsafeBufferPointer { m in
            pts.withUnsafeMutableBufferPointer { p in
                lens.withUnsafeMutableBufferPointer { l in kl_room_contours(g, m.baseAddress, p.baseAddress, 40000, l.baseAddress, 256) }
            }
        }
        guard loops > 0 else { return (nil, 0) }
        var v: [SIMD4<Float>] = []
        var start = 0
        for k in 0..<Int(loops) {
            let n = Int(lens[k])
            var loop: [SIMD2<Float>] = []
            for i in 0..<n {
                let p = SIMD2<Float>(pts[2 * (start + i)], pts[2 * (start + i) + 1])
                if let last = loop.last, simd_distance(last, p) < 0.08 { continue }
                loop.append(p)
            }
            start += n
            guard loop.count >= 3 else { continue }
            var s: Float = 0
            for i in 0..<loop.count {
                let a = loop[i], b = loop[(i + 1) % loop.count]
                let l = simd_distance(a, b)
                let a0 = SIMD4<Float>(a.x, 0, a.y, s), a1 = SIMD4<Float>(a.x, 2.6, a.y, s)
                let b0 = SIMD4<Float>(b.x, 0, b.y, s + l), b1 = SIMD4<Float>(b.x, 2.6, b.y, s + l)
                v += [a0, b0, b1, a0, b1, a1]
                s += l
            }
        }
        guard !v.isEmpty else { return (nil, 0) }
        return (device.makeBuffer(bytes: v, length: v.count * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared), v.count)
    }

    /// What this frame shows, worked out once for both eyes: nil when nothing. `head` in ARKit's frame (the immersive space's
    /// origin, where the drawable's views are placed too).
    nonisolated struct FrameState { fileprivate let a: Active; fileprivate let near: SIMD4<Float> }
    func prepare(head: SIMD3<Float>) -> FrameState? {
        if let circle = stationaryCircle, !centred {
            // Stationary: the circle round the head, on the floor below it, put there at the first frame with a head.
            centred = true
            var m = matrix_identity_float4x4
            m.columns.3 = SIMD4<Float>(head.x, 0, head.z, 1)
            lock.lock(); active = Active(room: circle, rawFromRoom: m); lock.unlock()
            Self.log(String(format: "play area: stationary circle centred at (%.2f, %.2f)", head.x, head.z))
        }
        // Stationary, recentred (the Digital Crown held): the space's origin moves to where the player is, so the head jumps
        // in it from one frame to the next. The circle goes round the head again, as in Klepton.
        let now = CACurrentMediaTime()
        if let circle = stationaryCircle, let last = lastHeadAt, now - last.t < 0.15,
           simd_distance(SIMD2<Float>(head.x, head.z), SIMD2<Float>(last.p.x, last.p.z)) > 0.4 {
            var m = matrix_identity_float4x4
            m.columns.3 = SIMD4<Float>(head.x, 0, head.z, 1)
            lock.lock(); active = Active(room: circle, rawFromRoom: m); lock.unlock()
            Self.log(String(format: "play area: recentred — the stationary circle is round (%.2f, %.2f) now", head.x, head.z))
        }
        lastHeadAt = (head, now)
        lock.lock(); let a = active; lock.unlock()
        guard let a else { return nil }
        roomCheck(head, a)
        let r = a.rawFromRoom.inverse * SIMD4<Float>(head, 1)
        let d = a.room.sdf.withUnsafeBufferPointer { s in kl_room_sdf_at(a.room.grid, s.baseAddress, r.x, r.z) }
        let start: Float = 0.35
        var t = max(0, min(1, (start - d) / start))
        t = t * t * (3 - 2 * t)
        if t > 0.6 && lastNear <= 0.6 { Self.log(String(format: "play area: near the edge (%.2f)", t)) }
        lastNear = t
        guard t > 0.002, a.room.walls != nil, a.room.wallCount > 0 else { return nil }
        if !saidWall { saidWall = true; Self.log("play area: a wall at the edge") }
        return FrameState(a: a, near: SIMD4<Float>(r.x, r.y, r.z, t))
    }

    /// One pass over the finished frame, both eyes. `viewFromOrigin` and `projection` per eye, as the frame is reported with.
    func encode(_ s: FrameState, cb: MTLCommandBuffer, color: MTLTexture, layered: Bool, viewports: [MTLViewport],
                map: MTLRasterizationRateMap?, viewFromOrigin: [simd_float4x4], projection: [simd_float4x4]) {
        let eyes = min(viewports.count, viewFromOrigin.count, projection.count, 2)
        guard eyes > 0, let buf = s.a.room.walls, let p = pipeline(color.pixelFormat, amplification: eyes) else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .load
        pass.colorAttachments[0].storeAction = .store
        pass.rasterizationRateMap = map
        if layered { pass.renderTargetArrayLength = eyes }
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.label = "VC play area"
        enc.setRenderPipelineState(p)
        enc.setCullMode(.none)
        enc.setViewports(Array(viewports.prefix(eyes)))
        if eyes > 1 {
            var maps = (0..<eyes).map { MTLVertexAmplificationViewMapping(viewportArrayIndexOffset: UInt32($0),
                                                                          renderTargetArrayIndexOffset: UInt32($0)) }
            enc.setVertexAmplificationCount(eyes, viewMappings: &maps)
        }
        var mvp = (0..<2).map { i in projection[min(i, eyes - 1)] * viewFromOrigin[min(i, eyes - 1)] * s.a.rawFromRoom }
        var frag = [s.near, SIMD4<Float>(0.45, 0.72, 1.0, 1), SIMD4<Float>(0.55, 0, 0, 0)]
        enc.setVertexBuffer(buf, offset: 0, index: 0)
        enc.setVertexBytes(&mvp, length: 2 * MemoryLayout<simd_float4x4>.stride, index: 1)
        enc.setFragmentBytes(&frag, length: frag.count * MemoryLayout<SIMD4<Float>>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: s.a.room.wallCount)
        enc.endEncoding()
    }

    private static let msl = """
    #include <metal_stdlib>
    using namespace metal;
    struct WOut { float4 pos [[position]]; float3 room; float s; };
    vertex WOut vcb_wall_v(uint vid [[vertex_id]], ushort eye [[amplification_id]],
                           const device float4 *v [[buffer(0)]], constant float4x4 *mvp [[buffer(1)]]) {
        float4 p = v[vid];
        WOut o;
        o.pos = mvp[eye] * float4(p.xyz, 1.0);
        o.room = p.xyz;
        o.s = p.w;
        return o;
    }
    // u[0]: the head (room frame, w = how near), u[1]: colour, u[2].x: the most opaque it gets
    fragment float4 vcb_wall_f(WOut in [[stage_in]], constant float4 *u [[buffer(0)]]) {
        float t = u[0].w;
        float d = distance(in.room, u[0].xyz);
        float reach = 0.35 + 0.9 * t;
        float a = t * (1.0 - smoothstep(0.15, reach, d));
        // a 25 cm grid, its lines 1.5 cm wide
        float2 g = abs(fract(float2(in.s, in.room.y) / 0.25 + 0.5) - 0.5) * 0.25;
        float line = 1.0 - smoothstep(0.006, 0.014, min(g.x, g.y));
        float top = 1.0 - smoothstep(2.0, 2.6, in.room.y);
        float alpha = clamp(a * (0.22 + 0.78 * line) * top * u[2].x, 0.0, 1.0);
        return float4(u[1].rgb * alpha, alpha);
    }
    """
}
