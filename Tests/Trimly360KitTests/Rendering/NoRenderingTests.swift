//
//  NoRenderingTests.swift
//  Trimly360KitTests
//
//  Reading a file is not rendering one: whoever only inspects files must not pay
//  for a Core Image context or a compiled kernel, and must not need a GPU. Both
//  are watched in a process of its own, where nothing else has made any.
//

#if os(macOS)
@_spi(Trimly360Kit) import TrimlyMediaKit
import CoreImage
import Darwin
import Foundation
import ObjectiveC
import Synchronization
import Testing
@testable import Trimly360Kit

/// Notes when Core Image makes a context, or compiles Metal source. For a process
/// of its own: it changes `CIContext` and `CIKernel` for good.
private nonisolated enum CoreImageWatch {
    static let contexts = Mutex(0)
    static let compilations = Mutex(0)

    static func start() throws {
        let context: AnyClass = try #require(object_getClass(CIContext.self))
        let zone = NSSelectorFromString("allocWithZone:")
        typealias Allocate = @convention(c) (AnyObject, Selector, OpaquePointer?) -> Unmanaged<AnyObject>?
        let inherited = try #require(class_getInstanceMethod(context, zone))
        let allocate = unsafeBitCast(method_getImplementation(inherited), to: Allocate.self)
        let counting: @convention(block) (AnyObject, OpaquePointer?) -> Unmanaged<AnyObject>? = { type, memory in
            contexts.withLock { $0 += 1 }
            return allocate(type, zone, memory)
        }
        class_replaceMethod(context, zone, imp_implementationWithBlock(counting), method_getTypeEncoding(inherited))

        let kernel: AnyClass = try #require(object_getClass(CIKernel.self))
        let compile = NSSelectorFromString("kernelsWithMetalString:error:")
        typealias Compile = @convention(c) (AnyObject, Selector, NSString, UnsafeMutableRawPointer?) -> Unmanaged<AnyObject>?
        let original = try #require(class_getInstanceMethod(kernel, compile))
        let compiled = unsafeBitCast(method_getImplementation(original), to: Compile.self)
        let watched: @convention(block) (AnyObject, NSString, UnsafeMutableRawPointer?) -> Unmanaged<AnyObject>? = { type, source, error in
            compilations.withLock { $0 += 1 }
            return compiled(type, compile, source, error)
        }
        method_setImplementation(original, imp_implementationWithBlock(watched))
    }

    static var counts: [Int] { [contexts.withLock { $0 }, compilations.withLock { $0 }] }
}

@Suite("Reading without rendering")
struct NoRenderingTests {
    /// A process that a test starts is launched without the sanitizer's runtime in
    /// front, and stops at once.
    private static let isSanitized: Bool = {
        let everywhere = UnsafeMutableRawPointer(bitPattern: -2)
        return dlsym(everywhere, "__asan_init") != nil || dlsym(everywhere, "__tsan_init") != nil
    }()

    @Test(
        "inspecting and opening a file, and reading its telemetry, make no context and compile no kernel",
        .disabled(if: isSanitized, "A process of its own does not start under a sanitizer.")
    )
    func readingOnly() async {
        await #expect(processExitsWith: .success) {
            try CoreImageWatch.start()
            let files = [("insv", PlayableMovie.insta360()), ("osv", PlayableMovie.dji()), ("360", PlayableMovie.goPro())]
            for (ext, data) in files {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("trimly360-\(UUID().uuidString).\(ext)")
                try data.write(to: url)
                defer { try? FileManager.default.removeItem(at: url) }
                let video = try await SphericalVideo.open(url)
                let layout = try #require(video.inspection.layout)
                _ = try await video.loadMotion()
                #expect(try #require(video.inspection.request).inspect(reading: MediaDataSource(data)).layout == layout)
                #expect(!layout.geometry.viewToInputs.isEmpty)
            }
            #expect(CoreImageWatch.counts == [0, 0])

            // The watch does see them.
            _ = SphericalContexts.context(output: CGColorSpace.sRGB, memoryTarget: SphericalRenderMemory.floorMegabytes)
            _ = SphericalKernel.isAvailable
            #expect(CoreImageWatch.counts[0] > 0)
            #expect(CoreImageWatch.counts[1] > 0)
        }
    }
}
#endif
