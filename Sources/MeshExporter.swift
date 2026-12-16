import Foundation
import ARKit
import simd

/// A downscaled camera picture plus its depth map and camera position,
/// kept so mesh vertices can be coloured after the scan.
struct Keyframe {
    let view: simd_float4x4          // world -> camera
    let position: SIMD3<Float>       // camera position in the world
    let fx: Float                    // intrinsics, in pixels of the small image
    let fy: Float
    let cx: Float
    let cy: Float
    let width: Int
    let height: Int
    let rgb: [UInt8]                 // width * height * 3
    let depthWidth: Int
    let depthHeight: Int
    let depth: [Float32]             // metres along the camera axis
}

struct MeshExportError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum MeshExporter {
    /// Merges the LiDAR mesh pieces, colours every vertex from the keyframes that
    /// really see it, and writes a binary PLY (metres, Z up, per-vertex colour).
    static func export(anchors: [ARMeshAnchor], keyframes: [Keyframe], to url: URL) throws -> (vertices: Int, faces: Int) {
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var indices: [UInt32] = []

        for anchor in anchors {
            let geometry = anchor.geometry
            let transform = anchor.transform
            let base = UInt32(positions.count)

            let vertexSource = geometry.vertices
            let normalSource = geometry.normals
            let vertexPointer = vertexSource.buffer.contents().advanced(by: vertexSource.offset)
            let normalPointer = normalSource.buffer.contents().advanced(by: normalSource.offset)

            for i in 0..<vertexSource.count {
                let p = readVector(vertexPointer, offset: i * vertexSource.stride)
                let world = transform * SIMD4<Float>(p.x, p.y, p.z, 1)
                positions.append(SIMD3<Float>(world.x, world.y, world.z))

                let n = readVector(normalPointer, offset: i * normalSource.stride)
                let worldNormal = transform * SIMD4<Float>(n.x, n.y, n.z, 0)
                let direction = SIMD3<Float>(worldNormal.x, worldNormal.y, worldNormal.z)
                let length = simd_length(direction)
                normals.append(length > 0 ? direction / length : SIMD3<Float>(0, 1, 0))
            }

            let faces = geometry.faces
            let facePointer = faces.buffer.contents()
            let indexCount = faces.count * faces.indexCountPerPrimitive
            for i in 0..<indexCount {
                let index: UInt32
                if faces.bytesPerIndex == 2 {
                    index = UInt32(facePointer.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self))
                } else {
                    index = facePointer.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
                }
                indices.append(base + index)
            }
        }

        let vertexCount = positions.count
        let faceCount = indices.count / 3
        guard vertexCount > 0, faceCount > 0 else {
            throw MeshExportError(message: "No surface was captured. Move the phone slowly around the room for longer.")
        }

        let colors = colorize(positions: positions, normals: normals, keyframes: keyframes)

        let header = """
        ply
        format binary_little_endian 1.0
        comment Scan Demo colour mesh, metres, Z up
        element vertex \(vertexCount)
        property float x
        property float y
        property float z
        property uchar red
        property uchar green
        property uchar blue
        element face \(faceCount)
        property list uchar int vertex_indices
        end_header

        """
        var data = Data(header.utf8)

        // ARKit is Y up; rotate to Z up so the model stands upright in Blender.
        var vertexBytes = [UInt8](repeating: 0, count: vertexCount * 15)
        vertexBytes.withUnsafeMutableBytes { raw in
            for i in 0..<vertexCount {
                let p = positions[i]
                let offset = i * 15
                raw.storeBytes(of: p.x, toByteOffset: offset, as: Float.self)
                raw.storeBytes(of: -p.z, toByteOffset: offset + 4, as: Float.self)
                raw.storeBytes(of: p.y, toByteOffset: offset + 8, as: Float.self)
                raw[offset + 12] = colors[i * 3]
                raw[offset + 13] = colors[i * 3 + 1]
                raw[offset + 14] = colors[i * 3 + 2]
            }
        }
        data.append(contentsOf: vertexBytes)

        var faceBytes = [UInt8](repeating: 0, count: faceCount * 13)
        faceBytes.withUnsafeMutableBytes { raw in
            for f in 0..<faceCount {
                let offset = f * 13
                raw[offset] = 3
                raw.storeBytes(of: Int32(bitPattern: indices[f * 3]), toByteOffset: offset + 1, as: Int32.self)
                raw.storeBytes(of: Int32(bitPattern: indices[f * 3 + 1]), toByteOffset: offset + 5, as: Int32.self)
                raw.storeBytes(of: Int32(bitPattern: indices[f * 3 + 2]), toByteOffset: offset + 9, as: Int32.self)
            }
        }
        data.append(contentsOf: faceBytes)

        try data.write(to: url, options: .atomic)
        return (vertexCount, faceCount)
    }

    private static func readVector(_ pointer: UnsafeMutableRawPointer, offset: Int) -> SIMD3<Float> {
        SIMD3<Float>(
            pointer.loadUnaligned(fromByteOffset: offset, as: Float.self),
            pointer.loadUnaligned(fromByteOffset: offset + 4, as: Float.self),
            pointer.loadUnaligned(fromByteOffset: offset + 8, as: Float.self)
        )
    }

    /// Colours each vertex with a weighted average of every keyframe that sees it.
    /// The depth map check rejects frames where something else is in front.
    private static func colorize(positions: [SIMD3<Float>], normals: [SIMD3<Float>], keyframes: [Keyframe]) -> [UInt8] {
        var colors = [UInt8](repeating: 128, count: positions.count * 3)

        for vertexIndex in 0..<positions.count {
            let p = positions[vertexIndex]
            let normal = normals[vertexIndex]
            let p4 = SIMD4<Float>(p.x, p.y, p.z, 1)
            var sum = SIMD3<Float>(0, 0, 0)
            var weightSum: Float = 0

            for k in 0..<keyframes.count {
                let frame = keyframes[k]
                let cameraPoint = frame.view * p4
                let z = -cameraPoint.z
                if z < 0.15 || z > 5 { continue }

                let u = frame.fx * (cameraPoint.x / z) + frame.cx
                let v = frame.fy * (-cameraPoint.y / z) + frame.cy
                if u < 1 || v < 1 || u >= Float(frame.width - 1) || v >= Float(frame.height - 1) { continue }

                let toCamera = frame.position - p
                let distance = simd_length(toCamera)
                if distance <= 0 { continue }
                let facing = simd_dot(normal, toCamera / distance)
                if facing < 0.15 { continue }

                let depthX = Int(u * Float(frame.depthWidth) / Float(frame.width))
                let depthY = Int(v * Float(frame.depthHeight) / Float(frame.height))
                let measured = frame.depth[depthY * frame.depthWidth + depthX]
                if !(measured > 0) { continue }
                if abs(measured - z) > max(0.06, 0.04 * z) { continue }

                let pixel = (Int(v) * frame.width + Int(u)) * 3
                let weight = facing / (z * z)
                sum += weight * SIMD3<Float>(
                    Float(frame.rgb[pixel]),
                    Float(frame.rgb[pixel + 1]),
                    Float(frame.rgb[pixel + 2])
                )
                weightSum += weight
            }

            if weightSum > 0 {
                let c = sum / weightSum
                colors[vertexIndex * 3] = UInt8(max(0, min(255, c.x)))
                colors[vertexIndex * 3 + 1] = UInt8(max(0, min(255, c.y)))
                colors[vertexIndex * 3 + 2] = UInt8(max(0, min(255, c.z)))
            }
        }
        return colors
    }
}
