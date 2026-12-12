import SwiftUI
import RoomPlan

/// Lets SwiftUI buttons reach the UIKit scan screen.
final class ScanHandle: ObservableObject {
    weak var controller: ScanViewController?
}

struct ScanView: UIViewControllerRepresentable {
    let handle: ScanHandle
    let onFinish: (CapturedRoom?, Error?) -> Void

    func makeUIViewController(context: Context) -> ScanViewController {
        let controller = ScanViewController()
        controller.onFinish = onFinish
        handle.controller = controller
        return controller
    }

    func updateUIViewController(_ uiViewController: ScanViewController, context: Context) {}
}

struct ScanResult {
    let fileURL: URL
    let walls: Int
    let doors: Int
    let windows: Int
    let objects: Int
}

struct ContentView: View {
    private enum Phase {
        case idle, scanning, processing, done
    }

    @StateObject private var handle = ScanHandle()
    @State private var phase: Phase = .idle
    @State private var result: ScanResult?
    @State private var errorText: String?

    var body: some View {
        switch phase {
        case .idle:
            startScreen
        case .scanning, .processing, .done:
            scanScreen
        }
    }

    private var startScreen: some View {
        VStack(spacing: 20) {
            Image(systemName: "cube.transparent")
                .font(.system(size: 72))
                .foregroundStyle(.tint)
            Text("Room Scan Demo")
                .font(.largeTitle.bold())
            Text("Scans a room with LiDAR and exports it as a 3D model (USDZ).")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)

            if RoomCaptureSession.isSupported {
                Button("Start scan") {
                    errorText = nil
                    result = nil
                    phase = .scanning
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            } else {
                Text("This device has no LiDAR sensor, so it cannot scan.")
                    .foregroundStyle(.red)
            }

            if let errorText {
                Text(errorText)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(32)
    }

    private var scanScreen: some View {
        ZStack {
            ScanView(handle: handle, onFinish: finish)
                .ignoresSafeArea()

            VStack {
                HStack {
                    Button("Cancel") {
                        handle.controller?.stopScan()
                        phase = .idle
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    if phase == .scanning {
                        Button("Done") {
                            phase = .processing
                            handle.controller?.stopScan()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding()

                Spacer()

                if phase == .processing {
                    ProgressView("Building model…")
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .padding(.bottom, 40)
                }

                if phase == .done, let result {
                    VStack(spacing: 12) {
                        Text("\(result.walls) walls · \(result.doors) doors · \(result.windows) windows · \(result.objects) objects")
                            .font(.subheadline)
                        ShareLink(item: result.fileURL) {
                            Label("Share 3D model", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.bottom, 40)
                }
            }
        }
    }

    private func finish(room: CapturedRoom?, error: Error?) {
        guard phase != .idle else { return }
        guard let room else {
            errorText = "Scan failed: \(error?.localizedDescription ?? "unknown error")"
            phase = .idle
            return
        }
        do {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Room.usdz")
            try? FileManager.default.removeItem(at: url)
            try room.export(to: url, exportOptions: .parametric)
            result = ScanResult(
                fileURL: url,
                walls: room.walls.count,
                doors: room.doors.count,
                windows: room.windows.count,
                objects: room.objects.count
            )
            phase = .done
        } catch {
            errorText = "Export failed: \(error.localizedDescription)"
            phase = .idle
        }
    }
}
