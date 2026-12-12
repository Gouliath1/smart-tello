import AVFoundation
import CoreImage
import CoreMedia
import Network
import SwiftUI
import VideoToolbox

/// UIView backed by an AVSampleBufferDisplayLayer, which decodes and shows H.264 sample buffers.
final class VideoView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        displayLayer.videoGravity = .resizeAspect
        backgroundColor = .black
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

struct VideoSurface: UIViewRepresentable {
    let view: VideoView
    func makeUIView(context: Context) -> VideoView { view }
    func updateUIView(_ uiView: VideoView, context: Context) {}
}

/// Receives the Tello's raw H.264 stream on UDP 11111 (after `streamon`), splits it into NAL units
/// and feeds them to the display layer.
final class TelloVideo: ObservableObject {
    @Published private(set) var hasVideo = false
    @Published private(set) var recording = false
    @Published private(set) var recordStart: Date?

    let view = VideoView()
    private let renderer: AVSampleBufferVideoRenderer
    private let queue = DispatchQueue(label: "tello.video")
    private var statsTimer: DispatchSourceTimer?

    // Everything below is only touched on `queue`.
    private var buf: [UInt8] = []
    private var sps: [UInt8]?
    private var pps: [UInt8]?
    private var format: CMVideoFormatDescription?
    private var seenIDR = false
    private var packets = 0
    private var frames = 0
    private var dropped = 0
    private var totalPackets = 0
    // Diagnostics, logged every 2 s: where do frames go missing?
    private var nalsIn = 0          // video slices seen in the stream
    private var skippedWaiting = 0  // slices ignored while waiting for a keyframe
    private var skippedNoFormat = 0
    private var sampleFailed = 0
    private let decodeErrors = ManagedAtomicCounter()  // frames the decoder reported as damaged
    private var maxGapMs = 0        // longest wait between two slices
    private var lastSliceAt: Date?

    // Snapshots: a hardware decoder runs alongside the display layer and keeps the newest frame.
    private var vtSession: VTDecompressionSession?
    private var vtFormat: CMVideoFormatDescription?
    private var latest: CVPixelBuffer?
    private var latestKey: (buffer: CVPixelBuffer, at: Date)?  // newest keyframe: coded on its own, so no smear from lost packets
    private let latestLock = NSLock()
    var onNeedKeyframe: (() -> Void)?        // set from the main thread; asks the drone for a fresh keyframe
    private var lastKeyRequest = Date.distantPast
    private var keyRequests = 0
    private let ciContext = CIContext()

    // Recording: the H.264 samples go to an MP4 as they are, with no re-encoding. Starts at the next keyframe.
    private var wantRecording = false
    private var writer: AVAssetWriter?
    private var writerInput: AVAssetWriterInput?

    init() {
        renderer = view.displayLayer.sampleBufferRenderer
    }

    func start() {
        queue.async { self.startListener() }
        startStats()
    }

    /// Rebuilds the UDP socket (after a Wi-Fi change the old one can go stale).
    func restart() {
        queue.async {
            self.closeSocket()
            self.queue.asyncAfter(deadline: .now() + 0.3) { self.startListener() }
        }
    }

    private var sock: Int32 = -1
    private var maxLagMs = 0  // longest wait between a datagram arriving and being processed

    private func closeSocket() {
        if sock >= 0 { shutdown(sock, SHUT_RDWR); close(sock); sock = -1 }  // ends the read loop
        buf.removeAll()
        seenIDR = false
    }

