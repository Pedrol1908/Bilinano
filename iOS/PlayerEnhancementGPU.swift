// GPL-3.0 · Anime4KPipelineRenderer, MpvAnime4KShader and FboManager.
import Foundation
import CoreGraphics
import CoreImage
import CoreVideo
import Metal
import QuartzCore

// Owned by the player's serial rendering queue. Only one frame may be in
// flight. The Metal completion handler never touches the plan or player.
final class PlayerEnhancementGPU: @unchecked Sendable {
    private struct Geometry:Equatable {
        let width:Int
        let height:Int
        let outputWidth:Int
        let outputHeight:Int
        let fsr:Bool
        let quality:Bool
    }
    private struct Shape:Equatable {
        let width:Int
        let height:Int
        let format:MTLPixelFormat
        init(_ width:Int,_ height:Int,_ format:MTLPixelFormat = .rgba16Float) {
            self.width = width
            self.height = height
            self.format = format
        }
    }
    // Logical indices identify individual writes, including overwrites of
    // MAIN and STATSMAX. A nil output designates the current drawable.
    private struct Operation {
        let name:String
        let inputs:[Int]
        let output:Int?
    }
    private struct Step {
        let pipeline:MTLComputePipelineState
        let sources:[MTLTexture]
        let destination:MTLTexture?
        let sharpness:Bool
    }
    private struct Plan {
        let geometry:Geometry
        let native:MTLTexture
        let steps:[Step]
    }
    private let device:MTLDevice
    private let queue:MTLCommandQueue
    private let library:MTLLibrary
    private let context:CIContext
    private let colorSpace:CGColorSpace
    private let maximum = 16_384
    private var prepared:Plan?
    private var pipelines:[String:MTLComputePipelineState] = [:]

    init?(device:MTLDevice) {
        guard let queue = device.makeCommandQueue(),let library = device.makeDefaultLibrary(),
              let rgb = CGColorSpace(name:CGColorSpace.sRGB) else { return nil }
        self.device = device
        self.queue = queue
        self.library = library
        colorSpace = rgb
        context = CIContext(mtlCommandQueue:queue,options:[
            .cacheIntermediates:false,.workingColorSpace:rgb,
            .workingFormat:NSNumber(value:CIFormat.RGBAh.rawValue)
        ])
    }

    private func pipeline(_ name:String) -> MTLComputePipelineState? {
        if let cached = pipelines[name] { return cached }
        guard let function = library.makeFunction(name:name),
              let state = try? device.makeComputePipelineState(function:function) else { return nil }
        pipelines[name] = state
        return state
    }

    private func build(_ geometry:Geometry) -> Plan? {
        let w = geometry.width,h = geometry.height
        let ow = geometry.outputWidth,oh = geometry.outputHeight
        let native = PlayerEnhancement.input(width:w,height:h,maxTexture:maximum)
        var images = [Shape(native.width,native.height)]
        var operations:[Operation] = []
        if geometry.fsr {
            guard PlayerEnhancement.allowsFSR(width:w,height:h,outputWidth:ow,outputHeight:oh) else { return nil }
            let size = PlayerEnhancement.target(width:w,height:h,outputWidth:ow,outputHeight:oh,maxTexture:maximum)
            images.append(Shape(size.width,size.height))
            operations.append(Operation(name:"paiFSREasu",inputs:[0],output:1))
            operations.append(Operation(name:"paiFSRRcas",inputs:[1],output:nil))
        } else {
            var bindings = ["MAIN":0,"NATIVE":0]
            let passes = geometry.quality ? PlayerAnimePass.quality : PlayerAnimePass.efficiency
            for pass in passes {
                guard let main = bindings["MAIN"] else { return nil }
                let current = images[main]
                guard let size = pass.dimensions(width:current.width,height:current.height,
                                                 nativeWidth:native.width,nativeHeight:native.height,
                                                 outputWidth:ow,outputHeight:oh) else { continue }
                guard (1...maximum).contains(size.width),(1...maximum).contains(size.height),
                      !pass.inputs.isEmpty,pass.inputs.count <= 30 else { return nil }
                var inputs:[Int] = []
                for name in pass.inputs {
                    guard let index = bindings[name] else { return nil }
                    inputs.append(index)
                }
                let id = images.count
                let format:MTLPixelFormat = pass.components == 1 ? .r16Float : .rgba16Float
                images.append(Shape(size.width,size.height,format))
                operations.append(Operation(name:pass.function,inputs:inputs,output:id))
                bindings[pass.output] = id
            }
            guard let final = bindings["MAIN"],final != 0 else { return nil }
            operations.append(Operation(name:"paiEnhancementDisplay",inputs:[final],output:nil))
        }
        return allocate(geometry,images:images,operations:operations)
    }

