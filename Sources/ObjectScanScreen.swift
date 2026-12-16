import SwiftUI
import RealityKit

/// Object scan: Apple's Object Capture takes photos with depth while you walk
/// around the thing, then builds a textured USDZ model on the phone.
struct ObjectScanScreen: View {
    private enum Phase {
        case capturing, reconstructing, done, failed
    }

    @ObservedObject var store: ScanStore
    @Environment(\.dismiss) private var dismiss

    @State private var session: ObjectCaptureSession?
    @State private var folder: URL?
    @State private var phase: Phase = .capturing
    @State private var progress: Double = 0
    @State private var modelURL: URL?
    @State private var errorText = ""

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            switch phase {
            case .capturing:
                if let session {
                    captureView(session)
                } else {
                    ProgressView()
                        .tint(.white)
                }
            case .reconstructing:
                VStack(spacing: 16) {
                    ProgressView(value: progress)
                        .frame(maxWidth: 260)
                    Text("Building 3D model… \(Int(progress * 100)) %")
                        .font(.headline)
                    Text("This takes a few minutes. Keep the app open and the phone unlocked.")
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .padding()
            case .done:
                VStack {
                    Spacer()
                    if let modelURL {
                        SavedPanel(summary: "Textured model with real-world size.", fileURL: modelURL, onClose: close)
                    }
                }
            case .failed:
                VStack {
                    Spacer()
                    FailedPanel(message: errorText, onClose: close)
                }
            }
        }
        .onAppear(perform: startCapture)
    }

    private func captureView(_ session: ObjectCaptureSession) -> some View {
        ZStack {
            ObjectCaptureView(session: session)
                .ignoresSafeArea()

            VStack {
                HStack {
                    Button("Cancel", action: cancel)
                        .buttonStyle(.bordered)
                    Spacer()
                }
                .padding()

                Spacer()

                controls(session)
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal)
                    .padding(.bottom, 40)
            }
        }
    }

    @ViewBuilder
    private func controls(_ session: ObjectCaptureSession) -> some View {
        switch session.state {
        case .ready:
            VStack(spacing: 10) {
                Text("Small object on a table: mark it with a box. Head or body: use free scan.")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                HStack(spacing: 12) {
                    Button("Mark with box") {
                        _ = session.startDetecting()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Free scan") {
                        session.startCapturing()
                    }
                    .buttonStyle(.bordered)
                }
            }
        case .detecting:
            VStack(spacing: 10) {
                Text("Drag the box until it surrounds the object.")
                    .font(.footnote)
                HStack(spacing: 12) {
                    Button("Start capture") {
                        session.startCapturing()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Reset box") {
                        session.resetDetection()
                    }
                    .buttonStyle(.bordered)
                }
            }
        case .capturing:
            VStack(spacing: 10) {
                Text("Walk slowly all the way around. \(session.numberOfShotsTaken) photos so far.")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                Button("Finish and build model") {
                    session.finish()
                }
                .buttonStyle(.borderedProminent)
            }
        case .finishing:
            ProgressView("Saving photos…")
        case .completed:
            ProgressView("Preparing…")
                .onAppear(perform: beginReconstruction)
        case .failed(let error):
            VStack(spacing: 10) {
                Text("Capture failed: \(error.localizedDescription)")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                Button("Close", action: cancel)
                    .buttonStyle(.borderedProminent)
            }
        default:
            ProgressView("Starting camera…")
        }
    }

    private func startCapture() {
        guard session == nil, phase == .capturing else { return }
        guard ObjectCaptureSession.isSupported else {
            errorText = "Object scanning is not supported on this device."
            phase = .failed
            return
        }
        do {
            let newFolder = try store.makeFolder(kind: "Object")
            let images = newFolder.appendingPathComponent("Images", isDirectory: true)
            let snapshots = newFolder.appendingPathComponent("Snapshots", isDirectory: true)
            try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: true)

            let newSession = ObjectCaptureSession()
            var configuration = ObjectCaptureSession.Configuration()
            configuration.checkpointDirectory = snapshots
            newSession.start(imagesDirectory: images, configuration: configuration)

            folder = newFolder
            session = newSession
        } catch {
            errorText = "Could not start: \(error.localizedDescription)"
            phase = .failed
        }
    }

    private func cancel() {
        session?.cancel()
        session = nil
        if let folder {
            try? FileManager.default.removeItem(at: folder)
        }
        store.reload()
        dismiss()
    }

    private func close() {
        UIApplication.shared.isIdleTimerDisabled = false
        store.reload()
        dismiss()
    }

    private func beginReconstruction() {
        guard phase == .capturing, let folder else { return }
        session = nil
        phase = .reconstructing
        UIApplication.shared.isIdleTimerDisabled = true

        Task {
            let snapshots = folder.appendingPathComponent("Snapshots", isDirectory: true)
            do {
                let output = folder.appendingPathComponent("Object.usdz")
                var configuration = PhotogrammetrySession.Configuration()
                configuration.checkpointDirectory = snapshots
                let photogrammetry = try PhotogrammetrySession(
                    input: folder.appendingPathComponent("Images", isDirectory: true),
                    configuration: configuration
                )
                try photogrammetry.process(requests: [.modelFile(url: output)])

                processing: for try await message in photogrammetry.outputs {
                    switch message {
                    case .requestProgress(_, let fraction):
                        progress = fraction
                    case .requestError(_, let error):
                        throw error
                    case .processingCancelled:
                        throw CancellationError()
                    case .processingComplete:
                        break processing
                    default:
                        break
                    }
                }

                guard FileManager.default.fileExists(atPath: output.path) else {
                    throw MeshExportError(message: "No model was produced. Try again with more photos from all sides.")
                }
                modelURL = output
                phase = .done
            } catch {
                errorText = "Model building failed: \(error.localizedDescription) The photos are kept in the scan folder."
                phase = .failed
            }
            try? FileManager.default.removeItem(at: snapshots)
            UIApplication.shared.isIdleTimerDisabled = false
            store.reload()
        }
    }
}
