import Foundation
import ARKit
import CoreImage
import ImageIO
import simd

/// One saved full-resolution photo with the camera data a splat trainer needs.
struct PhotoRecord {
    let name: String
    let width: Int
    let height: Int
    let fx: Float
    let fy: Float
    let cx: Float
    let cy: Float
    let transform: simd_float4x4     // camera -> world, ARKit axes (x right, y up, z back)
    let bytes: Int
}

enum PhotoWriter {
    private static let context = CIContext()

    /// Saves the frame's picture as a JPEG exactly as the sensor delivers it
    /// (landscape, no rotation), so it matches the camera intrinsics.
    static func save(frame: ARFrame, index: Int, folder: URL) -> PhotoRecord? {
        let image = CIImage(cvPixelBuffer: frame.capturedImage)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let options = [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.92]
        guard let data = context.jpegRepresentation(of: image, colorSpace: colorSpace, options: options) else {
            return nil
        }
        let name = String(format: "%05d.jpg", index)
        do {
            try data.write(to: folder.appendingPathComponent(name))
        } catch {
            return nil
        }
        let intrinsics = frame.camera.intrinsics
        let resolution = frame.camera.imageResolution
        return PhotoRecord(
            name: name,
            width: Int(resolution.width),
            height: Int(resolution.height),
            fx: intrinsics.columns.0.x,
            fy: intrinsics.columns.1.y,
            cx: intrinsics.columns.2.x,
            cy: intrinsics.columns.2.y,
            transform: frame.camera.transform,
            bytes: data.count
        )
    }
}

/// Writes the photo set in the two layouts splat trainers read:
/// COLMAP text files in sparse/0 and a nerfstudio transforms.json.
enum SplatDatasetWriter {
    static func write(records: [PhotoRecord], anchors: [ARMeshAnchor], to folder: URL) throws -> Int {
        guard !records.isEmpty else {
            throw MeshExportError(message: "No photos were taken.")
        }
        let sparse = folder.appendingPathComponent("sparse/0", isDirectory: true)
        try FileManager.default.createDirectory(at: sparse, withIntermediateDirectories: true)

        // COLMAP wants world -> camera with the camera looking along +z and y pointing down.
        let flip = simd_float4x4(diagonal: SIMD4<Float>(1, -1, -1, 1))

        var cameras = "# Camera list with one line of data per camera:\n# CAMERA_ID, MODEL, WIDTH, HEIGHT, PARAMS[]\n"
        var images = "# Image list with two lines of data per image:\n# IMAGE_ID, QW, QX, QY, QZ, TX, TY, TZ, CAMERA_ID, NAME\n# POINTS2D[] as (X, Y, POINT3D_ID)\n"
        var frames: [[String: Any]] = []

        for (i, record) in records.enumerated() {
            let id = i + 1
            cameras += "\(id) PINHOLE \(record.width) \(record.height) \(record.fx) \(record.fy) \(record.cx) \(record.cy)\n"

            let worldToCamera = (record.transform * flip).inverse
            let rotation = simd_float3x3(
                xyz(worldToCamera.columns.0),
                xyz(worldToCamera.columns.1),
                xyz(worldToCamera.columns.2)
            )
            let q = simd_quatf(rotation)
            let t = worldToCamera.columns.3
            images += "\(id) \(q.real) \(q.imag.x) \(q.imag.y) \(q.imag.z) \(t.x) \(t.y) \(t.z) \(id) \(record.name)\n\n"

            let m = record.transform
            let rows: [[Double]] = (0..<4).map { r in
                [Double(m.columns.0[r]), Double(m.columns.1[r]), Double(m.columns.2[r]), Double(m.columns.3[r])]
            }
            frames.append([
                "file_path": "images/\(record.name)",
                "w": record.width,
                "h": record.height,
                "fl_x": Double(record.fx),
                "fl_y": Double(record.fy),
                "cx": Double(record.cx),
                "cy": Double(record.cy),
                "transform_matrix": rows
            ])
        }

        // LiDAR surface points give the trainer a correct starting shape and real-world scale.
        var all: [SIMD3<Float>] = []
        for anchor in anchors {
            let source = anchor.geometry.vertices
            let pointer = source.buffer.contents().advanced(by: source.offset)
            let transform = anchor.transform
            for i in 0..<source.count {
                let p = MeshExporter.readVector(pointer, offset: i * source.stride)
                let world = transform * SIMD4<Float>(p.x, p.y, p.z, 1)
                all.append(SIMD3<Float>(world.x, world.y, world.z))
            }
        }
        let step = max(1, all.count / 300_000)
        var points = "# 3D point list with one line of data per point:\n# POINT3D_ID, X, Y, Z, R, G, B, ERROR, TRACK[] as (IMAGE_ID, POINT2D_IDX)\n"
        var pointCount = 0
        var index = 0
        while index < all.count {
            let p = all[index]
            pointCount += 1
            points += "\(pointCount) \(p.x) \(p.y) \(p.z) 128 128 128 0\n"
            index += step
        }

        try cameras.write(to: sparse.appendingPathComponent("cameras.txt"), atomically: true, encoding: .utf8)
        try images.write(to: sparse.appendingPathComponent("images.txt"), atomically: true, encoding: .utf8)
        try points.write(to: sparse.appendingPathComponent("points3D.txt"), atomically: true, encoding: .utf8)

        let json: [String: Any] = ["camera_model": "OPENCV", "frames": frames]
        let jsonData = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted])
        try jsonData.write(to: folder.appendingPathComponent("transforms.json"))

        return pointCount
    }

    private static func xyz(_ v: SIMD4<Float>) -> SIMD3<Float> {
        SIMD3<Float>(v.x, v.y, v.z)
    }
}
