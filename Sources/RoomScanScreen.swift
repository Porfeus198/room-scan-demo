import SwiftUI
import RoomPlan

/// Lets SwiftUI buttons reach the UIKit scan screen.
final class ScanHandle: ObservableObject {
    weak var controller: ScanViewController?
}

struct RoomCaptureContainer: UIViewControllerRepresentable {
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

struct RoomScanScreen: View {
    private enum Phase {
        case scanning, processing, done, failed
    }

    @ObservedObject var store: ScanStore
    @Environment(\.dismiss) private var dismiss

    @StateObject private var handle = ScanHandle()
    @State private var phase: Phase = .scanning
    @State private var savedURL: URL?
    @State private var summary = ""
    @State private var errorText = ""

    var body: some View {
        ZStack {
            RoomCaptureContainer(handle: handle, onFinish: finish)
                .ignoresSafeArea()

            VStack {
                HStack {
                    Button(phase == .done ? "Close" : "Cancel", action: close)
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
                if phase == .done, let savedURL {
                    SavedPanel(summary: summary, fileURL: savedURL, onClose: close)
                }
                if phase == .failed {
                    FailedPanel(message: errorText, onClose: close)
                }
            }
        }
    }

    private func close() {
        handle.controller?.onFinish = nil
        handle.controller?.stopScan()
        dismiss()
    }

    private func finish(room: CapturedRoom?, error: Error?) {
        guard phase == .scanning || phase == .processing else { return }
        guard let room else {
            errorText = "Scan failed: \(error?.localizedDescription ?? "unknown error")"
            phase = .failed
            return
        }
        do {
            let folder = try store.makeFolder(kind: "Room")
            let url = folder.appendingPathComponent("Room.usdz")
            try room.export(to: url, exportOptions: .parametric)
            if let json = try? JSONEncoder().encode(room) {
                try? json.write(to: folder.appendingPathComponent("Room.json"))
            }
            savedURL = url
            summary = "\(room.walls.count) walls · \(room.doors.count) doors · \(room.windows.count) windows · \(room.objects.count) objects"
            phase = .done
            store.reload()
        } catch {
            errorText = "Export failed: \(error.localizedDescription)"
            phase = .failed
        }
    }
}
