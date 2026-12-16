import SwiftUI
import ARKit
import RealityKit
import AVFoundation

/// Takes full-resolution photos with exact camera positions while you move,
/// as input for Gaussian splat training on a PC.
@MainActor
final class PhotoScanner: NSObject, ObservableObject, ARSessionDelegate {
    @Published var photoCount = 0
    @Published var megabytes: Double = 0
    @Published var hint = ""
    @Published var lightLocked = false

    let arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)

    private var records: [PhotoRecord] = []
    private var folder: URL?
    private var imagesFolder: URL?
    private var lastPhotoTransform: simd_float4x4?
    private var previousTransform: simd_float4x4?
    private var previousTime: TimeInterval = 0
    private var nextIndex = 1
    private var busy = false
    private var running = false
    private var manualRequested = false

    func start(folder: URL) throws {
        guard !running else { return }
        let images = folder.appendingPathComponent("images", isDirectory: true)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        self.folder = folder
        imagesFolder = images

        let configuration = ARWorldTrackingConfiguration()
        if let format = ARWorldTrackingConfiguration.recommendedVideoFormatForHighResolutionFrameCapturing {
            configuration.videoFormat = format
        }
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            configuration.sceneReconstruction = .mesh
        }
        arView.session.delegate = self
        arView.session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
        running = true
    }

    func stop() {
        guard running else { return }
        running = false
        setLight(locked: false)
        arView.session.pause()
    }

    func requestManualPhoto() {
        manualRequested = true
    }

    /// Freezes exposure and white balance so all photos have the same brightness and colour.
    func toggleLightLock() {
        setLight(locked: !lightLocked)
    }

    private func setLight(locked: Bool) {
        guard locked != lightLocked,
              let device = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera else { return }
        do {
            try device.lockForConfiguration()
            let exposure: AVCaptureDevice.ExposureMode = locked ? .locked : .continuousAutoExposure
            let whiteBalance: AVCaptureDevice.WhiteBalanceMode = locked ? .locked : .continuousAutoWhiteBalance
            if device.isExposureModeSupported(exposure) {
                device.exposureMode = exposure
            }
            if device.isWhiteBalanceModeSupported(whiteBalance) {
                device.whiteBalanceMode = whiteBalance
            }
            device.unlockForConfiguration()
            lightLocked = locked
        } catch {
            // Leave the camera on automatic if it cannot be configured.
        }
    }

    /// Stops and writes the camera files next to the photos. Returns photo and point counts.
    func finish(completion: @escaping (Result<(photos: Int, points: Int), Error>) -> Void) {
        let anchors = arView.session.currentFrame?.anchors.compactMap { $0 as? ARMeshAnchor } ?? []
        stop()
        let saved = records
        guard let folder else {
            completion(.failure(MeshExportError(message: "The capture was not started.")))
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { () -> (photos: Int, points: Int) in
                let points = try SplatDatasetWriter.write(records: saved, anchors: anchors, to: folder)
                return (saved.count, points)
            }
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard running else { return }
        let transform = frame.camera.transform
        let now = frame.timestamp

        // Speed of the phone, to avoid blurred photos.
        var speed: Float = 0
        var turnRate: Float = 0
        if let previous = previousTransform {
            let dt = Float(now - previousTime)
            if dt > 0 {
                speed = simd_distance(Self.xyz(transform.columns.3), Self.xyz(previous.columns.3)) / dt
                turnRate = Self.angle(transform, previous) / dt
            }
        }
        previousTransform = transform
        previousTime = now

        guard case .normal = frame.camera.trackingState else {
            setHint("Tracking is weak. Move slower and look at textured surfaces.")
            return
        }
        guard !busy else { return }

        var due = manualRequested
        if !due {
            if let last = lastPhotoTransform {
                let moved = simd_distance(Self.xyz(transform.columns.3), Self.xyz(last.columns.3))
                due = moved >= 0.15 || Self.angle(transform, last) >= 0.21
            } else {
                due = true
            }
        }
        guard due else {
            setHint("")
            return
        }
        if !manualRequested && (speed > 0.6 || turnRate > 0.9) {
            setHint("Too fast. Slow down for sharp photos.")
            return
        }
        setHint("")
        takePhoto(session)
    }

    private func takePhoto(_ session: ARSession) {
        guard let imagesFolder else { return }
        busy = true
        manualRequested = false
        let index = nextIndex
        nextIndex += 1
        session.captureHighResolutionFrame { [weak self] frame, _ in
            var record: PhotoRecord?
            if let frame {
                record = PhotoWriter.save(frame: frame, index: index, folder: imagesFolder)
            }
            DispatchQueue.main.async {
                self?.photoFinished(record)
            }
        }
    }

    private func photoFinished(_ record: PhotoRecord?) {
        busy = false
        guard let record else {
            setHint("A photo could not be saved.")
            return
        }
        records.append(record)
        lastPhotoTransform = record.transform
        photoCount = records.count
        megabytes += Double(record.bytes) / 1_000_000
    }

    private func setHint(_ text: String) {
        if hint != text {
            hint = text
        }
    }

    private static func xyz(_ v: SIMD4<Float>) -> SIMD3<Float> {
        SIMD3<Float>(v.x, v.y, v.z)
    }

    /// Angle in radians between the viewing directions of two camera poses.
    private static func angle(_ a: simd_float4x4, _ b: simd_float4x4) -> Float {
        let d = simd_dot(simd_normalize(xyz(a.columns.2)), simd_normalize(xyz(b.columns.2)))
        return acos(max(-1, min(1, d)))
    }
}