    /// Plain BSD socket with a big receive buffer, read on its own thread. The kernel keeps datagrams
    /// while the app is busy, so a stall can't drop video packets.
    private func startListener() {
        guard sock < 0 else { return }
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { FileLog.shared.log("video", "socket failed: \(errno)"); return }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        var size: Int32 = 4 * 1024 * 1024
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
        var got: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_RCVBUF, &got, &len)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(11111).bigEndian
        addr.sin_addr.s_addr = INADDR_ANY
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else {
            FileLog.shared.log("video", "bind 11111 failed: \(errno)")
            close(fd)
            return
        }
        sock = fd
        FileLog.shared.log("video", "socket ready on 11111, receive buffer \(got) bytes")
        let thread = Thread { [weak self] in
            var chunk = [UInt8](repeating: 0, count: 2048)
            while true {
                let n = recv(fd, &chunk, chunk.count, 0)
                if n < 0 { if errno == EINTR { continue }; break }
                if n == 0 { continue }
                let data = Data(chunk[0..<n])
                let at = Date()
                guard let self else { break }
                self.queue.async {
                    self.maxLagMs = max(self.maxLagMs, Int(Date().timeIntervalSince(at) * 1000))
                    self.feed(data)
                }
            }
            FileLog.shared.log("video", "read loop ended")
        }
        thread.name = "tello.video.recv"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func takeKeyRequests() -> Int {
        latestLock.lock(); defer { latestLock.unlock() }
        let n = keyRequests; keyRequests = 0; return n
    }

