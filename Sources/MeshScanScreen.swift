import SwiftUI
import ARKit
import RealityKit

/// Runs the LiDAR mesh scan and collects the camera keyframes used for colouring.
@MainActor
final class MeshScanner: NSObject, ObservableObject, ARSessionDelegate {
    @Published var keyframeCount = 0

    let arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
    let maxKeyframes = 300

    private var keyframes: [Keyframe] = []
    private var lastTransform: simd_float4x4?
    private var running = false

    func start() {
        guard !running else { return }
        running = true
        let configuration = ARWorldTrackingConfiguration()
        configuration.sceneReconstruction = .mesh
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            configuration.frameSemantics.insert(.sceneDepth)
        }
        arView.debugOptions.insert(.showSceneUnderstanding)
        arView.session.delegate = self
        arView.session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
    }

    func stop() {
        guard running else { return }
        running = false
        arView.session.pause()
    }

    /// Stops scanning and writes the coloured mesh in the background.
    func finish(to url: URL, completion: @escaping (Result<(vertices: Int, faces: Int), Error>) -> Void) {
        let anchors = arView.session.currentFrame?.anchors.compactMap { $0 as? ARMeshAnchor } ?? []
        stop()
        let frames = keyframes
        keyframes = []
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try MeshExporter.export(anchors: anchors, keyframes: frames, to: url) }
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard running, keyframes.count < maxKeyframes else { return }
        guard case .normal = frame.camera.trackingState else { return }

        // Keep a new picture only after the camera moved about 20 cm or turned about 15 degrees.
        let transform = frame.camera.transform
        if let last = lastTransform {
            let moved = simd_distance(Self.xyz(transform.columns.3), Self.xyz(last.columns.3))
            let turned = simd_dot(
                simd_normalize(Self.xyz(transform.columns.2)),
                simd_normalize(Self.xyz(last.columns.2))
            )
            if moved < 0.20 && turned > 0.966 { return }
        }

        guard let keyframe = Self.makeKeyframe(frame) else { return }
        keyframes.append(keyframe)
        lastTransform = transform
        keyframeCount = keyframes.count
    }

    private static func xyz(_ v: SIMD4<Float>) -> SIMD3<Float> {
        SIMD3<Float>(v.x, v.y, v.z)
    }

    private static func makeKeyframe(_ frame: ARFrame) -> Keyframe? {
        guard let depthMap = frame.sceneDepth?.depthMap else { return nil }
        let image = frame.capturedImage
        guard CVPixelBufferGetPlaneCount(image) >= 2 else { return nil }

        // Camera picture: YCbCr, shrunk to about 480 pixels wide and converted to RGB.
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }

        let sourceWidth = CVPixelBufferGetWidth(image)
        let sourceHeight = CVPixelBufferGetHeight(image)
        let step = max(1, sourceWidth / 480)
        let width = sourceWidth / step
        let height = sourceHeight / step

        guard let lumaBase = CVPixelBufferGetBaseAddressOfPlane(image, 0),
              let chromaBase = CVPixelBufferGetBaseAddressOfPlane(image, 1) else { return nil }
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(image, 1)
        let luma = lumaBase.assumingMemoryBound(to: UInt8.self)
        let chroma = chromaBase.assumingMemoryBound(to: UInt8.self)

        var rgb = [UInt8](repeating: 0, count: width * height * 3)
        rgb.withUnsafeMutableBufferPointer { out in
            for oy in 0..<height {
                let sy = oy * step
                for ox in 0..<width {
                    let sx = ox * step
                    let y = Float(luma[sy * lumaStride + sx])
                    let chromaIndex = (sy / 2) * chromaStride + (sx / 2) * 2
                    let cb = Float(chroma[chromaIndex]) - 128
                    let cr = Float(chroma[chromaIndex + 1]) - 128
                    let r = y + 1.402 * cr
                    let g = y - 0.344136 * cb - 0.714136 * cr
                    let b = y + 1.772 * cb
                    let o = (oy * width + ox) * 3
                    out[o] = UInt8(max(0, min(255, r)))
                    out[o + 1] = UInt8(max(0, min(255, g)))
                    out[o + 2] = UInt8(max(0, min(255, b)))
                }
            }
        }

        // Depth map: 32-bit float metres.
        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }

        let depthWidth = CVPixelBufferGetWidth(depthMap)
        let depthHeight = CVPixelBufferGetHeight(depthMap)
        guard let depthBase = CVPixelBufferGetBaseAddress(depthMap) else { return nil }
        let depthStride = CVPixelBufferGetBytesPerRow(depthMap)
        var depth = [Float32](repeating: 0, count: depthWidth * depthHeight)
        for y in 0..<depthHeight {
            let row = depthBase.advanced(by: y * depthStride).assumingMemoryBound(to: Float32.self)
            for x in 0..<depthWidth {
                depth[y * depthWidth + x] = row[x]
            }
        }

        let intrinsics = frame.camera.intrinsics
        let scale = 1 / Float(step)
        let transform = frame.camera.transform
        return Keyframe(
            view: transform.inverse,
            position: xyz(transform.columns.3),
            fx: intrinsics.columns.0.x * scale,
            fy: intrinsics.columns.1.y * scale,
            cx: intrinsics.columns.2.x * scale,
            cy: intrinsics.columns.2.y * scale,
            width: width,
            height: height,
            rgb: rgb,
            depthWidth: depthWidth,
            depthHeight: depthHeight,
            depth: depth
        )
    }
}