struct PhotoCaptureScreen: View {
    private enum Phase {
        case capturing, writing, done, failed
    }

    @ObservedObject var store: ScanStore
    @Environment(\.dismiss) private var dismiss

    @StateObject private var scanner = PhotoScanner()
    @State private var phase: Phase = .capturing
    @State private var folder: URL?
    @State private var summary = ""
    @State private var errorText = ""

    var body: some View {
        ZStack {
            ARViewContainer(arView: scanner.arView)
                .ignoresSafeArea()

            VStack {
                HStack {
                    Button(phase == .done ? "Close" : "Cancel", action: cancelOrClose)
                        .buttonStyle(.bordered)
                    Spacer()
                    if phase == .capturing {
                        Button("Done", action: finish)
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding()

                Spacer()

                if phase == .capturing {
                    VStack(spacing: 10) {
                        if !scanner.hint.isEmpty {
                            Text(scanner.hint)
                                .font(.footnote)
                                .foregroundStyle(.orange)
                                .multilineTextAlignment(.center)
                        }
                        Text("\(scanner.photoCount) photos · \(Int(scanner.megabytes)) MB")
                            .font(.headline)
                        Text("Photos are taken automatically as you move. Cover everything from several heights.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        HStack(spacing: 12) {
                            Button("Take photo") {
                                scanner.requestManualPhoto()
                            }
                            .buttonStyle(.borderedProminent)
                            Button(scanner.lightLocked ? "Unlock light" : "Lock light") {
                                scanner.toggleLightLock()
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal)
                    .padding(.bottom, 40)
                }
                if phase == .writing {
                    ProgressView("Writing camera data…")
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .padding(.bottom, 40)
                }
                if phase == .done {
                    VStack(spacing: 12) {
                        Text("Saved")
                            .font(.headline)
                        Text(summary)
                            .font(.subheadline)
                            .multilineTextAlignment(.center)
                        Button("Close", action: cancelOrClose)
                            .buttonStyle(.borderedProminent)
                    }
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal)
                    .padding(.bottom, 40)
                }
                if phase == .failed {
                    FailedPanel(message: errorText, onClose: cancelOrClose)
                }
            }
        }
        .onAppear(perform: start)
    }

    private func start() {
        guard folder == nil, phase == .capturing else { return }
        do {
            let newFolder = try store.makeFolder(kind: "Splat")
            try scanner.start(folder: newFolder)
            folder = newFolder
        } catch {
            errorText = "Could not start: \(error.localizedDescription)"
            phase = .failed
        }
    }

    private func cancelOrClose() {
        scanner.stop()
        if phase != .done, let folder {
            try? FileManager.default.removeItem(at: folder)
        }
        store.reload()
        dismiss()
    }

    private func finish() {
        guard phase == .capturing else { return }
        phase = .writing
        scanner.finish { result in
            switch result {
            case .success(let counts):
                summary = "\(counts.photos) photos with camera positions and \(counts.points) LiDAR points. Copy the folder \"\(folder?.lastPathComponent ?? "")\" to your PC."
                phase = .done
            case .failure(let error):
                errorText = error.localizedDescription
                phase = .failed
            }
            store.reload()
        }
    }
}
