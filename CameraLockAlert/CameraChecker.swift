import UIKit
import AVFoundation

struct CameraCheckResult: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var trigger: String
    var pickerAvailable: Bool
    var defaultDevice: Bool
    var discoveryCount: Int
    var authStatus: String
    /// 알림/경보 전달 기록 (카메라 확인이 아닌 항목)
    var note: String? = nil
    var usable: Bool { pickerAvailable || defaultDevice || discoveryCount > 0 }
    var summary: String {
        if let n = note { return n }
        return "picker=\(pickerAvailable) default=\(defaultDevice) discovery=\(discoveryCount) auth=\(authStatus) → \(usable ? "사용 가능(잠금 꺼짐)" : "사용 불가(잠금)")"
    }
}

enum CameraChecker {
    static func check(trigger: String) -> CameraCheckResult {
        let picker = UIImagePickerController.isSourceTypeAvailable(.camera)
        let def = AVCaptureDevice.default(for: .video) != nil
        let types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera, .builtInTrueDepthCamera]
        let count = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified).devices.count
        let auth: String
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: auth = "authorized"
        case .denied: auth = "denied"
        case .restricted: auth = "restricted"
        case .notDetermined: auth = "notDetermined"
        @unknown default: auth = "unknown"
        }
        let r = CameraCheckResult(trigger: trigger, pickerAvailable: picker, defaultDevice: def, discoveryCount: count, authStatus: auth)
        print("[CameraCheck] \(trigger): \(r.summary)")
        return r
    }
}
