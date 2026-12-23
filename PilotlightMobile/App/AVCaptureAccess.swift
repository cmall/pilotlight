import AVFoundation

nonisolated enum AVCaptureAccess {
    static func request() async -> Bool { await AVCaptureDevice.requestAccess(for: .video) }
}
