import AVFoundation

/// ScreenCaptureKit only provides microphone samples starting with macOS 15.
final class SonomaMicrophone: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let output = AVCaptureAudioDataOutput()
    private var receive: ((CMSampleBuffer) -> Void)?

    func start(queue: DispatchQueue, receive: @escaping (CMSampleBuffer) -> Void) throws {
        guard let device = AVCaptureDevice.default(for: .audio) else {
            throw CaptureError.microphoneUnavailable
        }
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw CaptureError.microphoneUnavailable }
        session.addInput(input)
        guard session.canAddOutput(output) else { throw CaptureError.microphoneUnavailable }
        session.addOutput(output)
        self.receive = receive
        output.setSampleBufferDelegate(self, queue: queue)
        session.startRunning()
        guard session.isRunning else {
            stop()
            throw CaptureError.microphoneUnavailable
        }
    }

    func stop() {
        output.setSampleBufferDelegate(nil, queue: nil)
        session.stopRunning()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let clock = session.synchronizationClock,
              let aligned = Self.align(sampleBuffer, from: clock) else { return }
        receive?(aligned)
    }

    // Screen frames and pause offsets use host time. Preserve PCM sample duration.
    static func align(_ sample: CMSampleBuffer, from clock: CMClock) -> CMSampleBuffer? {
        guard sample.isValid, sample.dataReadiness == .ready,
              var timing = try? sample.sampleTimingInfos(), !timing.isEmpty else { return nil }
        for index in timing.indices {
            let pts = CMSyncConvertTime(timing[index].presentationTimeStamp,
                                        from: clock, to: CMClockGetHostTimeClock())
            guard pts.isNumeric else { return nil }
            timing[index].presentationTimeStamp = pts
            timing[index].decodeTimeStamp = .invalid
        }
        return try? CMSampleBuffer(copying: sample, withNewTiming: timing)
    }
}
