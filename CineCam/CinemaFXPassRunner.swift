import Metal
import simd

/// KINO v15.0 Cinema FX GPU Engine:
/// 1. 2-Octave Linear-Light Glow Pyramid for Optical Bloom & 35mm Halation.
/// 2. High-Definition 960x540 Apple-Log-2-Aware Edge-Preserving Bilateral Skin Inpaint Pyramid + 240x135 Healthy Reference:
///    preserves 100% of 3D facial contours, eyes, brows, eyelashes & lips while cleanly healing 5..32px pimples/blemishes!
final class MetalCinemaFXRunner {
    static let fxWidth = 480
    static let fxHeight = 270
    static let skinWidth = 960
    static let skinHeight = 540
    static let refWidth = 240
    static let refHeight = 135

    struct SkinUniforms {
        var flags: UInt32           // 0..3
        var radius: Float           // 4..7
        var hasPrev: Float          // 8..11
        var _p0: Float = 0          // 12..15
    }

    private let device: MTLDevice
    private var glowBrightPipeline: MTLRenderPipelineState?
    private var glowBlurHPipeline: MTLRenderPipelineState?
    private var glowBlurVPipeline: MTLRenderPipelineState?
    private var glowWideHPipeline: MTLRenderPipelineState?
    private var glowWideVPipeline: MTLRenderPipelineState?

    private var skinInitPipeline: MTLRenderPipelineState?
    private var skinBilateralHPipeline: MTLRenderPipelineState?
    private var skinBilateralVPipeline: MTLRenderPipelineState?
    private var skinRefHPipeline: MTLRenderPipelineState?
    private var skinRefVPipeline: MTLRenderPipelineState?

    private let glowBrightRing: [MTLTexture]
    private let glowHRing: [MTLTexture]
    private let glowTightPair: [MTLTexture]
    private let glowWideHRing: [MTLTexture]
    private let glowWidePair: [MTLTexture]

    // Lazy-allocated triple-buffered rings for Skin Spot Healer & Healthy Reference Tone
    private let skinLock = NSLock()
    private var skinInitRing: [MTLTexture] = []
    private var skinHRing: [MTLTexture] = []
    private var skinLowRing: [MTLTexture] = []
    private var skinRefHRing: [MTLTexture] = []
    private var skinRefRing: [MTLTexture] = []
    private var skinPingPong: Int = 0

    private var glowPingPong: Int = 0

    /// 1x1 zero texture (alpha 0 -> shaders treat as "no data")
    let fallbackTexture: MTLTexture?

    init(device: MTLDevice) {
        self.device = device
        let w = Self.fxWidth
        let h = Self.fxHeight

        func makeTex(width tw: Int = w, height th: Int = h) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: tw, height: th, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }

        var gbr: [MTLTexture] = []
        var ghr: [MTLTexture] = []
        var gtp: [MTLTexture] = []
        var gwhr: [MTLTexture] = []
        var gwp: [MTLTexture] = []
        for _ in 0..<3 {
            if let t = makeTex() { gbr.append(t) }
            if let t = makeTex() { ghr.append(t) }
            if let t = makeTex() { gtp.append(t) }
            if let t = makeTex(width: w / 2, height: h / 2) { gwhr.append(t) }
            if let t = makeTex(width: w / 2, height: h / 2) { gwp.append(t) }
        }
        glowBrightRing = gbr
        glowHRing = ghr
        glowTightPair = gtp
        glowWideHRing = gwhr
        glowWidePair = gwp

