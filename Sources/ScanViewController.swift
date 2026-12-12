import UIKit
import RoomPlan

/// Hosts Apple's RoomCaptureView, which draws the live scan and the finished model.
/// A view controller is used because RoomCaptureViewDelegate requires NSCoding,
/// which UIViewController already provides.
final class ScanViewController: UIViewController, RoomCaptureViewDelegate {
    var onFinish: ((CapturedRoom?, Error?) -> Void)?

    private var roomCaptureView: RoomCaptureView!
    private var isRunning = false

    override func viewDidLoad() {
        super.viewDidLoad()
        roomCaptureView = RoomCaptureView(frame: view.bounds)
        roomCaptureView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        roomCaptureView.delegate = self
        view.addSubview(roomCaptureView)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !isRunning else { return }
        isRunning = true
        roomCaptureView.captureSession.run(configuration: RoomCaptureSession.Configuration())
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopScan()
    }

    func stopScan() {
        guard isRunning else { return }
        isRunning = false
        roomCaptureView.captureSession.stop()
    }

    // MARK: RoomCaptureViewDelegate

    func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool {
        true
    }

    func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        DispatchQueue.main.async {
            self.onFinish?(error == nil ? processedResult : nil, error)
        }
    }
}