    private func startStats() {
        guard statsTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let fps = self.frames / 2
            if self.packets > 0 || self.totalPackets > 0 {
                FileLog.shared.log("video", "fps=\(fps) packets=\(self.packets) dropped=\(self.dropped) slices=\(self.nalsIn) waitingKeyframe=\(self.skippedWaiting) noFormat=\(self.skippedNoFormat) badSample=\(self.sampleFailed) decodeErrors=\(self.decodeErrors.reset()) keyReq=\(self.takeKeyRequests()) maxGap=\(self.maxGapMs)ms lag=\(self.maxLagMs)ms")
            }
            DispatchQueue.main.async { self.hasVideo = fps > 0 }
            self.packets = 0; self.frames = 0; self.dropped = 0
            self.nalsIn = 0; self.skippedWaiting = 0; self.skippedNoFormat = 0; self.sampleFailed = 0; self.maxGapMs = 0; self.maxLagMs = 0
        }
        timer.resume()
        statsTimer = timer
    }

    private func feed(_ data: Data) {
        packets += 1
        totalPackets += 1
        if totalPackets == 1 { FileLog.shared.log("video", "first packet, \(data.count) bytes") }
        buf.append(contentsOf: data)
        splitNALs()
    }

    // MARK: H.264

    /// Splits the byte stream on 00 00 01 start codes; a NAL is complete once the next start code appears.
    private func splitNALs() {
        var starts: [Int] = []
        var i = 0
        let n = buf.count
        while i + 2 < n {
            if buf[i + 2] > 1 { i += 3 }
            else if buf[i] == 0 && buf[i + 1] == 0 && buf[i + 2] == 1 { starts.append(i); i += 3 }
            else { i += 1 }
        }
        guard let last = starts.last else {
            if buf.count > 2_000_000 { buf.removeAll() }
            return
        }
        for k in 0..<(starts.count - 1) {
            var end = starts[k + 1]
            while end > starts[k] + 3, buf[end - 1] == 0 { end -= 1 }  // trailing zeros / 4-byte start code
            handle(Array(buf[(starts[k] + 3)..<end]))
        }
        buf.removeFirst(last)
    }

    private func handle(_ nal: [UInt8]) {
        guard let first = nal.first else { return }
        let type = first & 0x1F
        if type == 1 || type == 5 {
            nalsIn += 1
            let now = Date()
            if let last = lastSliceAt { maxGapMs = max(maxGapMs, Int(now.timeIntervalSince(last) * 1000)) }
            lastSliceAt = now
        }
        switch type {
        case 7:
            if sps != nal { sps = nal; format = nil }
        case 8:
            if pps != nal { pps = nal; format = nil }
        case 5:
            if format == nil { makeFormat() }
            seenIDR = true
            enqueue(nal, key: true)
        case 1:
            if seenIDR { enqueue(nal, key: false) } else { skippedWaiting += 1 }
        default:
            break
        }
    }

    private func makeFormat() {
        guard let sps, let pps else { return }
        var fmt: CMVideoFormatDescription?
        let status = sps.withUnsafeBufferPointer { s in
            pps.withUnsafeBufferPointer { p in
                let pointers: [UnsafePointer<UInt8>] = [s.baseAddress!, p.baseAddress!]
                let sizes = [s.count, p.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2,
                    parameterSetPointers: pointers, parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4, formatDescriptionOut: &fmt)
            }
        }
        guard status == noErr, let fmt else {
            FileLog.shared.log("video", "format description failed: \(status)")
            return
        }
        format = fmt
        let d = CMVideoFormatDescriptionGetDimensions(fmt)
        FileLog.shared.log("video", "format \(d.width)x\(d.height)")
    }

    private func enqueue(_ nal: [UInt8], key: Bool) {
        guard let format else { skippedNoFormat += 1; return }

        let n = UInt32(nal.count)
        var avcc: [UInt8] = [UInt8(n >> 24), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)]
        avcc.append(contentsOf: nal)

        var block: CMBlockBuffer?
        let blockStatus = avcc.withUnsafeBytes { raw -> OSStatus in
            var st = CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count,
                blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                dataLength: avcc.count, flags: 0, blockBufferOut: &block)
            if st == kCMBlockBufferNoErr, let block {
                st = CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block,
                                                   offsetIntoDestination: 0, dataLength: avcc.count)
            }
            return st
        }
        guard blockStatus == kCMBlockBufferNoErr, let block else { return }

        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var size = avcc.count
        var sample: CMSampleBuffer?
        let st = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard st == noErr, let sample else { sampleFailed += 1; return }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            if !key {  // tells the MP4 writer this frame depends on earlier ones
                CFDictionarySetValue(dict,
                                     Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                                     Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
        }
        decode(sample, format, key: key)
        if wantRecording || writer != nil { record(sample, key: key) }

        if renderer.status == .failed {
            FileLog.shared.log("video", "renderer failed: \(String(describing: renderer.error)); flushing")
            renderer.flush()
            seenIDR = false
            return
        }
        guard renderer.isReadyForMoreMediaData else { dropped += 1; return }
        renderer.enqueue(sample)
        frames += 1
    }

    // MARK: Snapshot

    private func decode(_ sample: CMSampleBuffer, _ format: CMVideoFormatDescription, key: Bool) {
        if vtSession == nil || vtFormat.map({ !CMFormatDescriptionEqual($0, otherFormatDescription: format) }) ?? true {
            if let old = vtSession { VTDecompressionSessionInvalidate(old) }
            var session: VTDecompressionSession?
            let attrs: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA]
            let st = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format,
                                                  decoderSpecification: nil, imageBufferAttributes: attrs as CFDictionary,
                                                  outputCallback: nil, decompressionSessionOut: &session)
            guard st == noErr else { FileLog.shared.log("video", "snapshot decoder failed: \(st)"); vtSession = nil; return }
            vtSession = session
            vtFormat = format
        }
        guard let vtSession else { return }
        VTDecompressionSessionDecodeFrame(vtSession, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { [weak self] status, _, image, _, _ in
            guard let self else { return }
            if status != noErr { self.decodeErrors.increment(status); self.requestKeyframeIfDue(); return }
            guard let image else { return }
            self.latestLock.lock()
            self.latest = image
            if key { self.latestKey = (image, Date()) }
            self.latestLock.unlock()
        }
    }

    /// Damaged frame seen: ask for a keyframe, at most 4 times a second.
    private func requestKeyframeIfDue() {
        latestLock.lock()
        let due = Date().timeIntervalSince(lastKeyRequest) > 0.25
        if due { lastKeyRequest = Date(); keyRequests += 1 }
        latestLock.unlock()
        if due { DispatchQueue.main.async { self.onNeedKeyframe?() } }
    }

    /// A recent decoded frame as an image, or nil when there is no video yet.
    func snapshot(_ done: @escaping (UIImage?) -> Void) {
        queue.async {
            self.latestLock.lock()
            // Prefer a recent keyframe (sharper, and free of damage from lost packets); else the newest frame.
            let buffer: CVPixelBuffer? = {
                if let k = self.latestKey, Date().timeIntervalSince(k.at) < 2 { return k.buffer }
                return self.latest
            }()
            self.latestLock.unlock()
            var image: UIImage?
            if let buffer {
                let ci = CIImage(cvPixelBuffer: buffer)
                if let cg = self.ciContext.createCGImage(ci, from: ci.extent) { image = UIImage(cgImage: cg) }
            }
            DispatchQueue.main.async { done(image) }
        }
    }

    // MARK: Recording

    func startRecording() {
        queue.async {
            guard !self.wantRecording, self.writer == nil else { return }
            self.wantRecording = true
            FileLog.shared.log("video", "recording requested (starts at next keyframe)")
        }
    }

    /// Finishes the file and hands back its URL (nil if nothing was recorded).
    func stopRecording(_ done: @escaping (URL?) -> Void) {
        queue.async {
            self.wantRecording = false
            guard let writer = self.writer, let input = self.writerInput else {
                DispatchQueue.main.async { self.recording = false; self.recordStart = nil; done(nil) }
                return
            }
            self.writer = nil
            self.writerInput = nil
            input.markAsFinished()
            writer.finishWriting {
                let ok = writer.status == .completed
                FileLog.shared.log("video", "recording finished ok=\(ok) \(writer.error.map { "\($0)" } ?? "")")
                DispatchQueue.main.async {
                    self.recording = false
                    self.recordStart = nil
                    done(ok ? writer.outputURL : nil)
                }
            }
        }
    }

    private func record(_ sample: CMSampleBuffer, key: Bool) {
        if writer == nil {
            guard wantRecording, key, let format else { return }  // wait for a keyframe
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("tello-\(Int(Date().timeIntervalSince1970)).mp4")
            try? FileManager.default.removeItem(at: url)
            do {
                let w = try AVAssetWriter(outputURL: url, fileType: .mp4)
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
                input.expectsMediaDataInRealTime = true
                guard w.canAdd(input) else { wantRecording = false; return }
                w.add(input)
                guard w.startWriting() else { wantRecording = false; return }
                w.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sample))
                writer = w
                writerInput = input
                wantRecording = false
                FileLog.shared.log("video", "recording to \(url.lastPathComponent)")
                DispatchQueue.main.async { self.recording = true; self.recordStart = Date() }
            } catch {
                FileLog.shared.log("video", "recording failed to start: \(error)")
                wantRecording = false
                return
            }
        }
        guard let writer, let input = writerInput else { return }
        if writer.status == .failed {
            FileLog.shared.log("video", "writer failed: \(String(describing: writer.error))")
            self.writer = nil; writerInput = nil
            DispatchQueue.main.async { self.recording = false; self.recordStart = nil }
            return
        }
        if input.isReadyForMoreMediaData { input.append(sample) }
    }
}

/// Tiny thread-safe counter (the decoder reports on its own thread).
final class ManagedAtomicCounter {
    private var value = 0
    private let lock = NSLock()
    private var codes: [Int32: Int] = [:]
    func increment(_ code: OSStatus) { lock.lock(); value += 1; codes[code, default: 0] += 1; lock.unlock() }
    /// Returns "count" or "count(code:n,…)" and starts again from zero.
    func reset() -> String {
        lock.lock(); defer { lock.unlock() }
        let v = value
        let detail = codes.map { "\($0.key):\($0.value)" }.sorted().joined(separator: ",")
        value = 0; codes = [:]
        return v == 0 ? "0" : "\(v)(\(detail))"
    }
}
