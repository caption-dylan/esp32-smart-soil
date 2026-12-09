import AVFoundation
import VisionKit
import SmartHomeCore

struct CameraPermissionAdapter: CameraPermissionService {
    @MainActor func status() async -> CameraAccess {
        guard DataScannerViewController.isSupported else { return .unavailable }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined: return .notDetermined
        case .authorized: return DataScannerViewController.isAvailable ? .authorized : .unavailable
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .unavailable
        }
    }
    @MainActor func request() async -> CameraAccess {
        guard await status() == .notDetermined else { return await status() }
        _ = await AVCaptureDevice.requestAccess(for: .video)
        return await status()
    }
}
