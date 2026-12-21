import AppKit
import Metal
import simd

/// 一个区块的绘制指令。坐标统一用点，光晕、盘面和电池按原顺序合成。
struct PowerFlowFrame {
    struct Mark {
        var color: SIMD4<Float>
        var bounds: SIMD4<Float>
        var start: UInt32 = 0
        var count: UInt32 = 0
        var radius: Float
        var border: Float = 0
    }

    var marks: [Mark] = []
    var points: [SIMD2<Float>] = []
    var batches: [(start: Int, additive: Bool)] = []

    mutating func blend(additive: Bool) {
        if batches.last?.additive != additive { batches.append((marks.count, additive)) }
    }

    mutating func stroke(_ line: ArraySlice<CGPoint>, width: Double, color: SIMD4<Float>) {
        let start = points.count
        var low = SIMD2<Float>(repeating: .infinity)
        var high = -low
        for p in line {
            let v = SIMD2(Float(p.x), Float(p.y))
            low = simd_min(low, v)
            high = simd_max(high, v)
            points.append(v)
        }
        let radius = Float(width / 2)
        marks.append(Mark(color: color, bounds: SIMD4(lowHalf: low - radius, highHalf: high + radius),
                          start: UInt32(start), count: UInt32(line.count), radius: radius))
    }

    mutating func rect(_ rect: CGRect, radius: CGFloat, border: CGFloat = 0, color: SIMD4<Float>) {
        let bounds = SIMD4(Float(rect.minX), Float(rect.minY), Float(rect.maxX), Float(rect.maxY))
        marks.append(Mark(color: color, bounds: bounds, radius: Float(radius), border: Float(border)))
    }

    mutating func halo(_ p: CGPoint, _ radius: CGFloat, _ color: SIMD4<Float>) {
        rect(CGRect(x: p.x - radius, y: p.y - radius, width: 2 * radius, height: 2 * radius),
             radius: radius, border: -1, color: color)
    }
}

final class PowerFlowRenderer {
    static let shared = PowerFlowRenderer()
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let normal: MTLRenderPipelineState
    private let glow: MTLRenderPipelineState
    private var upload: (buffer: MTLBuffer, command: MTLCommandBuffer)?

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "powerVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "powerFragment")
        let color = descriptor.colorAttachments[0]!
        color.pixelFormat = .bgra8Unorm
        color.isBlendingEnabled = true
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let normal = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        color.destinationRGBBlendFactor = .one
        color.destinationAlphaBlendFactor = .one
        guard let glow = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        self.device = device
        self.queue = queue
        self.normal = normal
        self.glow = glow
    }

    func render(_ frame: PowerFlowFrame, into texture: MTLTexture, scale: CGFloat, originY: CGFloat) -> MTLCommandBuffer? {
        guard let command = queue.makeCommandBuffer() else { return nil }
        // 只有 GPU 用完的缓冲才能复写。两段数据合并上传，正常播放时不再逐帧分配。
        let offset = frame.marks.count * MemoryLayout<PowerFlowFrame.Mark>.stride
        let length = offset + frame.points.count * MemoryLayout<SIMD2<Float>>.stride
        let buffer: MTLBuffer
        if let upload, upload.command.status == .completed, upload.buffer.length >= length {
            buffer = upload.buffer
        } else {
            guard let next = device.makeBuffer(length: length * 2, options: .storageModeShared) else { return nil }
            buffer = next
        }
        frame.marks.withUnsafeBytes { buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        frame.points.withUnsafeBytes { buffer.contents().advanced(by: offset).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        upload = (buffer, command)
        let pass = MTLRenderPassDescriptor()
        let target = pass.colorAttachments[0]!
        target.texture = texture
        target.loadAction = .clear
        target.clearColor = MTLClearColorMake(0, 0, 0, 0)
        target.storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        var viewport = SIMD4(Float(texture.width) / Float(scale), Float(texture.height) / Float(scale),
                             Float(originY), 1 / Float(scale))
        encoder.setVertexBytes(&viewport, length: MemoryLayout.size(ofValue: viewport), index: 0)
        encoder.setVertexBuffer(buffer, offset: 0, index: 1)
        encoder.setFragmentBuffer(buffer, offset: 0, index: 1)
        encoder.setFragmentBuffer(buffer, offset: offset, index: 2)
        for (i, batch) in frame.batches.enumerated() {
            let end = i + 1 < frame.batches.count ? frame.batches[i + 1].start : frame.marks.count
            guard batch.start < end else { continue }
            encoder.setRenderPipelineState(batch.additive ? glow : normal)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                   instanceCount: end - batch.start, baseInstance: batch.start)
        }
        encoder.endEncoding()
        return command
    }
}

// 拖动预览和没有 Metal 设备的环境都需要普通位图，复用同一帧的轨迹和颜色。
extension PowerFlowFrame {
    func bitmap(width: Int, height: Int, scale: CGFloat, originY: CGFloat) -> CGImage? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: 0, y: -originY)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        var batch = 0
        for (i, m) in marks.enumerated() {
            while batch < batches.count, batches[batch].start == i {
                context.setBlendMode(batches[batch].additive ? .plusLighter : .normal)
                batch += 1
            }
            let color = CGColor(srgbRed: CGFloat(m.color.x), green: CGFloat(m.color.y), blue: CGFloat(m.color.z),
                                alpha: CGFloat(m.color.w))
            if m.count > 0 {
                let line = points[Int(m.start)..<Int(m.start + m.count)]
                context.addLines(between: line.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })
                context.setStrokeColor(color)
                context.setLineWidth(CGFloat(m.radius) * 2)
                context.strokePath()
                continue
            }
            let b = m.bounds
            let box = CGRect(x: CGFloat(b.x), y: CGFloat(b.y), width: CGFloat(b.z - b.x), height: CGFloat(b.w - b.y))
            let radius = CGFloat(m.radius)
            if m.border < 0 {
                let colors = [color, color.copy(alpha: color.alpha * 0.45)!, color.copy(alpha: 0)!]
                let gradient = CGGradient(colorsSpace: color.colorSpace, colors: colors as CFArray, locations: [0, 0.35, 1])!
                let center = CGPoint(x: box.midX, y: box.midY)
                context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
            } else {
                context.addPath(CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil))
                if m.border > 0 {
                    context.setLineWidth(CGFloat(m.border))
                    context.setStrokeColor(color)
                    context.strokePath()
                } else {
                    context.setFillColor(color)
                    context.fillPath()
                }
            }
        }
        return context.makeImage()
    }
}
