//
//  SphericalLensFrames.swift
//  Trimly360Kit
//
//  The lens frames of one composition time, as they pass from the compositor to
//  whoever draws them, and the hand-over itself. A preview that draws its frames when
//  they are shown takes them here (`SphericalPreviewFrames`); the stitch knows it only
//  by this protocol, and draws itself whatever is not taken.
//

import CoreImage
import CoreVideo
import Foundation

/// The lens frames of one composition time, and how to draw them.
///
/// Safety: `lenses` holds non-Sendable `CVPixelBuffer`s; the value is immutable, and
/// whoever it is handed to only reads them.
nonisolated struct SphericalLensFrames: @unchecked Sendable {
    /// Composition time.
    let seconds: Double
    /// One per kernel texture, in the kernel's order (a side-by-side frame twice); nil
    /// for a lens that sent nothing.
    let lenses: [CVPixelBuffer?]
    let recipe: SphericalFrameRecipe
    /// Seconds per frame of the composition (its `frameDuration`); nil when not known.
    var frameInterval: Double? = nil

    /// How finely these lens frames resolve the sphere where they do best; nil without
    /// any.
    var sourcePixelsPerRadian: Double? {
        lenses.lazy.compactMap { $0 }.first.map {
            recipe.parameters.sourcePixelsPerRadian(textureWidth: Double(CVPixelBufferGetWidth($0)))
        }
    }
}

/// The images a recipe stitches one frame from: the lens frames as the
/// decoder delivered them, or the copy `SphericalFrameRecipe.prepare` made
/// of them in the working space.
///
/// Safety: `CVPixelBuffer` is not Sendable, but the value is immutable and is
/// only read on the one queue that draws with it.
nonisolated struct SphericalLensTextures: @unchecked Sendable {
    /// One per kernel texture, in the kernel's order.
    let textures: [CIImage]
    /// The first lens the decoder delivered: the colour an output without tags
    /// of its own takes.
    let delivered: CVPixelBuffer
    /// The space the decoder delivered the lens frames in, which the caller's step is told.
    let sourceSpace: CGColorSpace?
    /// The delivered lens frame's width, which supersampling measures against.
    let sourceWidth: CGFloat
}

/// Someone who may draw the frames of a composition in its place. Every member is
/// called on the compositor's render queue.
///
/// Only a composition that draws the viewport of a view has one: that is what is drawn
/// from the lens frames later.
nonisolated protocol SphericalLensFrameReceiver: AnyObject, Sendable {
    /// Takes the lens frames of a request, to draw them when their time is shown. False:
    /// nothing is kept, and the compositor draws the request. One call decides, so that
    /// no request is answered with a placeholder nobody draws.
    func put(_ frame: SphericalLensFrames) -> Bool

    /// Marks `buffer`, which is black, as the answer to requests whose lens frames were
    /// taken.
    static func markPlaceholder(_ buffer: CVPixelBuffer)
    /// `buffer`, marked before, answers a request. It is known by identity too, should
    /// its mark be dropped on the way.
    func registerPlaceholder(_ buffer: CVPixelBuffer)

    /// How the compositor draws `frame`, which was not taken. `size` is the size this
    /// asked for with the frame before; it is forgotten when the render context changes.
    func composedPicture(of frame: SphericalLensFrames, after size: RenderSize?) -> SphericalComposedPicture
    /// The compositor drew the frame of `seconds` as `picture` into `buffer`, which it
    /// now hands to the player.
    func noteComposed(_ buffer: CVPixelBuffer, as picture: SphericalComposedPicture, at seconds: Double)
}

/// What the compositor draws of a frame that its receiver did not take.
nonisolated struct SphericalComposedPicture: Sendable {
    /// Where it is drawn; nil: where the composition draws its frames.
    var target: (any SphericalFrameTarget)?
    /// The size it is drawn at; nil: the composition's.
    var size: RenderSize?
    /// Whether to stitch from halves of large fisheye lens frames
    /// (`SphericalFrameRecipe.textures`).
    var halvesLargeFisheyes = false
}