    private func allocate(_ geometry:Geometry,images:[Shape],operations:[Operation]) -> Plan? {
        // A name can be replaced many times. Only recycle its previous
        // storage *after* the last reader of that particular version.
        var last = [Int](repeating:-1,count:images.count)
        for (index,operation) in operations.enumerated() {
            for input in operation.inputs { last[input] = index }
            if let output = operation.output { last[output] = index }
        }
        var shapes:[Shape] = []
        var expires:[Int] = []
        var slots = [Int](repeating:0,count:images.count)
        var birth = [Int](repeating:-1,count:images.count)
        for (index,operation) in operations.enumerated() {
            if let output = operation.output { birth[output] = index }
        }
        for id in images.indices {
            let shape = images[id]
            guard (1...maximum).contains(shape.width),(1...maximum).contains(shape.height) else { return nil }
            if let slot = shapes.indices.first(where:{ shapes[$0] == shape && expires[$0] < birth[id] }) {
                expires[slot] = last[id]
                slots[id] = slot
            } else {
                slots[id] = shapes.count
                shapes.append(shape)
                expires.append(last[id])
            }
        }
        // Avoid allocating part of a large CNN and discovering only at its
        // final layer that its live feature maps cannot fit on this device.
        let limit = min(ProcessInfo.processInfo.physicalMemory / 6,UInt64(768 * 1024 * 1024))
        var bytes:UInt64 = 0
        var descriptors:[MTLTextureDescriptor] = []
        for (slot,shape) in shapes.enumerated() {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:shape.format,
                width:shape.width,height:shape.height,mipmapped:false)
            descriptor.storageMode = .private
            descriptor.usage = slot == slots[0] ? [.shaderRead,.shaderWrite,.renderTarget] : [.shaderRead,.shaderWrite]
            let allocation = device.heapTextureSizeAndAlign(descriptor:descriptor)
            guard allocation.size > 0,UInt64(allocation.size) <= limit - bytes else { return nil }
            bytes += UInt64(allocation.size)
            descriptors.append(descriptor)
        }
        var textures:[MTLTexture] = []
        for descriptor in descriptors {
            guard let texture = device.makeTexture(descriptor:descriptor) else { return nil }
            textures.append(texture)
        }
        var steps:[Step] = []
        for operation in operations {
            guard let state = pipeline(operation.name) else { return nil }
            let sources = operation.inputs.map { textures[slots[$0]] }
            let destination = operation.output.map { textures[slots[$0]] }
            steps.append(Step(pipeline:state,sources:sources,destination:destination,
                              sharpness:operation.name == "paiFSRRcas"))
        }
        return Plan(geometry:geometry,native:textures[slots[0]],steps:steps)
    }

    private func encode(_ buffer:CVPixelBuffer,output:MTLTexture,config:PlayerEnhancement) -> MTLCommandBuffer? {
        let w = CVPixelBufferGetWidth(buffer),h = CVPixelBufferGetHeight(buffer)
        guard w > 0,h > 0,(1...maximum).contains(output.width),(1...maximum).contains(output.height),
              !output.isFramebufferOnly,output.pixelFormat == .bgra8Unorm,
              output.device.registryID == device.registryID else { return nil }
        let fsr = config.algorithm == .fsr
        let geometry = Geometry(width:w,height:h,outputWidth:output.width,outputHeight:output.height,
                                fsr:fsr,quality:!fsr && config.preset == .quality)
        if prepared?.geometry != geometry {
            // Drop all old layer references before requesting a new set.
            prepared = nil
            context.clearCaches()
            prepared = build(geometry)
        }
        guard let plan = prepared,let command = queue.makeCommandBuffer() else { return nil }
        let texture = plan.native
        let source = CIImage(cvPixelBuffer:buffer)
        let extent = source.extent
        guard !extent.isEmpty,!extent.isInfinite,!extent.isNull else { return nil }
        let bounds = CGRect(x:0,y:0,width:texture.width,height:texture.height)
        // Core Image reads the video matrix, transfer function and primaries
        // attached to the decoded frame. Convert once to nonlinear SDR RGB.
        let origin = source.transformed(by:CGAffineTransform(translationX:-extent.minX,y:-extent.minY))
        let scale = CGAffineTransform(scaleX:bounds.width/extent.width,y:bounds.height/extent.height)
        let frame = origin.clampedToExtent().transformed(by:scale).cropped(to:bounds)
            .applyingFilter("CIColorClamp",parameters:[
                "inputMinComponents":CIVector(x:0,y:0,z:0,w:1),
                "inputMaxComponents":CIVector(x:1,y:1,z:1,w:1)
            ])
        context.render(frame,to:texture,commandBuffer:command,bounds:bounds,colorSpace:colorSpace)
        var stops = config.rcasStops
        guard !fsr || stops.isFinite else { return nil }
        // Default serial encoders and tracked textures preserve write/read
        // dependencies when a slot is reused by a later CNN layer.
        for step in plan.steps {
            guard let encoder = command.makeComputeCommandEncoder() else { return nil }
            let pipeline = step.pipeline
            let target = step.destination ?? output
            encoder.setComputePipelineState(pipeline)
            for (index,source) in step.sources.enumerated() { encoder.setTexture(source,index:index) }
            encoder.setTexture(target,index:step.sources.count)
            if step.sharpness { encoder.setBytes(&stops,length:MemoryLayout<Float>.size,index:0) }
            let x = max(1,min(pipeline.threadExecutionWidth,pipeline.maxTotalThreadsPerThreadgroup))
            let y = max(1,min(8,pipeline.maxTotalThreadsPerThreadgroup / x))
            let groups = MTLSize(width:(target.width+x-1)/x,height:(target.height+y-1)/y,depth:1)
            encoder.dispatchThreadgroups(groups,threadsPerThreadgroup:MTLSize(width:x,height:y,depth:1))
            encoder.endEncoding()
        }
        return command
    }

    func draw(_ input:CVReadOnlyPixelBuffer,to drawable:CAMetalDrawable,config:PlayerEnhancement,
              completion:@escaping @Sendable (Bool)->Void) {
        let command:MTLCommandBuffer? = autoreleasepool {
            input.withUnsafeBuffer { encode($0,output:drawable.texture,config:config) }
        }
        guard let command else { completion(false); return }
        // Keep the source alive until the video conversion has finished.
        // Presentation belongs to the main-actor owner after its session check.
        command.addCompletedHandler { [input] finished in
            withExtendedLifetime(input) {
                completion(finished.status == .completed && finished.error == nil)
            }
        }
        command.commit()
    }
}
