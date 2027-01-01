import AVFoundation
import UniformTypeIdentifiers
import Vision

final class CameraEngine: NSObject, AVCapturePhotoCaptureDelegate, AVCaptureSessionControlsDelegate {
    private var controlPresentation:((Bool)->Void)?
    func install(_ picker:AVCaptureIndexPicker,index:Int,selection:@escaping(Int)->Void,presentation:@escaping(Bool)->Void) {
        queue.async { [self] in
            guard session.supportsControls else { return }
            picker.setActionQueue(queue) { value in DispatchQueue.main.async { selection(value) } }
            picker.selectedIndex = index
            guard session.canAddControl(picker) else { return }
            controlPresentation = presentation
            session.beginConfiguration()
            session.setControlsDelegate(self,queue:queue)
            session.addControl(picker)
            session.commitConfiguration()
        }
    }
    func sessionControlsDidBecomeActive(_ session:AVCaptureSession) {}
    func sessionControlsWillEnterFullscreenAppearance(_ session:AVCaptureSession) { minimize(true) }
    func sessionControlsWillExitFullscreenAppearance(_ session:AVCaptureSession) { minimize(false) }
    func sessionControlsDidBecomeInactive(_ session:AVCaptureSession) { minimize(false) }
    private func minimize(_ active:Bool) {
        if let controlPresentation { DispatchQueue.main.async { controlPresentation(active) } }
    }
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label:"si.veloxity.chat.camera",qos:.userInitiated)
    private let output = AVCapturePhotoOutput()
    private var result: ((DraftFile?,String)->Void)?
    private var scanning = false
    static func lens(_ position:AVCaptureDevice.Position) -> AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera,for:.video,position:position)
    }
    func configure(_ position:AVCaptureDevice.Position,done:@escaping (AVCaptureDevice?)->Void) {
        queue.async { [self] in
            guard let device = Self.lens(position) ?? AVCaptureDevice.default(for:.video),
                  let input = try? AVCaptureDeviceInput(device:device) else {
                DispatchQueue.main.async { done(nil) }; return
            }
            session.beginConfiguration()
            session.sessionPreset = .photo
            let previous = session.inputs.first
            if let previous { session.removeInput(previous) }
            if session.canAddInput(input) { session.addInput(input) }
            else if let previous,session.canAddInput(previous) { session.addInput(previous) }
            if session.outputs.isEmpty, session.canAddOutput(output) { session.addOutput(output) }
            session.commitConfiguration()
            if !session.isRunning { session.startRunning() }
            let active = session.isRunning && !session.outputs.isEmpty ? (session.inputs.first as? AVCaptureDeviceInput)?.device:nil
            DispatchQueue.main.async { done(active) }
        }
    }
    func stop() {
        queue.async { [self] in
            session.stopRunning()
            if controlPresentation != nil { session.setControlsDelegate(nil,queue:nil) }
            controlPresentation = nil
            result = nil
        }
    }
    func capture(angle:CGFloat,flash:Bool,scan:Bool,done:@escaping (DraftFile?,String)->Void) {
        queue.async { [self] in
            guard session.isRunning,let connection = output.connection(with:.video),connection.isActive else {
                DispatchQueue.main.async { done(nil,"Camera unavailable") }; return
            }
            if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
            let settings = AVCapturePhotoSettings(format:[AVVideoCodecKey:AVVideoCodecType.jpeg])
            if flash,output.supportedFlashModes.contains(.on) { settings.flashMode = .on }
            scanning = scan
            result = done
            output.capturePhoto(with:settings,delegate:self)
        }
    }
    func photoOutput(_ output:AVCapturePhotoOutput,didFinishProcessingPhoto photo:AVCapturePhoto,error:Error?) {
        queue.async { [self] in
            guard let done = result else { return }
            result = nil
            guard error == nil,let data = photo.fileDataRepresentation() else {
                DispatchQueue.main.async { done(nil,"Could not open file") }; return
            }
            if scanning {
                let request = VNRecognizeTextRequest()
                request.automaticallyDetectsLanguage = true
                do { try VNImageRequestHandler(data:data).perform([request]) }
                catch { DispatchQueue.main.async { done(nil,"Could not open file") }; return }
                let text = request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator:"\n") ?? ""
                DispatchQueue.main.async {
                    if text.isEmpty { done(nil,L10n.string("vault.media_panel.no_text_found", table: .vault)) }
                    else { done(DraftFile(name:"Scan.txt",mime:"text/plain",bytes:Data(text.utf8)),"") }
                }
            } else {
                DispatchQueue.main.async {
                    if data.count <= MediaPanel.fileLimit { done(DraftFile(name:"Photo.jpg",mime:"image/jpeg",bytes:data),"") }
                    else { done(nil,"Maximum file size is 8 MB") }
                }
            }
        }
    }
    func photoOutput(_ output:AVCapturePhotoOutput,didFinishCaptureFor resolvedSettings:AVCaptureResolvedPhotoSettings,error:Error?) {
        if error != nil {
            queue.async { [self] in
                guard let done = result else { return }
                result = nil
                DispatchQueue.main.async { done(nil,"Could not open file") }
            }
        }
    }
}
