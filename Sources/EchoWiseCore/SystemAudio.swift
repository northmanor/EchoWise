import AppKit
import AudioToolbox
import AVFoundation
import CoreAudio
import CoreGraphics

// MARK: - Core Audio helpers

private func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
}

private func readValue<T: BitwiseCopyable>(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T? {
    var addr = address(selector)
    var v = initial
    var size = UInt32(MemoryLayout<T>.size)
    return AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &v) == noErr ? v : nil
}

private func readString(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
    var addr = address(selector)
    var s: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &s) == noErr, let s else { return nil }
    return s.takeRetainedValue() as String
}

// MARK: - Which apps are using the microphone

/// Audio clients known to Core Audio (macOS 14.2+), used to tell whether Teams currently has the microphone open,
/// i.e. you are in a Teams call. Nothing here records anything.
public enum AudioProcesses {
    public struct Client: Sendable, Hashable { public var pid: pid_t; public var bundleID: String; public var path: String; public var runningInput: Bool }

    public static func clients() -> [Client] {
        guard #available(macOS 14.2, *) else { return [] }
        var addr = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.map { id in
            let pid = readValue(id, kAudioProcessPropertyPID, pid_t(0)) ?? 0
            let bundle = readString(id, kAudioProcessPropertyBundleID) ?? ""
            let path = NSRunningApplication(processIdentifier: pid)?.bundleURL?.path ?? ""
            let input = (readValue(id, kAudioProcessPropertyIsRunningInput, UInt32(0)) ?? 0) != 0
            return Client(pid: pid, bundleID: bundle, path: path, runningInput: input)
        }
    }

    /// Teams (new MSTeams and its helpers, or classic Teams) has the microphone open.
    public static func isTeams(_ c: Client) -> Bool {
        c.bundleID.lowercased().hasPrefix("com.microsoft.teams") || c.path.contains("/Microsoft Teams")
    }

    public static func teamsUsingMicrophone() -> Bool { clients().contains { $0.runningInput && isTeams($0) } }

    /// Window titles are readable only with 「屏幕与系统录音」 permission. Nothing is captured: EchoWise only reads
    /// Teams' window titles, to tell 「关闭了音频但还在会议里」 from 「已经离开会议」.
    public static var canReadWindowTitles: Bool { CGPreflightScreenCaptureAccess() }
    @discardableResult public static func requestWindowTitles() -> Bool { CGRequestScreenCaptureAccess() }

    /// Titles of Teams' normal windows; nil when they cannot be read.
    public static func teamsWindowTitles() -> [String]? {
        guard canReadWindowTitles else { return nil }
        let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { w in
            guard (w[kCGWindowOwnerName as String] as? String)?.contains("Microsoft Teams") == true,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let t = w[kCGWindowName as String] as? String, !t.isEmpty else { return nil }
            return t
        }
    }

    /// nil = unknown (no permission); otherwise whether a Teams meeting window is open.
    public static func teamsMeetingWindowOpen(meeting title: String) -> Bool? {
        teamsWindowTitles().map { ts in ts.contains { AutoRecordRules.isMeetingWindowTitle($0, meeting: title) } }
    }

    /// Screen locked (or the login window is showing): you are not at the computer.
    public static func screenLocked() -> Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if let l = d["CGSSessionScreenIsLocked"] as? Bool { return l }
        if let l = d["CGSSessionScreenIsLocked"] as? Int { return l != 0 }
        return false
    }
}

// MARK: - Record what the Mac plays (the other side of a Teams call)

/// Records everything this Mac plays, except EchoWise itself, through a Core Audio process tap (macOS 14.2+).
/// With headphones the microphone never hears the other participants; this captures them.
/// First use asks for the 「系统录音」 permission (NSAudioCaptureUsageDescription).
public final class SystemAudioCapture: @unchecked Sendable {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var file: AVAudioFile?
    private let queue = DispatchQueue(label: "app.echowise.system-audio", qos: .userInitiated)
    private let lock = NSLock()
    private var _paused = false
    public private(set) var url: URL?
    public private(set) var framesWritten: Int64 = 0

