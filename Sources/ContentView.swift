import SwiftUI
import QuickLook
import ARKit
import RoomPlan
import RealityKit

enum ScanMode: String, Identifiable {
    case room, mesh, object, photos

    var id: String { rawValue }
}

struct ContentView: View {
    @StateObject private var store = ScanStore()
    @State private var mode: ScanMode?
    @State private var previewURL: URL?

    var body: some View {
        NavigationStack {
            List {
                Section("New scan") {
                    modeButton(
                        .room,
                        title: "Room plan",
                        detail: "Walls, doors, windows and furniture as clean boxes.",
                        icon: "house",
                        supported: RoomCaptureSession.isSupported
                    )
                    modeButton(
                        .mesh,
                        title: "Colour mesh",
                        detail: "The real surface shape of a room, coloured from the camera.",
                        icon: "cube.transparent",
                        supported: ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)
                    )
                    modeButton(
                        .object,
                        title: "Object",
                        detail: "A detailed, textured model of one thing: a part, a head, a body.",
                        icon: "viewfinder",
                        supported: ObjectCaptureSession.isSupported
                    )
                    modeButton(
                        .photos,
                        title: "Photo set for splats",
                        detail: "Full-resolution photos with camera positions, for photoreal models built on a PC.",
                        icon: "camera",
                        supported: ARWorldTrackingConfiguration.isSupported
                    )
                }

                Section("Saved scans") {
                    if store.scans.isEmpty {
                        Text("Nothing saved yet.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(store.scans) { scan in
                        ScanRow(scan: scan) {
                            previewURL = scan.modelURL
                        }
                    }
                    .onDelete { offsets in
                        let doomed = offsets.map { store.scans[$0] }
                        for scan in doomed {
                            store.delete(scan)
                        }
                    }
                }
            }
            .navigationTitle("Scan Demo")
        }
        .fullScreenCover(item: $mode, onDismiss: { store.reload() }) { mode in
            switch mode {
            case .room:
                RoomScanScreen(store: store)
            case .mesh:
                MeshScanScreen(store: store)
            case .photos:
                PhotoCaptureScreen(store: store)
            case .object:
                ObjectScanScreen(store: store)
            }
        }
        .quickLookPreview($previewURL)
    }

    private func modeButton(_ target: ScanMode, title: String, detail: String, icon: String, supported: Bool) -> some View {
        Button {
            mode = target
        } label: {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.title2)
                    .frame(width: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                    Text(supported ? detail : "Not supported on this device.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
        .disabled(!supported)
    }
}

struct ScanRow: View {
    let scan: SavedScan
    let onPreview: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(scan.name)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if scan.canPreview {
                Button(action: onPreview) {
                    Image(systemName: "eye")
                }
                .buttonStyle(.borderless)
            }
            if let url = scan.modelURL {
                ShareLink(item: url) {
                    Image(systemName: "square.and.arrow.up")
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private var detail: String {
        guard let url = scan.modelURL else {
            return scan.photoCount > 0 ? "\(scan.photoCount) photos for splat training" : "No model, photos only"
        }
        let size = ByteCountFormatter.string(fromByteCount: scan.sizeBytes, countStyle: .file)
        return "\(url.lastPathComponent) · \(size)"
    }
}

/// Shared bottom panel shown when a scan has been saved.
struct SavedPanel: View {
    let summary: String
    let fileURL: URL
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text("Saved")
                .font(.headline)
            Text(summary)
                .font(.subheadline)
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                ShareLink(item: fileURL) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
                Button("Close", action: onClose)
                    .buttonStyle(.bordered)
            }
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
        .padding(.bottom, 40)
    }
}

/// Shared bottom panel for a failed scan.
struct FailedPanel: View {
    let message: String
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.red)
                .multilineTextAlignment(.center)
            Button("Close", action: onClose)
                .buttonStyle(.borderedProminent)
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
        .padding(.bottom, 40)
    }
}
