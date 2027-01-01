import AVFoundation
import ImageIO
import UIKit

enum MeshPhoto {
    static func open(_ url:URL,_ side:Int) -> UIImage? { CGImageSourceCreateWithURL(url as CFURL,nil).flatMap { cut($0,side) }.map { UIImage(cgImage:$0) } }
    private static func cut(_ source:CGImageSource,_ side:Int) -> CGImage? { CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:side] as CFDictionary) }
    /// A GIF that still moves, written anew so nothing else in the file goes along. Nil for a still picture.
    static func moving(_ data:Data) -> Data? {
        guard data.starts(with:Data("GIF8".utf8)) else { return nil }
        for side in [360,260,180,120] { if let out = GifShelf.fitting(data,side:side,keep:0), out.count <= MeshPiece.inside { return out } }
        return nil
    }
    /// Small enough to travel inside a message. Where and when it was taken stays behind.
    static func small(_ data:Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData,nil) else { return nil }
        for (side,quality) in [(1800,0.72),(1600,0.6),(1280,0.6),(1024,0.55),(800,0.5)] { if let image = cut(source,side), let out = UIImage(cgImage:image).jpegData(compressionQuality:quality), out.count <= MeshPiece.inside { return out } }
        return nil
    }
}
@MainActor @Observable final class MeshRecorder {
    private(set) var on = false
    private(set) var seconds = 0.0
    /// Loudness from 0 to 1, ten times a second.
    @ObservationIgnored var hear:(CGFloat)->Void = { _ in }
    @ObservationIgnored private var tape:AVAudioRecorder?
    @ObservationIgnored private var clock:Task<Void,Never>?
    func begin() async -> Bool {
        guard await AVAudioApplication.requestRecordPermission() else { return false }
        let url = FileManager.default.temporaryDirectory.appending(path:"starmesh-voice.m4a")
        do {
            try AVAudioSession.sharedInstance().setCategory(.playAndRecord,mode:.default,options:[.defaultToSpeaker,.allowBluetoothHFP]); try AVAudioSession.sharedInstance().setActive(true)
            let made = try AVAudioRecorder(url:url,settings:[AVFormatIDKey:kAudioFormatMPEG4AAC,AVSampleRateKey:24_000,AVNumberOfChannelsKey:1,AVEncoderBitRateKey:24_000])
            made.isMeteringEnabled = true
            guard made.record(forDuration:118) else { return false }
            tape = made; seconds = 0; on = true
            clock = Task { while !Task.isCancelled, let tape, tape.isRecording { seconds = tape.currentTime; tape.updateMeters(); hear(CGFloat(max(0,min(1,(tape.averagePower(forChannel:0) + 50) / 42)))); try? await Task.sleep(for:.milliseconds(90)) } }
            return true
        } catch { return false }
    }
    func end() -> (Data,Double)? {
        guard let tape else { return nil }
        let long = max(seconds,tape.currentTime); tape.stop(); let data = try? Data(contentsOf:tape.url); finish()
        return long < 0.4 ? nil : data.map { ($0,long) }
    }
    func drop() { guard on else { return }; tape?.stop(); finish() }
    private func finish() { if let url = tape?.url { try? FileManager.default.removeItem(at:url) }; tape = nil; clock?.cancel(); on = false; seconds = 0; try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation) }
}
@MainActor @Observable final class MeshPlayer:NSObject,AVAudioPlayerDelegate {
    static let shared = MeshPlayer()
    private(set) var now:URL?
    @ObservationIgnored private var player:AVAudioPlayer?
    /// How much has been played, from 0 to 1.
    var part:Double { player.map { $0.duration > 0 ? $0.currentTime / $0.duration : 0 } ?? 0 }
    func stop() { player?.stop(); now = nil }
    func toggle(_ url:URL) {
        player?.stop()
        guard now != url else { now = nil; return }
        try? AVAudioSession.sharedInstance().setCategory(.playback); try? AVAudioSession.sharedInstance().setActive(true)
        player = try? AVAudioPlayer(contentsOf:url); player?.delegate = self; now = player?.play() == true ? url : nil
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player:AVAudioPlayer,successfully flag:Bool) { Task { @MainActor in self.now = nil; try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation) } }
}
