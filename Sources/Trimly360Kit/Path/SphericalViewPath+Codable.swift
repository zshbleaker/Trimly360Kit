//
//  SphericalViewPath+Codable.swift
//  Trimly360Kit
//
//  The stored form of a view path. A constant path is written exactly as a
//  `SphericalView` — `{yawDegrees, pitchDegrees, fovDegrees}` — so a still view
//  stays small, and a record that holds only a view decodes as the constant path
//  of it. Only a moving path writes its keys:
//
//      {"keys": [{"t": 1.5, "yaw": 12.35, "pitch": -7.89, "fov": 63.21}, …]}
//
//  with `"hold": true` on a key that holds (the last one always does). The
//  views are already on the 0.01° grid. A time is read as stored, whatever its
//  precision.
//

import Foundation

nonisolated extension SphericalViewPath: Codable {
    private enum CodingKeys: String, CodingKey {
        case keys
    }

    private enum KeyCodingKeys: String, CodingKey {
        case time = "t", yaw, pitch, fov, hold
    }

    /// Decodes a stored path, or a stored ``SphericalView`` as the constant path of
    /// it.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard container.contains(.keys) else {
            self.init(try SphericalView(from: decoder))
            return
        }
        var list = try container.nestedUnkeyedContainer(forKey: .keys)
        var keys: [Key] = []
        while !list.isAtEnd {
            let key = try list.nestedContainer(keyedBy: KeyCodingKeys.self)
            let view = SphericalView(
                yawDegrees: try key.decodeIfPresent(Double.self, forKey: .yaw) ?? 0,
                pitchDegrees: try key.decodeIfPresent(Double.self, forKey: .pitch) ?? 0,
                fovDegrees: try key.decodeIfPresent(Double.self, forKey: .fov) ?? SphericalView.defaultFOV
            )
            let holds = try key.decodeIfPresent(Bool.self, forKey: .hold) ?? false
            keys.append(Key(time: try key.decode(Double.self, forKey: .time), view: view, easesToNext: !holds))
        }
        guard let path = SphericalViewPath(keys: keys) else {
            throw DecodingError.dataCorruptedError(forKey: .keys, in: container, debugDescription: "A view path needs a key at a finite time.")
        }
        self = path
    }

    public func encode(to encoder: any Encoder) throws {
        guard !isConstant else {
            try keys[0].view.encode(to: encoder)
            return
        }
        var container = encoder.container(keyedBy: CodingKeys.self)
        var list = container.nestedUnkeyedContainer(forKey: .keys)
        for key in keys {
            var entry = list.nestedContainer(keyedBy: KeyCodingKeys.self)
            try entry.encode(key.time, forKey: .time)
            try entry.encode(key.view.yawDegrees, forKey: .yaw)
            try entry.encode(key.view.pitchDegrees, forKey: .pitch)
            try entry.encode(key.view.fovDegrees, forKey: .fov)
            if !key.easesToNext { try entry.encode(true, forKey: .hold) }
        }
    }
}
