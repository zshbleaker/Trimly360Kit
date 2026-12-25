//
//  SphericalFrameRecipe.swift
//  Trimly360Kit
//
//  How one composition turns lens frames into a picture: the stitch, the
//  caller's processing, and the buffer's colour tags. `SphericalCompositor`
//  runs it when it is asked for a frame (export, stills, a preview nothing
//  draws itself), and a 360° player surface runs the same recipe at display
//  time on the lens frames the compositor handed to it
//  (`SphericalLensFrameReceiver`) — one drawing routine, so the two cannot
//  disagree about a pixel.
//
//  Where the picture looks is not its business: a `SphericalFrameTarget` calls
//  one of the two ways to draw below, one picture or several side by side.
//

import AVFoundation
import CoreImage
import CoreVideo
import Foundation

nonisolated struct SphericalFrameRecipe: Sendable {
    let parameters: SphericalKernelParameters
    /// The colour of the output, and the caller's step for every frame.
    let configuration: SphericalRenderConfiguration
    /// Renders larger and shrinks with Lanczos where the source is finer than
    /// the output (`SphericalSupersampling`): stills and exports. The player leaves it off — its viewport is at about the
    /// source's own resolution at the default zoom, and it draws every frame
    /// on the display's clock.
    var supersamples = false

    var context: CIContext { configuration.context }

    /// Half-float output (`SphericalCompositor.compositorClass`).
    var rendersDeep: Bool { configuration.rendersHalfFloat }

    /// The caller's step on a stitched picture.
    private func processed(_ stitched: CIImage, deliveredIn space: CGColorSpace?) -> CIImage {
        configuration.process?(stitched, space) ?? stitched
    }

    /// Draws the frame of `seconds` on `target`, from `lenses`: one per kernel
    /// texture, in the kernel's order, nil for a lens that sent nothing. No lens
    /// at all is a black frame, whatever the target.
    func render(
        _ lenses: [CVPixelBuffer?],
        on target: any SphericalFrameTarget,
        through view: any SphericalViewSource,
        at seconds: Double,
        halvingLargeFisheyes: Bool = false,
        into output: CVPixelBuffer
    ) throws {
        guard let textures = textures(of: lenses, halvingLargeFisheyes: halvingLargeFisheyes) else {
            renderBlack(into: output)
            return
        }
        try target.draw(textures, with: self, through: view, at: seconds, into: output)
    }

    /// The same for one picture through `projection`.
    func render(
        _ lenses: [CVPixelBuffer?],
        through projection: SphericalOutputProjection,
        at seconds: Double,
        motion: SphericalMotionCorrection? = nil,
        halvingLargeFisheyes: Bool = false,
        into output: CVPixelBuffer
    ) throws {
        guard let textures = textures(of: lenses, halvingLargeFisheyes: halvingLargeFisheyes) else {
            renderBlack(into: output)
            return
        }
        try render(textures, through: projection, at: seconds, motion: motion, into: output)
    }

    /// A black frame with the output's own tags.
    func renderBlack(into output: CVPixelBuffer) {
        Self.tag(output, as: configuration.colorProperties, source: nil)
        let bounds = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(output), height: CVPixelBufferGetHeight(output))
        let space = colorSpace(of: output)
        context.render(CIImage.black.cropped(to: bounds), to: output, bounds: bounds, colorSpace: space)
    }

    /// The images to stitch `lenses` from: a missing lens black at the size of a
    /// present one, nil when none is present.
    ///
    /// `halvingLargeFisheyes` halves lens frames of `largeFisheyePixels` and more on
    /// each side, for a device whose memory or GPU cannot follow the whole ones: a
    /// quarter of the memory, and enough for a 1080p viewport. Never where the
    /// output is supersampled, which is there to use all of the source.
    func textures(of lenses: [CVPixelBuffer?], halvingLargeFisheyes: Bool = false) -> SphericalLensTextures? {
        guard let delivered = lenses.lazy.compactMap({ $0 }).first else { return nil }
        let present = CIImage(cvPixelBuffer: delivered)
        var images = lenses.map { lens -> CIImage in
            if let lens { return CIImage(cvPixelBuffer: lens) }
            return CIImage.black.cropped(to: present.extent)
        }
        // The stitch can sample anywhere in both lenses. Materialize the
        // smaller textures before the kernel, whose sampler.size() must see
        // the scaled dimensions for calibrated coordinates to stay aligned.
        if halvingLargeFisheyes, !supersamples, parameters.kind == .fisheye,
           present.extent.width >= Self.largeFisheyePixels, present.extent.height >= Self.largeFisheyePixels {
            images = images.map {
                $0.transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))
                    .insertingIntermediate(cache: false)
            }
        }
        return SphericalLensTextures(
            textures: images, delivered: delivered,
            sourceSpace: present.colorSpace, sourceWidth: images[0].extent.width
        )
    }

    /// The side from which a fisheye lens frame is large.
    static var largeFisheyePixels: CGFloat { 3840 }

    /// `render` from images already made of the lens frames — the lens
    /// frames themselves, or the copy `prepare` converted — through `projection`
    /// into `output`, processed and tagged as `configuration` says. `seconds` is
    /// source composition time (GoPro gravity and `motion` follow it).
    func render(
        _ lenses: SphericalLensTextures,
        through projection: SphericalOutputProjection,
        at seconds: Double,
        motion: SphericalMotionCorrection? = nil,
        into output: CVPixelBuffer
    ) throws {
        Self.tag(output, as: configuration.colorProperties, source: lenses.delivered)
        let width = CVPixelBufferGetWidth(output)
        let height = CVPixelBufferGetHeight(output)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let space = colorSpace(of: output)
        let stitched = try picture(
            lenses.textures, sourceWidth: lenses.sourceWidth, through: projection,
            width: width, height: height, at: seconds, motion: motion
        )
        let developed = processed(stitched, deliveredIn: lenses.sourceSpace)
        context.render(developed.cropped(to: bounds), to: output, bounds: bounds, colorSpace: space)
    }

    /// `lenses` converted into the context's working space, each delivered
    /// lens once (a side-by-side frame names its buffer twice) into a
    /// half-float buffer `buffer` makes at the lens's size: what every
    /// `render` of these lens frames would convert again, done once for the
    /// draws of a paused frame (`SphericalLensReuse`). Stitched by `render`,
    /// the copy draws the lens frames' own picture. Nil with no lens to
    /// convert, or no buffer to convert into.
    func prepare(
        _ lenses: [CVPixelBuffer?],
        buffer: (_ width: Int, _ height: Int) -> CVPixelBuffer?
    ) throws -> SphericalLensTextures? {
        guard let delivered = lenses.lazy.compactMap({ $0 }).first else { return nil }
        let working = context.workingColorSpace ?? SphericalContexts.workingColorSpace
        let present = CIImage(cvPixelBuffer: delivered)
        var converted: [(lens: CVPixelBuffer, image: CIImage)] = []
        var tasks: [CIRenderTask] = []
        var textures: [CIImage] = []
        for lens in lenses {
            guard let lens else {
                textures.append(CIImage.black.cropped(to: present.extent))
                continue
            }
            if let done = converted.first(where: { $0.lens === lens }) {
                textures.append(done.image)
                continue
            }
            guard let target = buffer(CVPixelBufferGetWidth(lens), CVPixelBufferGetHeight(lens)) else { return nil }
            let destination = CIRenderDestination(pixelBuffer: target)
            destination.colorSpace = working
            // Values outside 0…1 (video-range super-whites, wide gamut in
            // extended sRGB) stay, as they do in the intermediate a direct
            // stitch samples.
            destination.isClamped = false
            tasks.append(try context.startTask(toRender: CIImage(cvPixelBuffer: lens), to: destination))
            let image = CIImage(cvPixelBuffer: target, options: [.colorSpace: working])
            converted.append((lens, image))
            textures.append(image)
        }
        for task in tasks { _ = try task.waitUntilCompleted() }
        return SphericalLensTextures(
            textures: textures, delivered: delivered, sourceSpace: present.colorSpace, sourceWidth: present.extent.width
        )
    }

    /// One picture of several in an output.
    struct Tile {
        let projection: SphericalOutputProjection
        /// Whole pixels of the output, origin at the bottom left (Core Image).
        let rect: CGRect
    }

    /// Stitches every one of `tiles` into its part of `output` from the same lens
    /// frames, and blanks the parts `black`, which no tile draws: a buffer from a
    /// pool keeps what it last held there. Each tile is the picture `render`
    /// draws through that projection alone at the tile's size, processed and
    /// tagged the same way.
    func render(
        _ lenses: SphericalLensTextures,
        tiles: [Tile],
        black: [CGRect] = [],
        at seconds: Double,
        motion: SphericalMotionCorrection? = nil,
        into output: CVPixelBuffer
    ) throws {
        Self.tag(output, as: configuration.colorProperties, source: lenses.delivered)
        // One render per tile, each exactly the picture `render` draws for
        // that view, placed at its tile. Not one graph of the pictures translated
        // and composited: measured on macOS 27.2, that renders the
        // untranslated bottom-left tile wrong once tiles are 1920 px, though
        // right at 320.
        let destination = CIRenderDestination(pixelBuffer: output)
        destination.colorSpace = colorSpace(of: output)
        var tasks: [CIRenderTask] = []
        for rect in black {
            let source = CGRect(origin: .zero, size: rect.size)
            tasks.append(try context.startTask(
                toRender: CIImage.black.cropped(to: source), from: source, to: destination, at: rect.origin
            ))
        }
        for tile in tiles {
            let source = CGRect(origin: .zero, size: tile.rect.size)
            let stitched = try picture(
                lenses.textures, sourceWidth: lenses.sourceWidth, through: tile.projection,
                width: Int(source.width), height: Int(source.height), at: seconds, motion: motion
            )
            let developed = processed(stitched, deliveredIn: lenses.sourceSpace).cropped(to: source)
            tasks.append(try context.startTask(toRender: developed, from: source, to: destination, at: tile.rect.origin))
        }
        for task in tasks { _ = try task.waitUntilCompleted() }
    }

    /// What a buffer to draw into is: 8-bit BGRA, or half-float for a deep or HDR
    /// output, the formats the compositor renders into.
    static func bufferAttributes(width: Int, height: Int, deep: Bool) -> [String: Any] {
        [
            kCVPixelBufferPixelFormatTypeKey as String: deep ? kCVPixelFormatType_64RGBAHalf : kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
        ]
    }

    /// The unprocessed stitch through `projection`, `width` × `height` with its
    /// origin at zero — supersampled and shrunk when `supersamples` says so.
    private func picture(
        _ textures: [CIImage],
        sourceWidth: CGFloat,
        through projection: SphericalOutputProjection,
        width: Int,
        height: Int,
        at seconds: Double,
        motion: SphericalMotionCorrection?
    ) throws -> CIImage {
        let factor = supersamples
            ? SphericalSupersampling.factor(
                sourcePixelsPerRadian: parameters.sourcePixelsPerRadian(textureWidth: sourceWidth),
                projection: projection, width: width, height: height
            )
            : 1
        let large = SphericalSupersampling.size(width: width, height: height, factor: factor)
        let stitched = try SphericalKernel.stitch(
            textures, parameters: parameters, projection: projection, width: large.width, height: large.height,
            at: seconds, motion: motion
        )
        guard large.width != width || large.height != height else { return stitched }
        return Self.shrunk(stitched, to: CGRect(x: 0, y: 0, width: width, height: height))
    }

    /// `image` (origin at zero) scaled down to fill `bounds` with a Lanczos
    /// filter. Edges are clamped first, so the filter's support never reads
    /// the transparent outside of the stitch into a dark rim.
    private static func shrunk(_ image: CIImage, to bounds: CGRect) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return image }
        let scaleY = bounds.height / extent.height
        let scaleX = bounds.width / extent.width
        let filter = CIFilter(name: "CILanczosScaleTransform")
        filter?.setValue(image.clampedToExtent(), forKey: kCIInputImageKey)
        filter?.setValue(scaleY, forKey: kCIInputScaleKey)
        filter?.setValue(scaleX / scaleY, forKey: kCIInputAspectRatioKey)
        return (filter?.outputImage ?? image.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY)))
            .cropped(to: bounds)
    }

    /// Colour tags a buffer can carry. Output buffers come from pools and are
    /// reused, so these are cleared before a frame is tagged: an HDR10
    /// frame's mastering display and light level must not outlive it into
    /// the SDR or log frame drawn next into the same buffer.
    static var colourAttachmentKeys: [CFString] {
        [
            kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey, kCVImageBufferYCbCrMatrixKey,
            kCVImageBufferLogTransferFunctionKey, kCVImageBufferGammaLevelKey, kCVImageBufferICCProfileKey,
            kCVImageBufferCGColorSpaceKey, kCVImageBufferMasteringDisplayColorVolumeKey,
            kCVImageBufferContentLightLevelInfoKey, kCVImageBufferAmbientViewingEnvironmentKey,
            kCVImageBufferChromaLocationTopFieldKey, kCVImageBufferChromaLocationBottomFieldKey,
        ]
    }

    /// What an output that keeps the source's tags takes from its lens frame:
    /// the colour, and nothing about the lens buffer's own shape — not the
    /// chroma siting of a 4:2:0 frame the RGB output is not, nor its clean
    /// aperture or pixel aspect. The matrix stays: a compositor's RGB output names the one its
    /// encoder converts with, as `AVVideoYCbCrMatrixKey` does for the others.
    static var carriedColourAttachmentKeys: [CFString] {
        [
            kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey, kCVImageBufferYCbCrMatrixKey,
            kCVImageBufferLogTransferFunctionKey, kCVImageBufferGammaLevelKey, kCVImageBufferICCProfileKey,
            kCVImageBufferMasteringDisplayColorVolumeKey, kCVImageBufferContentLightLevelInfoKey,
            kCVImageBufferAmbientViewingEnvironmentKey,
        ]
    }

    /// Tag the output as the composition declares it
    /// (`SphericalRenderConfiguration.colorProperties`); without properties
    /// (a log source left as it is) it takes the lens frame's colour. Either
    /// way the tags an earlier frame left on the recycled buffer go first.
    static func tag(_ output: CVPixelBuffer, as properties: [String: String]?, source: CVPixelBuffer?) {
        for key in colourAttachmentKeys { CVBufferRemoveAttachment(output, key) }
        guard let properties else {
            guard let source else { return }
            for key in carriedColourAttachmentKeys {
                var mode = CVAttachmentMode.shouldPropagate
                if let value = CVBufferCopyAttachment(source, key, &mode) {
                    CVBufferSetAttachment(output, key, value, mode)
                }
            }
            return
        }
        let keys: [(String, CFString)] = [
            (AVVideoColorPrimariesKey, kCVImageBufferColorPrimariesKey),
            (AVVideoTransferFunctionKey, kCVImageBufferTransferFunctionKey),
            (AVVideoYCbCrMatrixKey, kCVImageBufferYCbCrMatrixKey),
        ]
        for (property, attachment) in keys {
            if let value = properties[property] {
                CVBufferSetAttachment(output, attachment, value as CFString, .shouldPropagate)
            }
        }
    }

    /// The space to render into: the one the output's own tags describe — the
    /// space a decoder would read those code values in — else the configuration's.
    private func colorSpace(of output: CVPixelBuffer) -> CGColorSpace {
        if let attachments = CVBufferCopyAttachments(output, .shouldPropagate),
           let space = CVImageBufferCreateColorSpaceFromAttachments(attachments)?.takeRetainedValue() {
            return space
        }
        return configuration.outputColorSpace
    }
}
