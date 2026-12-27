// SPDX-License-Identifier: LicenseRef-Akroa
import AVFoundation
import SwiftUI

/// Reads the setup code on the server's Pair page. The camera is on only while this sheet is open,
/// and nothing it sees is kept.
struct QRScanView: View {
    @Environment(\.dismiss) private var dismiss
    let found: (String) -> Void
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let problem {
                    Text(problem).foregroundStyle(.white).multilineTextAlignment(.center).padding(32)
                } else {
                    Camera(found: found) { problem = $0 }.ignoresSafeArea()
                    VStack {
                        Spacer()
                        Text(L("qr_hint")).font(.system(size: 15)).foregroundStyle(.white).multilineTextAlignment(.center)
                            .padding(14).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10)).padding(24)
                    }
                }
            }
            .navigationTitle(L("qr_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button(L("cancel")) { dismiss() } } }
            .toolbarColorScheme(.dark, for: .navigationBar)
        }
    }

    private struct Camera: UIViewControllerRepresentable {
        let found: (String) -> Void
        let failed: (String) -> Void

        func makeUIViewController(context: Context) -> Scanner { Scanner(found: found, failed: failed) }
        func updateUIViewController(_ controller: Scanner, context: Context) {}
    }

    final class Scanner: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        private let session = AVCaptureSession()
        private let found: (String) -> Void
        private let failed: (String) -> Void
        private var preview: AVCaptureVideoPreviewLayer?
        private var done = false

        init(found: @escaping (String) -> Void, failed: @escaping (String) -> Void) {
            self.found = found
            self.failed = failed
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewDidLoad() {
            super.viewDidLoad()
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized: open()
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { [weak self] allowed in
                    DispatchQueue.main.async { if allowed { self?.open() } else { self?.failed(L("qr_denied")) } }
                }
            default: failed(L("qr_denied"))
            }
        }

        private func open() {
            guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
                failed(L("qr_no_camera"))
                return
            }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else {
                failed(L("qr_no_camera"))
                return
            }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.addSublayer(layer)
            preview = layer
            let session = session
            DispatchQueue.global(qos: .userInitiated).async { session.startRunning() }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            preview?.frame = view.bounds
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            let session = session
            DispatchQueue.global(qos: .userInitiated).async { if session.isRunning { session.stopRunning() } }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard !done, let code = objects.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first else { return }
            done = true
            found(code)
        }
    }
}
