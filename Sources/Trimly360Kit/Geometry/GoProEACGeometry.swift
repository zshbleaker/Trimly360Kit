//
//  GoProEACGeometry.swift
//  Trimly360Kit
//
//  The raw .360 videos of the GoPro MAX and MAX 2: two video tracks of
//  equi-angular cube map (EAC) faces, three faces per track. Each track is
//  W × H with faces of F = H pixels: a split face, the whole middle face,
//  then another split face, the two halves of a split face sharing
//  (W − 3H) / 2 columns of overlap that blend into each other. The first
//  track holds the left, front and right faces, the second the bottom, back
//  and top ones. No calibration: the geometry comes from the size of the
//  tracks, and one direction of gravity levels its frame. The face table and
//  the sampling formulas are ported from max2-reframe-resolve `proto/eac.py`
//  (MIT, Copyright (c) 2026 Sean McConnachie) through raw360-formats
//  `lib/src/gopro_eac.dart` (MIT). See THIRD_PARTY_NOTICES.md.
//

import Foundation

/// Where the six cube faces of a GoPro MAX or MAX 2 recording lie in its two
/// video tracks, and how the camera was tilted when it started.
///
/// Each track is `trackWidth` × `trackHeight` pixels and holds three faces from
/// left to right: a split face in two halves, the middle face in one piece, and
/// another split face. The two halves of a split face repeat ``overlap`` columns.
/// The first track has the left, front and right faces, the second the bottom,
/// back and top ones.
///
/// The faces are equi-angular (a column is an equal step of angle, not of its
/// tangent), and each is turned its own way. ``SphericalSampler`` has all of it
/// worked out for one direction at a time.
public nonisolated struct GoProEACGeometry: Codable, Hashable, Sendable {
    /// The width of each of the two tracks, in pixels.
    public let trackWidth: Int
    /// The height of each of the two tracks, in pixels.
    public let trackHeight: Int
    /// The direction of gravity at the start of the recording in the face-table
    /// frame (x right, y up, z forward), unit length; nil when the first packets
    /// of telemetry have none. The gravity of every later frame is telemetry
    /// (``SphericalMotionData/gravity``).
    public internal(set) var startDown: Vec3?

    init(trackWidth: Int, trackHeight: Int, startDown: Vec3? = nil) {
        self.trackWidth = trackWidth
        self.trackHeight = trackHeight
        self.startDown = startDown
    }

    /// The key under which an older encoding kept the whole timeline, and the
    /// part of it read back: its samples' gravity, normalized and in time order.
    private enum LegacyKeys: String, CodingKey { case gravity }
    private struct LegacyTimeline: Decodable {
        struct Sample: Decodable { var down: Vec3 }
        var samples: [Sample]
    }

    /// Also decodes an older encoding, which held a whole gravity timeline: its
    /// first sample is the start the probe reads, so such a record equals a
    /// fresh probe's. (When the first gpmd packets had no usable GRAV, the
    /// timeline's first sample may be a later packet's.)
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        trackWidth = try values.decode(Int.self, forKey: .trackWidth)
        trackHeight = try values.decode(Int.self, forKey: .trackHeight)
        if let start = try values.decodeIfPresent(Vec3.self, forKey: .startDown) {
            startDown = start
        } else {
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            startDown = try legacy.decodeIfPresent(LegacyTimeline.self, forKey: .gravity)?.samples.first?.down
        }
    }

    /// The side of a face in pixels: 1344 on the MAX, 1920 on the MAX 2.
    public var face: Int { trackHeight }
    /// Columns of a track beyond its three faces: the overlaps of its two split faces.
    var extra: Int { trackWidth - 3 * trackHeight }
    /// The columns a split face repeats in its two halves: 32, 64 or 96. They
    /// blend into each other linearly.
    public var overlap: Int { extra / 2 }
    /// The width of each half of a split face, its part of the overlap included.
    public var half: Int { face / 2 + extra / 4 }
    /// The column where the middle face starts.
    public var middle: Int { 2 * half }
    /// The column where the second split face starts.
    public var right: Int { middle + face }

    /// Whether tracks of `width` × `height` have this layout: W ≥ 3H, W − 3H
    /// a multiple of 4 and at most 256, H even and positive. 4096 × 1344
    /// (MAX), 5888 × 1920 and 5952 × 1920 (MAX 2, 8 and 10 bit) fit;
    /// 3840 × 3840 and 5760 × 2880 do not.
    static func fits(width: Int, height: Int) -> Bool {
        guard height > 0, height % 2 == 0 else { return false }
        let extra = width - 3 * height
        return extra >= 0 && extra % 4 == 0 && extra <= 256
    }

    /// The geometry of the first two video tracks (moov order, never by
    /// stream index: audio and data tracks sit between them) when they have
    /// the same size and it fits; nil otherwise.
    static func geometry(trackSizes: [(width: Int, height: Int)]) -> GoProEACGeometry? {
        guard trackSizes.count >= 2 else { return nil }
        let first = trackSizes[0], second = trackSizes[1]
        guard first.width == second.width, first.height == second.height, fits(width: first.width, height: first.height) else { return nil }
        return GoProEACGeometry(trackWidth: first.width, trackHeight: first.height)
    }

    /// The camera, for display: "GoPro MAX" for faces of 1344, "GoPro MAX 2" for 1920, else "GoPro".
    var cameraName: String {
        switch face {
        case 1344: "GoPro MAX"
        case 1920: "GoPro MAX 2"
        default: "GoPro"
        }
    }

    /// The rotation from the view frame (x right, y down, z forward) to the
    /// camera frame of the face table (x right, y up, z forward): on both MAX
    /// models only the y axis is flipped. This is the nominal frame, for a
    /// recording without gravity.
    static let nominalViewToCamera = Mat3([1, 0, 0, 0, -1, 0, 0, 0, 1])

    /// The rotation from the view (x right, y down, z forward) to the face-table
    /// frame (x right, y up, z forward), levelled by ``startDown``. Its
    /// determinant is −1.
    ///
    /// It holds for every frame as long as the telemetry has not been read. With
    /// it, each frame has a rotation of its own
    /// (``GoProGravityTimeline/viewToCamera(at:)``), which at time zero is this
    /// same matrix.
    public var viewToCamera: Mat3 {
        startDown.flatMap(Self.levelledFrame(down:)) ?? Self.nominalViewToCamera
    }

    /// Put yaw around gravity, not the camera's tilted vertical axis. Keep
    /// the camera's front projected onto the horizon; this levels pitch/roll
    /// without locking heading. EAC's y is up, so this frame has determinant -1.
    /// `down` is a unit vector in the face-table frame. The levelling of one
    /// pose: the layout's first frame, the timeline's first frame, and every
    /// frame of it whose front is well off vertical (`HorizonHeadings`).
    static func levelledFrame(down: Vec3) -> Mat3? {
        func level(_ axis: Vec3) -> Vec3? {
            SphericalMath.normalized(axis - down * (axis * down).sum())
        }
        guard let forward = level(Vec3(0, 0, 1)) ?? level(Vec3(1, 0, 0)) else { return nil }
        return frame(down: down, forward: forward)
    }

    /// The EAC view frame (y up, determinant −1) with down `down` and forward
    /// `forward`, both unit and perpendicular.
    static func frame(down: Vec3, forward: Vec3) -> Mat3 {
        let right = Vec3(
            forward.y * down.z - forward.z * down.y,
            forward.z * down.x - forward.x * down.z,
            forward.x * down.y - forward.y * down.x
        )
        return Mat3(columns: right, down, forward)
    }

    /// A face of the EAC layout: the track that holds it (`texture`), its
    /// slot in the track (0 left split, 1 whole middle, 2 right split), and
    /// its axes in the camera frame (x right, y up, z forward): the direction
    /// it faces, then the directions of its columns and its rows.
    nonisolated struct Face: Hashable, Sendable {
        let texture: Int
        let slot: Int
        let forward: Vec3
        let right: Vec3
        let down: Vec3
    }

    /// The faces of max2-reframe-resolve proto/eac.py: left, front, right;
    /// bottom, back, top.
    static let faces: [Face] = [
        Face(texture: 0, slot: 0, forward: Vec3(-1, 0, 0), right: Vec3(0, 0, 1), down: Vec3(0, -1, 0)),
        Face(texture: 0, slot: 1, forward: Vec3(0, 0, 1), right: Vec3(1, 0, 0), down: Vec3(0, -1, 0)),
        Face(texture: 0, slot: 2, forward: Vec3(1, 0, 0), right: Vec3(0, 0, -1), down: Vec3(0, -1, 0)),
        Face(texture: 1, slot: 0, forward: Vec3(0, -1, 0), right: Vec3(0, 0, -1), down: Vec3(-1, 0, 0)),
        Face(texture: 1, slot: 1, forward: Vec3(0, 0, -1), right: Vec3(0, 1, 0), down: Vec3(-1, 0, 0)),
        Face(texture: 1, slot: 2, forward: Vec3(0, 1, 0), right: Vec3(0, 0, 1), down: Vec3(-1, 0, 0)),
    ]

    /// What the two tracks give to the view direction `direction` (unit or
    /// not), turned into the camera frame by `viewToCamera`: one sample of
    /// the whole middle face, or one or two of a split face, the overlap of
    /// its two halves blended linearly. Pixel centres at half pixels; samples
    /// of weight 0 are left out. `col = (atan(dot(c, columns) / dot(c,
    /// forward)) · 4/π + 1) / 2 · F`, the same for the row.
    func samples(viewToCamera: Mat3, direction: Vec3) -> [RawSample] {
        let c = viewToCamera.apply(direction)
        // The face the direction points at the most; the first in table order on a tie
        var best = -Double.infinity
        var face = Self.faces[0]
        for candidate in Self.faces {
            let along = (c * candidate.forward).sum()
            if along > best {
                best = along
                face = candidate
            }
        }
        guard best > 0 else { return [] }
        let f = Double(self.face)
        let half = Double(self.half)
        let col = (atan((c * face.right).sum() / best) * 4 / .pi + 1) / 2 * f
        let row = (atan((c * face.down).sum() / best) * 4 / .pi + 1) / 2 * f
        let y = min(max(row, 0.5), f - 0.5)
        if face.slot == 1 {
            let middle = Double(self.middle)
            return [RawSample(texture: face.texture, x: min(max(middle + col, middle + 0.5), middle + f - 0.5), y: y, weight: 1)]
        }
        let base = face.slot == 0 ? 0.0 : Double(right)
        let wb = overlap > 0 ? min(max((col - 0.5 - (f - half)) / Double(overlap), 0), 1) : (col >= half ? 1.0 : 0.0)
        let xa = min(max(base + col, base + 0.5), base + half - 0.5)
        let xb = min(max(base + half + col - (f - half), base + half + 0.5), base + 2 * half - 0.5)
        var samples: [RawSample] = []
        if wb < 1 { samples.append(RawSample(texture: face.texture, x: xa, y: y, weight: 1 - wb)) }
        if wb > 0 { samples.append(RawSample(texture: face.texture, x: xb, y: y, weight: wb)) }
        return samples
    }
}