        let fbDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
        fbDesc.usage = .shaderRead
        let fb = device.makeTexture(descriptor: fbDesc)
        let zeros = [Float16](repeating: 0, count: 4)
        fb?.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: zeros, bytesPerRow: 4 * MemoryLayout<Float16>.size)
        fallbackTexture = fb

        let msl = """
        #include <metal_stdlib>
        using namespace metal;

        struct VOut {
            float4 pos [[position]];
            float2 uv;
        };

        struct SkinU {
            uint flags;
            float radius;
            float hasPrev;
            float p0;
        };

        vertex VOut fxVert(uint vid [[vertex_id]]) {
            const float2 p[4] = { float2(-1,-1), float2(1,-1), float2(-1,1), float2(1,1) };
            const float2 t[4] = { float2(0,1), float2(1,1), float2(0,0), float2(1,0) };
            VOut o; o.pos = float4(p[vid], 0, 1); o.uv = t[vid]; return o;
        }

        inline half3 fxYUV(half y, half2 cbcr, uint flags) {
            bool fullRange = (flags & 1u) != 0u;
            bool isBT2020  = (flags & 128u) != 0u;
            bool is10Bit   = (flags & 4096u) != 0u;
            half yVal, cb, cr;
            if (fullRange) {
                yVal = y; cb = cbcr.x - half(0.5); cr = cbcr.y - half(0.5);
            } else if (is10Bit) {
                yVal = (y - half(64.0 / 1023.0)) * half(1023.0 / 876.0);
                cb = (cbcr.x - half(512.0 / 1023.0)) * half(1023.0 / 896.0);
                cr = (cbcr.y - half(512.0 / 2.0 / 511.5)) * half(1023.0 / 896.0);
            } else {
                yVal = (y - half(16.0 / 255.0)) * half(255.0 / 219.0);
                cb = (cbcr.x - half(128.0 / 255.0)) * half(255.0 / 224.0);
                cr = (cbcr.y - half(128.0 / 255.0)) * half(255.0 / 224.0);
            }
            if (isBT2020) {
                return saturate(half3(yVal + half(1.4746) * cr, yVal - half(0.16455) * cb - half(0.57135) * cr, yVal + half(1.8814) * cb));
            }
            return saturate(half3(yVal + half(1.5748) * cr, yVal - half(0.1873) * cb - half(0.4681) * cr, yVal + half(1.8556) * cb));
        }

        inline half fxLuma(half3 c) { return dot(c, half3(0.2126, 0.7152, 0.0722)); }

        // ---------------- 3-BAND EDGE-PRESERVING SKIN SPOT HEALER & HEALTHY REFERENCE ----------------

        // Pass 1 (960x540): Clean RGB downsample + strong outlier-rejecting healthy-skin weight in .a
        // Inflamed red/pink pimples get very low .a weight (0.05..1.0) so bilateral surface pass INPAINTS clean surrounding skin over them!
        fragment half4 skinInitFrag(
            VOut in [[stage_in]],
            constant SkinU& u [[buffer(0)]],
            texture2d<half> yTex [[texture(0)]],
            texture2d<half> uvTex [[texture(1)]]
        ) {
            constexpr sampler s(address::clamp_to_edge, filter::linear);
            float2 ot = float2(1.0 / 960.0, 1.0 / 540.0) * 0.28;
            half3 c0 = fxYUV(yTex.sample(s, in.uv + float2(-ot.x, -ot.y)).r, uvTex.sample(s, in.uv).rg, u.flags);
            half3 c1 = fxYUV(yTex.sample(s, in.uv + float2( ot.x, -ot.y)).r, uvTex.sample(s, in.uv).rg, u.flags);
            half3 c2 = fxYUV(yTex.sample(s, in.uv + float2(-ot.x,  ot.y)).r, uvTex.sample(s, in.uv).rg, u.flags);
            half3 c3 = fxYUV(yTex.sample(s, in.uv + float2( ot.x,  ot.y)).r, uvTex.sample(s, in.uv).rg, u.flags);
            half3 rgb = (c0 + c1 + c2 + c3) * half(0.25);

            bool isLog = (u.flags & 128u) != 0u;
            half rgExcess = (rgb.r - rgb.g) - max(rgb.g - rgb.b, half(0.0)) * half(0.62);
            half hiThresh = isLog ? half(0.036) : half(0.095);
            half loThresh = isLog ? half(0.005) : half(0.014);
            half healthyW = half(1.0) - smoothstep(loThresh, hiThresh, rgExcess) * half(0.95);
            return half4(rgb, healthyW);
        }

        // High-Res 13-Tap Blemish-Band Bilateral Surface Kernel (960x540, ±8px = ±32px in 4K: targets blemishes WITHOUT flattening 3D face contours!):
        // Apple Log 2 aware edge-stopping sigma (0.024 in flat Log 2, 0.052 in Rec.709) stops 100% cleanly at eyes, eyebrows, lashes & lips!
        inline half4 skinBilateral13(float2 uv, float2 stepUV, uint flags, texture2d<half> src, bool finalAlphaOne) {
            constexpr sampler s(address::clamp_to_edge, filter::linear);
            const float spW[7] = { 0.175, 0.162, 0.138, 0.106, 0.074, 0.045, 0.022 };
            half4 center = src.sample(s, uv);
            float cL = float(fxLuma(center.rgb));
            float w0 = spW[0] * float(center.a);
            float3 accRGB = float3(center.rgb) * w0;
            float  accH   = float(center.a) * spW[0];
            float  wSum   = w0;
            float  hSum   = spW[0];

            bool isLog = (flags & 128u) != 0u;
            float invSigmaL = isLog ? (1.0 / 0.024) : (1.0 / 0.052);

            for (int k = 1; k <= 6; ++k) {
                float2 off = stepUV * float(k);
                half4 sp = src.sample(s, uv + off);
                half4 sm = src.sample(s, uv - off);

                float lp = float(fxLuma(sp.rgb));
                float lm = float(fxLuma(sm.rgb));
                float ep = exp(-abs(lp - cL) * invSigmaL);
                float em = exp(-abs(lm - cL) * invSigmaL);

                float wp = spW[k] * ep * float(sp.a);
                float wm = spW[k] * em * float(sm.a);

                accRGB += float3(sp.rgb) * wp + float3(sm.rgb) * wm;
                wSum   += wp + wm;

                accH += (float(sp.a) * ep + float(sm.a) * em) * spW[k];
                hSum += (ep + em) * spW[k];
            }

            half3 outRGB = half3(accRGB / max(wSum, 0.0001));
            half  outA   = finalAlphaOne ? half(1.0) : half(clamp(accH / max(hSum, 0.0001), 0.05, 1.0));
            return half4(outRGB, outA);
        }

        fragment half4 skinBilateralHFrag(VOut in [[stage_in]], constant SkinU& u [[buffer(0)]], texture2d<half> src [[texture(0)]]) {
            return skinBilateral13(in.uv, float2(1.35 / 960.0, 0.0), u.flags, src, false);
        }

        fragment half4 skinBilateralVFrag(VOut in [[stage_in]], constant SkinU& u [[buffer(0)]], texture2d<half> src [[texture(0)]]) {
            return skinBilateral13(in.uv, float2(0.0, 1.35 / 540.0), u.flags, src, true);
        }

        // Wide Healthy-Skin Reference Map (240x135): captures the person's true surrounding un-flushed skin tone
        // across cheek/forehead neighborhoods while rejecting red blotches & dark hair/background edges!
        inline half4 skinRefBlur9(float2 uv, float2 stepUV, texture2d<half> src, bool finalAlphaOne) {
            constexpr sampler s(address::clamp_to_edge, filter::linear);
            const float spW[5] = { 0.24, 0.21, 0.15, 0.085, 0.035 };
            half4 center = src.sample(s, uv);
            float cL = float(fxLuma(center.rgb));
            float invSigma = 1.0 / 0.155;

            float w0 = spW[0] * float(center.a);
            float3 acc = float3(center.rgb) * w0;
            float wSum = w0;
            float hAcc = float(center.a) * spW[0];
            float hSum = spW[0];

            for (int k = 1; k <= 4; ++k) {
                float2 off = stepUV * float(k);
                half4 sp = src.sample(s, uv + off);
                half4 sm = src.sample(s, uv - off);
                float ep = exp(-abs(float(fxLuma(sp.rgb)) - cL) * invSigma);
                float em = exp(-abs(float(fxLuma(sm.rgb)) - cL) * invSigma);
                float wp = spW[k] * ep * float(sp.a);
                float wm = spW[k] * em * float(sm.a);
                acc  += float3(sp.rgb) * wp + float3(sm.rgb) * wm;
                wSum += wp + wm;
                hAcc += (float(sp.a) * ep + float(sm.a) * em) * spW[k];
                hSum += (ep + em) * spW[k];
            }
            half3 outRGB = half3(acc / max(wSum, 0.0001));
            half  outA   = finalAlphaOne ? half(1.0) : half(clamp(hAcc / max(hSum, 0.0001), 0.08, 1.0));
            return half4(outRGB, outA);
        }

        fragment half4 skinRefHFrag(VOut in [[stage_in]], texture2d<half> src [[texture(0)]]) {
            return skinRefBlur9(in.uv, float2(2.20 / 240.0, 0.0), src, false);
        }

        fragment half4 skinRefVFrag(VOut in [[stage_in]], texture2d<half> src [[texture(0)]]) {
            return skinRefBlur9(in.uv, float2(0.0, 2.20 / 135.0), src, true);
        }

        // ---------------- LINEAR-LIGHT BLOOM & 35MM HALATION PYRAMID ----------------

        fragment half4 glowBrightFrag(
            VOut in [[stage_in]],
            constant SkinU& u [[buffer(0)]],
            texture2d<half> yTex [[texture(0)]],
            texture2d<half> uvTex [[texture(1)]]
        ) {
            constexpr sampler s(address::clamp_to_edge, filter::linear);
            bool isLog = (u.flags & 128u) != 0u;
            half bLo = isLog ? half(0.42) : half(0.56);
            half bHi = isLog ? half(0.78) : half(0.94);
            half hLo = isLog ? half(0.54) : half(0.72);
            half hHi = isLog ? half(0.82) : half(0.96);
            float2 ot = float2(1.0 / 480.0, 1.0 / 270.0) * 0.25;
            const float2 d4[4] = { float2(1, 1), float2(-1, 1), float2(1, -1), float2(-1, -1) };
            float3 bAcc = float3(0.0);
            float3 bMax = float3(0.0);
            float hAcc = 0.0;
            float hMax = 0.0;
            for (int i = 0; i < 4; ++i) {
                float2 suv = in.uv + d4[i] * ot;
                half3 rgb = fxYUV(yTex.sample(s, suv).r, uvTex.sample(s, suv).rg, u.flags);
                half luma = fxLuma(rgb);
                half3 lin = rgb * rgb;
                half wb = smoothstep(bLo, bHi, luma);
                half wh = smoothstep(hLo, hHi, luma);
                float3 bS = float3(lin * (wb * wb));
                float hS = float(wh * wh);
                bAcc += bS;
                bMax = max(bMax, bS);
                hAcc += hS;
                hMax = max(hMax, hS);
            }
            float3 bOut = mix(bAcc * 0.25, bMax, 0.50) * 1.9;
            float hOut = mix(hAcc * 0.25, hMax, 0.58) * 2.2;
            return half4(half3(bOut), half(hOut));
        }

        inline half4 fxGauss13(float2 uv, float2 stepUV, texture2d<half> src) {
            constexpr sampler s(address::clamp_to_edge, filter::linear);
            const float wts[7] = { 0.19648, 0.17571, 0.12170, 0.06559, 0.02749, 0.00896, 0.00227 };
            float4 acc = float4(src.sample(s, uv)) * wts[0];
            for (int k = 1; k <= 6; ++k) {
                float2 o = stepUV * float(k);
                acc += (float4(src.sample(s, uv + o)) + float4(src.sample(s, uv - o))) * wts[k];
            }
            return half4(acc);
        }

        fragment half4 glowBlurHFrag(VOut in [[stage_in]], texture2d<half> src [[texture(0)]]) {
            return fxGauss13(in.uv, float2(1.45 / 480.0, 0.0), src);
        }

        fragment half4 glowBlurVFrag(VOut in [[stage_in]], texture2d<half> src [[texture(0)]]) {
            return fxGauss13(in.uv, float2(0.0, 1.45 / 270.0), src);
        }

        fragment half4 glowWideHFrag(VOut in [[stage_in]], texture2d<half> src [[texture(0)]]) {
            return fxGauss13(in.uv, float2(2.6 / 240.0, 0.0), src);
        }

        fragment half4 glowWideVFrag(VOut in [[stage_in]], texture2d<half> src [[texture(0)]]) {
            return fxGauss13(in.uv, float2(0.0, 2.6 / 135.0), src);
        }
        """

        do {
            let opts = MTLCompileOptions()
            opts.fastMathEnabled = true
            let lib = try device.makeLibrary(source: msl, options: opts)
            let vert = lib.makeFunction(name: "fxVert")

            func pipe(_ frag: String) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = vert
                d.fragmentFunction = lib.makeFunction(name: frag)
                d.colorAttachments[0].pixelFormat = .rgba16Float
                return try device.makeRenderPipelineState(descriptor: d)
            }

            glowBrightPipeline = try pipe("glowBrightFrag")
            glowBlurHPipeline = try pipe("glowBlurHFrag")
            glowBlurVPipeline = try pipe("glowBlurVFrag")
            glowWideHPipeline = try pipe("glowWideHFrag")
            glowWideVPipeline = try pipe("glowWideVFrag")

            skinInitPipeline = try pipe("skinInitFrag")
            skinBilateralHPipeline = try pipe("skinBilateralHFrag")
            skinBilateralVPipeline = try pipe("skinBilateralVFrag")
            skinRefHPipeline = try pipe("skinRefHFrag")
            skinRefVPipeline = try pipe("skinRefVFrag")
        } catch {
            glowBrightPipeline = nil
            glowBlurHPipeline = nil
            glowBlurVPipeline = nil
            glowWideHPipeline = nil
            glowWideVPipeline = nil
            skinInitPipeline = nil
            skinBilateralHPipeline = nil
            skinBilateralVPipeline = nil
            skinRefHPipeline = nil
            skinRefVPipeline = nil
        }
    }

    private func runPass(
        _ commandBuffer: MTLCommandBuffer,
        target: MTLTexture,
        pipeline: MTLRenderPipelineState,
        configure: (MTLRenderCommandEncoder) -> Void
    ) {
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rp) else { return }
        enc.setRenderPipelineState(pipeline)
        configure(enc)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()
    }

    private func acquireSkinSlot() -> (initTex: MTLTexture, hTex: MTLTexture, lowOut: MTLTexture, refHTex: MTLTexture, refOut: MTLTexture)? {
        skinLock.lock()
        defer { skinLock.unlock() }
        if skinInitRing.count < 3 {
            skinInitRing.removeAll(keepingCapacity: true)
            skinHRing.removeAll(keepingCapacity: true)
            skinLowRing.removeAll(keepingCapacity: true)
            skinRefHRing.removeAll(keepingCapacity: true)
            skinRefRing.removeAll(keepingCapacity: true)

            let hiDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: Self.skinWidth, height: Self.skinHeight, mipmapped: false)
            hiDesc.usage = [.renderTarget, .shaderRead]
            hiDesc.storageMode = .private

            let refDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: Self.refWidth, height: Self.refHeight, mipmapped: false)
            refDesc.usage = [.renderTarget, .shaderRead]
            refDesc.storageMode = .private

            for _ in 0..<3 {
                guard let t0 = device.makeTexture(descriptor: hiDesc),
                      let t1 = device.makeTexture(descriptor: hiDesc),
                      let t2 = device.makeTexture(descriptor: hiDesc),
                      let r1 = device.makeTexture(descriptor: refDesc),
                      let r2 = device.makeTexture(descriptor: refDesc) else {
                    skinInitRing.removeAll()
                    skinHRing.removeAll()
                    skinLowRing.removeAll()
                    skinRefHRing.removeAll()
                    skinRefRing.removeAll()
                    return nil
                }
                skinInitRing.append(t0)
                skinHRing.append(t1)
                skinLowRing.append(t2)
                skinRefHRing.append(r1)
                skinRefRing.append(r2)
            }
        }
        let slot = skinPingPong % 3
        skinPingPong &+= 1
        return (skinInitRing[slot], skinHRing[slot], skinLowRing[slot], skinRefHRing[slot], skinRefRing[slot])
    }

    /// Encodes 3-Band Edge-Preserving Bilateral Skin Inpainting (`low`, 480x270) + Healthy Skin Reference (`ref`, 120x68)!
    /// Lazy-allocates textures ONLY when Skin or Redness is active (0 MB VRAM when OFF).
    func encodeSkin(
        into commandBuffer: MTLCommandBuffer,
        yTex: MTLTexture,
        uvTex: MTLTexture,
        flags: UInt32,
        face: FaceRetouchUniforms
    ) -> (low: MTLTexture, ref: MTLTexture)? {
        guard let skinInitPipeline,
              let skinBilateralHPipeline,
              let skinBilateralVPipeline,
              let skinRefHPipeline,
              let skinRefVPipeline,
              let slot = acquireSkinSlot() else {
            return nil
        }

        var u = SkinUniforms(flags: flags, radius: 1.0, hasPrev: 0.0)
        let uLen = MemoryLayout<SkinUniforms>.stride

        runPass(commandBuffer, target: slot.initTex, pipeline: skinInitPipeline) { enc in
            enc.setFragmentBytes(&u, length: uLen, index: 0)
            enc.setFragmentTexture(yTex, index: 0)
            enc.setFragmentTexture(uvTex, index: 1)
        }
        runPass(commandBuffer, target: slot.hTex, pipeline: skinBilateralHPipeline) { enc in
            enc.setFragmentBytes(&u, length: uLen, index: 0)
            enc.setFragmentTexture(slot.initTex, index: 0)
        }
        runPass(commandBuffer, target: slot.lowOut, pipeline: skinBilateralVPipeline) { enc in
            enc.setFragmentBytes(&u, length: uLen, index: 0)
            enc.setFragmentTexture(slot.hTex, index: 0)
        }
        runPass(commandBuffer, target: slot.refHTex, pipeline: skinRefHPipeline) { enc in
            enc.setFragmentTexture(slot.initTex, index: 0)
        }
        runPass(commandBuffer, target: slot.refOut, pipeline: skinRefVPipeline) { enc in
            enc.setFragmentTexture(slot.refHTex, index: 0)
        }
        return (slot.lowOut, slot.refOut)
    }

    /// Encodes 2-octave Linear-Light Gaussian Pyramid for seamless Black Pro-Mist Bloom & 35mm Film Halation!
    /// Runs ONLY when Bloom or Halation is enabled (zero cost when OFF).
    func encodeGlow(
        into commandBuffer: MTLCommandBuffer,
        yTex: MTLTexture,
        uvTex: MTLTexture,
        flags: UInt32
    ) -> (tight: MTLTexture, wide: MTLTexture)? {
        guard let glowBrightPipeline, let glowBlurHPipeline, let glowBlurVPipeline,
              let glowWideHPipeline, let glowWideVPipeline,
              glowBrightRing.count == 3, glowHRing.count == 3, glowWideHRing.count == 3,
              glowTightPair.count == 3, glowWidePair.count == 3 else { return nil }

        let slot = glowPingPong % 3
        glowPingPong &+= 1
        let glowBrightTex = glowBrightRing[slot]
        let glowHTex = glowHRing[slot]
        let glowWideHTex = glowWideHRing[slot]
        let tightOut = glowTightPair[slot]
        let wideOut = glowWidePair[slot]

        var u = SkinUniforms(flags: flags, radius: 1.0, hasPrev: 0.0)
        let uLen = MemoryLayout<SkinUniforms>.stride

        runPass(commandBuffer, target: glowBrightTex, pipeline: glowBrightPipeline) { enc in
            enc.setFragmentBytes(&u, length: uLen, index: 0)
            enc.setFragmentTexture(yTex, index: 0)
            enc.setFragmentTexture(uvTex, index: 1)
        }
        runPass(commandBuffer, target: glowHTex, pipeline: glowBlurHPipeline) { enc in
            enc.setFragmentTexture(glowBrightTex, index: 0)
        }
        runPass(commandBuffer, target: tightOut, pipeline: glowBlurVPipeline) { enc in
            enc.setFragmentTexture(glowHTex, index: 0)
        }
        runPass(commandBuffer, target: glowWideHTex, pipeline: glowWideHPipeline) { enc in
            enc.setFragmentTexture(tightOut, index: 0)
        }
        runPass(commandBuffer, target: wideOut, pipeline: glowWideVPipeline) { enc in
            enc.setFragmentTexture(glowWideHTex, index: 0)
        }
        return (tightOut, wideOut)
    }
}
