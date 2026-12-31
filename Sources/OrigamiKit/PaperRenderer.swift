import CoreGraphics
import Metal
import MetalPerformanceShaders
import simd

/// Draws folding paper at any moment of its sheet. Uses Metal rather than Core Animation
/// layers because the folded panels overlap closely, and Core Animation sorts whole
/// layers, which let hidden panels show through. A depth buffer sorts every pixel.
@MainActor
final class PaperRenderer {

    static let pixelFormat = MTLPixelFormat.bgra8Unorm

    /// The device and compiled shaders, made once.
    struct GPU {
        let device: any MTLDevice
        let queue: any MTLCommandQueue
        let paper: any MTLRenderPipelineState
        let silhouette: any MTLRenderPipelineState
        let shadow: any MTLRenderPipelineState
        let depth: any MTLDepthStencilState
        let noDepth: any MTLDepthStencilState
    }
    static let gpu: GPU? = try? makeGPU()

    private static let samples = 4
    /// The shadow is blurred anyway, so draw it at a fraction of full size.
    private static let shadowShrink = 4

    private struct PanelUniforms {
        var transform: simd_float4x4
        /// A point on each crease line, then its direction.
        var lines: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
        var lineOpacity: SIMD4<Float>
        var frontShade: Float
        var backShade: Float
    }

    private struct FrameUniforms {
        var canvas: SIMD2<Float>
        var centre: SIMD2<Float>
        var window: SIMD2<Float>
        var origin: SIMD2<Float>
        var eye: Float
        var reach: Float
        var paper: SIMD4<Float>
        var lineWidth: Float
    }

    private let sheet: any FoldingPaper
    private let gpu: GPU
    private let windowFrame: CGRect
    private let canvasSize: CGSize
    private let pixelScale: CGFloat
    private let texture: any MTLTexture
    private let vertices: any MTLBuffer
    private let ranges: [Range<Int>]
    private let creaseLines: [[SIMD4<Float>]]
    private let paperColor: SIMD4<Float>
    private let colorTarget: any MTLTexture
    private let depthTarget: any MTLTexture
    private let shadowRaw: any MTLTexture
    private let shadowBlurred: any MTLTexture