    public init() {}
    public static var isSupported: Bool { if #available(macOS 14.2, *) { return true } else { return false } }

    public var paused: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _paused }
        set { lock.lock(); _paused = newValue; lock.unlock() }
    }

    public func start(to url: URL) throws {
        guard #available(macOS 14.2, *) else { throw PipelineError.transcription(String(localized: "录制电脑声音需要 macOS 14.2 或更新版本")) }
        func check(_ s: OSStatus, _ what: String) throws {
            if s != noErr { throw PipelineError.transcription(String(localized: "无法录制电脑播放的声音（\(what)，错误 \(s)）")) }
        }
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: Self.ownAudioObjects())
        desc.uuid = UUID()
        desc.name = "EchoWise"
        desc.isPrivate = true
        var tap = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(desc, &tap), String(localized: "创建音频接入"))
        tapID = tap
        do {
            guard var asbd = readValue(tap, kAudioTapPropertyFormat, AudioStreamBasicDescription()),
                  let format = AVAudioFormat(streamDescription: &asbd) else {
                throw PipelineError.transcription(String(localized: "无法读取电脑声音的格式"))
            }
            guard let outDevice = readValue(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultSystemOutputDevice,
                                            AudioObjectID(kAudioObjectUnknown)),
                  let outUID = readString(outDevice, kAudioDevicePropertyDeviceUID) else {
                throw PipelineError.transcription(String(localized: "找不到当前的声音输出设备"))
            }
            let dict: [String: Any] = [
                kAudioAggregateDeviceNameKey: "EchoWise 电脑声音",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceMainSubDeviceKey: outUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outUID]],
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: desc.uuid.uuidString]],
            ]
            var agg = AudioObjectID(kAudioObjectUnknown)
            try check(AudioHardwareCreateAggregateDevice(dict as CFDictionary, &agg), String(localized: "创建聚合设备"))
            aggregateID = agg
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate,
                                           AVNumberOfChannelsKey: format.channelCount, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue]
            let f = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: format.isInterleaved)
            file = f; self.url = url; framesWritten = 0
            var proc: AudioDeviceIOProcID?
            try check(AudioDeviceCreateIOProcIDWithBlock(&proc, agg, queue) { [weak self] _, input, _, _, _ in
                guard let self, !self.paused, let file = self.file,
                      let buf = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil) else { return }
                try? file.write(from: buf)
                self.framesWritten += Int64(buf.frameLength)
            }, String(localized: "注册录制回调"))
            procID = proc
            try check(AudioDeviceStart(agg, proc), String(localized: "开始录制"))
        } catch {
            stop()
            throw error
        }
    }

    /// Stops and closes the file. Safe to call more than once.
    public func stop() {
        guard #available(macOS 14.2, *) else { return }
        if aggregateID != kAudioObjectUnknown {
            if let p = procID { AudioDeviceStop(aggregateID, p); AudioDeviceDestroyIOProcID(aggregateID, p) }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        queue.sync {}   // let a callback in flight finish before the file closes
        procID = nil; aggregateID = AudioObjectID(kAudioObjectUnknown); tapID = AudioObjectID(kAudioObjectUnknown)
        file = nil
    }

    private static func ownAudioObjects() -> [AudioObjectID] {
        var addr = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = ProcessInfo.processInfo.processIdentifier
        var obj = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let s = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &obj)
        return s == noErr && obj != kAudioObjectUnknown ? [obj] : []
    }
}

// MARK: - Mix microphone + computer sound into one recording

public enum AudioMixer {
    /// Join `a` then `b` end to end into a 44.1 kHz mono AAC file at `out` (one meeting recorded in several parts).
    public static func concat(_ a: URL, _ b: URL, to out: URL) throws {
        let fa = try AVAudioFile(forReading: a)
        try mix(a, b, to: out, offsetB: Double(fa.length) / fa.processingFormat.sampleRate)
    }