struct ARViewContainer: UIViewRepresentable {
    let arView: ARView

    func makeUIView(context: Context) -> ARView {
        arView
    }

    func updateUIView(_ uiView: ARView, context: Context) {}
}

struct MeshScanScreen: View {
    private enum Phase {
        case scanning, processing, done, failed
    }

    @ObservedObject var store: ScanStore
    @Environment(\.dismiss) private var dismiss

    @StateObject private var scanner = MeshScanner()
    @State private var phase: Phase = .scanning
    @State private var savedURL: URL?
    @State private var summary = ""
    @State private var errorText = ""

    var body: some View {
        ZStack {
            ARViewContainer(arView: scanner.arView)
                .ignoresSafeArea()

            VStack {
                HStack {
                    Button(phase == .done ? "Close" : "Cancel", action: close)
                        .buttonStyle(.bordered)
                    Spacer()
                    if phase == .scanning {
                        Button("Done", action: finish)
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding()

                Spacer()

                if phase == .scanning {
                    VStack(spacing: 4) {
                        Text("Move slowly. The coloured net shows what is captured.")
                        Text(scanner.keyframeCount >= scanner.maxKeyframes
                             ? "Picture limit reached, tap Done."
                             : "\(scanner.keyframeCount) of \(scanner.maxKeyframes) colour pictures")
                            .foregroundStyle(.secondary)
                    }
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal)
                    .padding(.bottom, 40)
                }
                if phase == .processing {
                    ProgressView("Colouring mesh…")
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .padding(.bottom, 40)
                }
                if phase == .done, let savedURL {
                    SavedPanel(summary: summary, fileURL: savedURL, onClose: close)
                }
                if phase == .failed {
                    FailedPanel(message: errorText, onClose: close)
                }
            }
        }
        .onAppear {
            scanner.start()
        }
    }

    private func close() {
        scanner.stop()
        dismiss()
    }

    private func finish() {
        guard phase == .scanning else { return }
        phase = .processing
        let folder: URL
        do {
            folder = try store.makeFolder(kind: "Mesh")
        } catch {
            errorText = "Could not create a folder: \(error.localizedDescription)"
            phase = .failed
            return
        }
        let url = folder.appendingPathComponent("Mesh.ply")
        scanner.finish(to: url) { result in
            switch result {
            case .success(let counts):
                savedURL = url
                summary = "\(counts.vertices) points · \(counts.faces) triangles"
                phase = .done
            case .failure(let error):
                try? FileManager.default.removeItem(at: folder)
                errorText = error.localizedDescription
                phase = .failed
            }
            store.reload()
        }
    }
}