    /// Nil when there is no usable GPU.
    init?(
        image: CGImage, paper sheet: any FoldingPaper, windowFrame: CGRect, canvasSize: CGSize,
        pixelScale: CGFloat
    ) {
        guard let gpu = Self.gpu else { return nil }
        let device = gpu.device
        let width = Int((canvasSize.width * pixelScale).rounded())
        let height = Int((canvasSize.height * pixelScale).rounded())
        guard width > 0, height > 0 else { return nil }

        func target(
            _ format: MTLPixelFormat, _ width: Int, _ height: Int, samples: Int = 1,
            usage: MTLTextureUsage = .renderTarget
        ) -> (any MTLTexture)? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: max(1, width), height: max(1, height), mipmapped: false
            )
            descriptor.usage = usage
            descriptor.storageMode = .private
            if samples > 1 {
                descriptor.textureType = .type2DMultisample
                descriptor.sampleCount = samples
                // Never leaves the GPU's tile memory on Apple silicon, so costs no RAM.
                if device.supportsFamily(.apple1) { descriptor.storageMode = .memoryless }
            }
            return device.makeTexture(descriptor: descriptor)
        }
        let small = (width / Self.shadowShrink, height / Self.shadowShrink)

        var points: [SIMD2<Float>] = []
        var ranges: [Range<Int>] = []
        for piece in sheet.outlines {
            let outline = piece.map { SIMD2(Float($0.x), Float($0.y)) }
            let start = points.count
            for corner in 1..<(outline.count - 1) {
                points += [outline[0], outline[corner], outline[corner + 1]]
            }
            ranges.append(start..<points.count)
        }

        guard
            let texture = Self.upload(image, to: gpu),
            let vertices = device.makeBuffer(
                bytes: points, length: points.count * MemoryLayout<SIMD2<Float>>.stride
            ),
            let color = target(Self.pixelFormat, width, height, samples: Self.samples),
            let depth = target(.depth32Float, width, height, samples: Self.samples),
            let raw = target(.r8Unorm, small.0, small.1, usage: [.renderTarget, .shaderRead]),
            let blurred = target(.r8Unorm, small.0, small.1, usage: [.shaderRead, .shaderWrite])
        else { return nil }

        self.gpu = gpu
        self.windowFrame = windowFrame
        self.canvasSize = canvasSize
        self.pixelScale = pixelScale
        self.texture = texture
        self.vertices = vertices
        self.ranges = ranges
        creaseLines = sheet.creaseLines.map { lines in
            (0..<4).map { index in
                guard index < lines.count else { return .zero }
                return SIMD4<Float>(SIMD4(lowHalf: lines[index].point, highHalf: lines[index].direction))
            }
        }
        paperColor = Self.averageColor(of: image)
        colorTarget = color
        depthTarget = depth
        shadowRaw = raw
        shadowBlurred = blurred
        self.sheet = sheet
    }

    /// Encodes one frame. The caller commits (and presents) the returned buffer.
    func encode(at time: Double, into output: any MTLTexture) -> (any MTLCommandBuffer)? {
        guard let commands = gpu.queue.makeCommandBuffer() else { return nil }
        let stage = sheet.stage(at: time)
        let panels = sheet.panels(at: time)
        let uniforms = panels.enumerated().map { index, panel in
            PanelUniforms(
                transform: simd_float4x4(
                    SIMD4<Float>(panel.transform.columns.0), SIMD4<Float>(panel.transform.columns.1),
                    SIMD4<Float>(panel.transform.columns.2), SIMD4<Float>(panel.transform.columns.3)
                ),
                lines: (
                    creaseLines[index][0], creaseLines[index][1], creaseLines[index][2], creaseLines[index][3]
                ),
                lineOpacity: SIMD4<Float>(panel.creases),
                frontShade: Float(panel.frontShade), backShade: Float(panel.backShade)
            )
        }
        var frame = FrameUniforms(
            canvas: SIMD2(Float(canvasSize.width), Float(canvasSize.height)),
            centre: SIMD2(
                Float(windowFrame.midX + stage.offset.x), Float(windowFrame.midY + stage.offset.y)
            ),
            window: SIMD2(Float(windowFrame.width), Float(windowFrame.height)),
            origin: SIMD2<Float>(sheet.origin),
            eye: Float(sheet.eyeDistance), reach: Float(sheet.reach),
            paper: paperColor, lineWidth: Float(sheet.unit)
        )

        let hasShadow = stage.shadow > 0.001
        if hasShadow {
            var shifted = frame
            shifted.centre += SIMD2<Float>(sheet.shadowStyle.shift * sheet.unit)
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = shadowRaw
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
            encoder.setRenderPipelineState(gpu.silhouette)
            draw(uniforms, &shifted, with: encoder)
            encoder.endEncoding()

            let sigma = Float(sheet.shadowStyle.blur * sheet.unit * pixelScale) / Float(Self.shadowShrink)
            MPSImageGaussianBlur(device: gpu.device, sigma: max(0.5, sigma)).encode(
                commandBuffer: commands, sourceTexture: shadowRaw, destinationTexture: shadowBlurred
            )
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = colorTarget
        pass.colorAttachments[0].resolveTexture = output
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = depthTarget
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        if hasShadow {
            var opacity = Float(stage.shadow)
            encoder.setRenderPipelineState(gpu.shadow)
            encoder.setDepthStencilState(gpu.noDepth)
            encoder.setFragmentTexture(shadowBlurred, index: 0)
            encoder.setFragmentBytes(&opacity, length: MemoryLayout<Float>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.setRenderPipelineState(gpu.paper)
        encoder.setDepthStencilState(gpu.depth)
        draw(uniforms, &frame, with: encoder)
        encoder.endEncoding()
        return commands
    }

    private func draw(
        _ panels: [PanelUniforms], _ frame: inout FrameUniforms, with encoder: any MTLRenderCommandEncoder
    ) {
        let size = MemoryLayout<FrameUniforms>.stride
        // Outlines run anticlockwise with y up, so that is the side showing the window.
        encoder.setFrontFacing(.counterClockwise)
        encoder.setVertexBuffer(vertices, offset: 0, index: 0)
        encoder.setVertexBytes(&frame, length: size, index: 1)
        encoder.setFragmentBytes(&frame, length: size, index: 1)
        encoder.setFragmentTexture(texture, index: 0)
        for (panel, range) in zip(panels, ranges) {
            var panel = panel
            encoder.setVertexBytes(&panel, length: MemoryLayout<PanelUniforms>.stride, index: 2)
            encoder.setFragmentBytes(&panel, length: MemoryLayout<PanelUniforms>.stride, index: 2)
            encoder.drawPrimitives(type: .triangle, vertexStart: range.lowerBound, vertexCount: range.count)
        }
    }

    // MARK: - Setup

    /// The window's average colour, so a dark app folds into dark paper rather than a
    /// jarring white. Drawing into a 1x1 bitmap averages the whole image.
    private static func averageColor(of image: CGImage) -> SIMD4<Float> {
        var pixel = [UInt8](repeating: 0, count: 4)
        let drawn = pixel.withUnsafeMutableBytes { bytes -> Bool in
            guard
                let context = CGContext(
                    data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                    bytesPerRow: 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard drawn else { return SIMD4(0.95, 0.95, 0.95, 1) }
        return SIMD4(Float(pixel[0]), Float(pixel[1]), Float(pixel[2]), 255) / 255
    }

    private static func upload(_ image: CGImage, to gpu: GPU) -> (any MTLTexture)? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat, width: image.width, height: image.height, mipmapped: true
        )
        descriptor.usage = .shaderRead
        guard
            let texture = gpu.device.makeTexture(descriptor: descriptor),
            let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue
            )
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let data = context.data else { return nil }
        texture.replace(
            region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0,
            withBytes: data, bytesPerRow: context.bytesPerRow
        )
        guard
            let commands = gpu.queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder()
        else { return nil }
        if texture.mipmapLevelCount > 1 { blit.generateMipmaps(for: texture) }
        blit.endEncoding()
        commands.commit()
        return texture
    }

    private enum SetupError: Error { case noDevice }

    private static func makeGPU() throws -> GPU {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
            MPSSupportsMTLDevice(device)
        else { throw SetupError.noDevice }
        let library = try device.makeLibrary(source: shaders, options: nil)

        func pipeline(
            _ vertex: String, _ fragment: String, _ format: MTLPixelFormat, samples: Int, depth: Bool
        ) throws -> any MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            descriptor.rasterSampleCount = samples
            let color = descriptor.colorAttachments[0]!
            color.pixelFormat = format
            // Colours are premultiplied throughout.
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .one
            color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            if depth { descriptor.depthAttachmentPixelFormat = .depth32Float }
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        func depthState(_ compare: MTLCompareFunction, writes: Bool) throws -> any MTLDepthStencilState {
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.depthCompareFunction = compare
            descriptor.isDepthWriteEnabled = writes
            guard let state = device.makeDepthStencilState(descriptor: descriptor) else {
                throw SetupError.noDevice
            }
            return state
        }
        return GPU(
            device: device, queue: queue,
            paper: try pipeline("paperVertex", "paperFragment", pixelFormat, samples: samples, depth: true),
            silhouette: try pipeline("paperVertex", "silhouetteFragment", .r8Unorm, samples: 1, depth: false),
            shadow: try pipeline("shadowVertex", "shadowFragment", pixelFormat, samples: samples, depth: true),
            depth: try depthState(.less, writes: true),
            noDepth: try depthState(.always, writes: false)
        )
    }

    /// Kept as source because SwiftPM's command-line build does not compile .metal files.
    private static let shaders = """
    #include <metal_stdlib>
    using namespace metal;

    struct Frame {
        float2 canvas; float2 centre; float2 window; float2 origin;
        float eye; float reach; float4 paper; float lineWidth;
    };
    struct Panel {
        float4x4 transform; float4 lines[4]; float4 lineOpacity;
        float frontShade; float backShade;
    };
    struct Point { float4 position [[position]]; float2 paper; };

    vertex Point paperVertex(uint id [[vertex_id]], const device float2 *points [[buffer(0)]],
                             constant Frame &frame [[buffer(1)]], constant Panel &panel [[buffer(2)]]) {
        float2 paper = points[id];
        float4 p = panel.transform * float4(paper, 0, 1);
        float w = 1 - p.z / frame.eye;
        Point out;
        // The stage's offset acts on the picture after perspective.
        out.position.xy = (2 * frame.centre / frame.canvas - 1) * w + 2 * p.xy / frame.canvas;
        out.position.z = 0.5 - 0.5 * p.z / frame.reach;
        out.position.w = w;
        out.paper = paper;
        return out;
    }

    constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(8));

    static float4 windowPixel(float2 paper, constant Frame &frame, texture2d<float> picture) {
        return picture.sample(smooth, frame.origin + float2(paper.x, -paper.y) / frame.window);
    }

    static float line(float2 paper, float4 line, float width) {
        float2 from = paper - line.xy;
        float away = abs(from.x * line.w - from.y * line.z);
        float soft = max(fwidth(away), 1e-4);
        return 1 - smoothstep(width * 0.5 - soft * 0.5, width * 0.5 + soft * 0.5, away);
    }

    fragment float4 paperFragment(Point in [[stage_in]], bool isFront [[front_facing]],
                                  constant Frame &frame [[buffer(1)]], constant Panel &panel [[buffer(2)]],
                                  texture2d<float> picture [[texture(0)]]) {
        float4 pixel = windowPixel(in.paper, frame, picture);
        float ink = 0;
        for (int i = 0; i < 4; i++) {
            ink = max(ink, line(in.paper, panel.lines[i], frame.lineWidth) * panel.lineOpacity[i]);
        }
        if (pixel.a < 0.004) discard_fragment();
        // The back is blank, but keeps the window's outline.
        float3 colour = isFront ? pixel.rgb : frame.paper.rgb * pixel.a;
        float shade = isFront ? panel.frontShade : panel.backShade;
        colour = mix(colour, float3(8, 13, 31) / 255 * pixel.a, shade);
        colour = mix(colour, float3(20, 26, 46) / 255 * pixel.a, ink);
        return float4(colour, pixel.a);
    }

    fragment float4 silhouetteFragment(Point in [[stage_in]], constant Frame &frame [[buffer(1)]],
                                       texture2d<float> picture [[texture(0)]]) {
        return float4(windowPixel(in.paper, frame, picture).a);
    }

    struct ShadowPoint { float4 position [[position]]; float2 uv; };

    vertex ShadowPoint shadowVertex(uint id [[vertex_id]]) {
        float2 corner = float2((id << 1) & 2, id & 2);
        ShadowPoint out;
        out.position = float4(corner * 2 - 1, 0.5, 1);
        out.uv = float2(corner.x, 1 - corner.y);
        return out;
    }

    fragment float4 shadowFragment(ShadowPoint in [[stage_in]], constant float &opacity [[buffer(0)]],
                                   texture2d<float> shadow [[texture(0)]]) {
        float alpha = shadow.sample(smooth, in.uv).r * opacity;
        return float4(float3(15, 20, 36) / 255 * alpha, alpha);
    }
    """
}