    /// Mix `a` and `b` (any formats / sample rates) into a 44.1 kHz mono AAC file at `out`, streamed in chunks
    /// (an hour-long meeting never sits in memory). `a` starts at 0 and `b` at `offsetB` seconds; the result
    /// lasts until the later of the two ends.
    public static func mix(_ a: URL, _ b: URL, to out: URL, gainB: Float = 1.0, offsetB: Double = 0) throws {
        let fa = try AVAudioFile(forReading: a), fb = try AVAudioFile(forReading: b)
        let rate = 44_100.0
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return }
        let engine = AVAudioEngine()
        let pa = AVAudioPlayerNode(), pb = AVAudioPlayerNode()
        engine.attach(pa); engine.attach(pb)
        engine.connect(pa, to: engine.mainMixerNode, format: fa.processingFormat)
        engine.connect(pb, to: engine.mainMixerNode, format: fb.processingFormat)
        try engine.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: 8192)
        try engine.start()
        defer { engine.stop() }
        pb.volume = gainB
        pa.scheduleFile(fa, at: nil)
        let bRate = fb.processingFormat.sampleRate
        pb.scheduleFile(fb, at: offsetB > 0 ? AVAudioTime(sampleTime: AVAudioFramePosition(offsetB * bRate), atRate: bRate) : nil)
        pa.play(); pb.play()
        let seconds = max(Double(fa.length) / fa.processingFormat.sampleRate, offsetB + Double(fb.length) / bRate)
        let total = AVAudioFramePosition(seconds * rate)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                                       AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue]
        let writer = try AVAudioFile(forWriting: out, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buf = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: engine.manualRenderingMaximumFrameCount)
        else { return }
        while engine.manualRenderingSampleTime < total {
            let n = AVAudioFrameCount(min(Int64(buf.frameCapacity), total - engine.manualRenderingSampleTime))
            switch try engine.renderOffline(n, to: buf) {
            case .success:
                if let ch = buf.floatChannelData?[0] {   // keep the sum from clipping when both sides talk at once
                    for i in 0..<Int(buf.frameLength) { ch[i] = max(-1, min(1, ch[i])) }
                }
                try writer.write(from: buf)
            case .error: throw PipelineError.transcription(String(localized: "合成录音失败"))
            default: continue
            }
        }
    }
}

public extension Meeting {
    /// Files of the n-th recorded part (n ≥ 2) of a meeting you left and rejoined.
    func partMicURL(_ n: Int) -> URL { folder.appendingPathComponent("part\(n)-mic.m4a") }
    func partSystemURL(_ n: Int) -> URL { folder.appendingPathComponent("part\(n)-system.m4a") }

    /// Append part n to `audioFile`: mic + computer sound of the part are mixed first (when there is computer
    /// sound), then the part is joined to the end of the recording so far. On failure the existing recording
    /// stays untouched and the part's files are kept in the meeting folder.
    func appendPart(_ n: Int) throws {
        let fm = FileManager.default
        let mic = partMicURL(n), sys = partSystemURL(n)
        guard fm.fileExists(atPath: mic.path) else { return }
        var part = mic
        let mixed = folder.appendingPathComponent("part\(n).m4a")
        if fm.fileExists(atPath: sys.path) {
            try? fm.removeItem(at: mixed)
            do { try AudioMixer.mix(mic, sys, to: mixed); part = mixed } catch { part = mic }
        }
        guard fm.fileExists(atPath: audioURL.path) else { try fm.copyItem(at: part, to: audioURL); return }
        let tmp = folder.appendingPathComponent("audio-joining.m4a")
        try? fm.removeItem(at: tmp)
        do {
            try AudioMixer.concat(audioURL, part, to: tmp)
            _ = try fm.replaceItemAt(audioURL, withItemAt: tmp)
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }

    /// Mix the computer sound into the recording: audio.m4a (mic) -> audio-mic.m4a, mic + system -> audio.m4a.
    /// On failure the microphone recording is put back, so nothing is lost. No-op when there is nothing to mix.
    func mixSystemAudio() throws {
        guard needsMix else { return }
        let fm = FileManager.default
        try fm.moveItem(at: audioURL, to: micAudioURL)
        let tmp = folder.appendingPathComponent("audio-mixing.m4a")
        do {
            try? fm.removeItem(at: tmp)
            try AudioMixer.mix(micAudioURL, systemAudioURL, to: tmp)
            try fm.moveItem(at: tmp, to: audioURL)
        } catch {
            try? fm.removeItem(at: tmp)
            try? fm.moveItem(at: micAudioURL, to: audioURL)
            throw error
        }
    }
}
