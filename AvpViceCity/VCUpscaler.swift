//
//  VCUpscaler.swift
//  AvpViceCity
//
//  MetalFX for the game's eye pictures (Settings › Picture › Upscaling). The game draws each eye at the base resolution
//  times the Resolution slider (VC_RES_W/VC_RES_H); this brings both slices of that 2D-array texture up to the base
//  resolution (VC_BASE_W/VC_BASE_H) with Apple's MetalFX spatial scaler, once per new game picture, into an array texture
//  of this app's own that the stereo screen then samples instead. Without it ("Plain") the renderer samples the smaller
//  picture directly, which simply stretches it.
//
//  The slices are handed to MetalFX as 2D views of the array textures. A slice drawn with foveation keeps its layout: the
//  output is the same picture at a larger size, so the renderer's unwarp still finds every point at the same normalized
//  place (it is told the game's own size; Renderer.encodeGameStereoScreen).
//

import Metal
import MetalFX

final class VCUpscaler {
    /// Chosen in the settings and not pointless: MetalFX on, and a picture smaller than the base.
    static let wanted: Bool = {
        let env = ProcessInfo.processInfo.environment
        guard env["VC_UPSCALE"] == "metalfx",
              let rw = Int(env["VC_RES_W"] ?? ""), let bw = Int(env["VC_BASE_W"] ?? ""), rw < bw else { return false }
        return true
    }()
    static let baseSize: (w: Int, h: Int) = {
        let env = ProcessInfo.processInfo.environment
        return (Int(env["VC_BASE_W"] ?? "") ?? 0, Int(env["VC_BASE_H"] ?? "") ?? 0)
    }()
    /// Whether the last picture really went through MetalFX (the performance panel says so).
    private(set) var active = false

    private let device: MTLDevice
    private var scaler: MTLFXSpatialScaler?
    private var key: (format: MTLPixelFormat, w: Int, h: Int)?
    private var outputs: [MTLTexture] = []          // two array textures, used in turn
    private var next = 0
    private var lastInput: ObjectIdentifier?
    private var lastWait: UInt64 = 0
    private var lastOutput: MTLTexture?
    private var failed = false

    init(device: MTLDevice) { self.device = device }

    /// The picture to show for `input` (the game's two-slice array texture): MetalFX's larger copy when it is wanted and
    /// possible, else nil (the caller shows `input` itself). The scaling is encoded into `cb` once per new game picture
    /// (`waitValue` tells them apart); a frame that shows the same picture again gets the copy made before.
    func upscale(_ input: MTLTexture, waitValue: UInt64, cb: MTLCommandBuffer) -> MTLTexture? {
        guard Self.wanted, !failed, input.textureType == .type2DArray, input.arrayLength >= 2,
              input.usage.contains(.shaderRead) else { active = false; return nil }
        let id = ObjectIdentifier(input)
        if id == lastInput, waitValue == lastWait, let out = lastOutput { return out }

        // The output keeps the input's shape at the base size: the same factor on both sides (a foveated slice is the
        // full logical size, its content in the corner the rate map says).
        let base = Self.baseSize
        let factor = Double(base.w) / Double(max(input.width, 1))
        let ow = min(max(Int((Double(input.width) * factor).rounded()), input.width), 8192)
        let oh = min(max(Int((Double(input.height) * factor).rounded()), input.height), 8192)
        if key == nil || key! != (input.pixelFormat, ow, oh) {
            guard prepare(format: input.pixelFormat, inW: input.width, inH: input.height, outW: ow, outH: oh) else {
                failed = true; active = false
                print("[vc-mfx] MetalFX is not available for \(input.width)x\(input.height) -> \(ow)x\(oh) (format \(input.pixelFormat.rawValue)); showing the picture plain")
                return nil
            }
            key = (input.pixelFormat, ow, oh)
        }
        guard let scaler else { return nil }
        let out = outputs[next]
        next = (next + 1) % outputs.count
        for slice in 0..<2 {
            guard let src = input.makeTextureView(pixelFormat: input.pixelFormat, textureType: .type2D,
                                                  levels: 0..<1, slices: slice..<(slice + 1)),
                  let dst = out.makeTextureView(pixelFormat: out.pixelFormat, textureType: .type2D,
                                                levels: 0..<1, slices: slice..<(slice + 1)) else { active = false; return nil }
            scaler.colorTexture = src
            scaler.outputTexture = dst
            scaler.inputContentWidth = input.width
            scaler.inputContentHeight = input.height
            scaler.encode(commandBuffer: cb)
        }
        lastInput = id; lastWait = waitValue; lastOutput = out
        active = true
        return out
    }

    private func prepare(format: MTLPixelFormat, inW: Int, inH: Int, outW: Int, outH: Int) -> Bool {
        guard MTLFXSpatialScalerDescriptor.supportsDevice(device) else { return false }
        let d = MTLFXSpatialScalerDescriptor()
        d.inputWidth = inW; d.inputHeight = inH
        d.outputWidth = outW; d.outputHeight = outH
        d.colorTextureFormat = format
        d.outputTextureFormat = format
        // The game's pictures are sRGB-coded values in a plain format (the shaders decode them): perceptual.
        d.colorProcessingMode = .perceptual
        guard let s = d.makeSpatialScaler(device: device) else { return false }
        let td = MTLTextureDescriptor()
        td.textureType = .type2DArray
        td.arrayLength = 2
        td.pixelFormat = format
        td.width = outW; td.height = outH
        td.storageMode = .private
        td.usage = s.outputTextureUsage.union(.shaderRead)
        var made: [MTLTexture] = []
        for i in 0..<2 {
            guard let t = device.makeTexture(descriptor: td) else { return false }
            t.label = "MetalFX eyes \(i)"
            made.append(t)
        }
        scaler = s; outputs = made; next = 0; lastOutput = nil; lastInput = nil
        print("[vc-mfx] MetalFX spatial \(inW)x\(inH) -> \(outW)x\(outH) per eye, format \(format.rawValue)")
        return true
    }
}
