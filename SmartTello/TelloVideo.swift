import AVFoundation
import CoreMedia
import Network
import SwiftUI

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

    let view = VideoView()
    private let renderer: AVSampleBufferVideoRenderer
    private let queue = DispatchQueue(label: "tello.video")
    private var listener: NWListener?
    private var connection: NWConnection?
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

    init() {
        renderer = view.displayLayer.sampleBufferRenderer
    }

    func start() {
        queue.async { self.startListener() }
        startStats()
    }

    /// Rebuilds the UDP listener (after a Wi-Fi change the old one can go stale).
    func restart() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            self.connection?.cancel()
            self.connection = nil
            self.queue.asyncAfter(deadline: .now() + 0.3) { self.startListener() }
        }
    }

    private func startListener() {
        guard listener == nil else { return }
        do {
            let params = NWParameters.udp
            params.requiredInterfaceType = .wifi
            let l = try NWListener(using: params, on: 11111)
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.stateUpdateHandler = { state in FileLog.shared.log("video", "listener \(state)") }
            l.start(queue: queue)
            listener = l
        } catch {
            FileLog.shared.log("video", "listener failed: \(error)")
        }
    }

    private func startStats() {
        guard statsTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let fps = self.frames / 2
            if self.packets > 0 || self.totalPackets > 0 {
                FileLog.shared.log("video", "fps=\(fps) packets=\(self.packets) dropped=\(self.dropped)")
            }
            DispatchQueue.main.async { self.hasVideo = fps > 0 }
            self.packets = 0; self.frames = 0; self.dropped = 0
        }
        timer.resume()
        statsTimer = timer
    }

    // MARK: Network

    private func accept(_ c: NWConnection) {
        FileLog.shared.log("video", "stream from \(c.endpoint)")
        connection?.cancel()
        connection = c
        buf.removeAll()
        seenIDR = false
        c.start(queue: queue)
        receive(c)
    }

    private func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data { self.feed(data) }
            if error == nil {
                self.receive(c)
            } else {
                FileLog.shared.log("video", "receive error: \(error!)")
            }
        }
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
        switch first & 0x1F {
        case 7:
            if sps != nal { sps = nal; format = nil }
        case 8:
            if pps != nal { pps = nal; format = nil }
        case 5:
            if format == nil { makeFormat() }
            seenIDR = true
            enqueue(nal)
        case 1:
            if seenIDR { enqueue(nal) }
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

    private func enqueue(_ nal: [UInt8]) {
        guard let format else { return }
        if renderer.status == .failed {
            FileLog.shared.log("video", "renderer failed: \(String(describing: renderer.error)); flushing")
            renderer.flush()
            seenIDR = false
            return
        }
        guard renderer.isReadyForMoreMediaData else { dropped += 1; return }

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
        guard st == noErr, let sample else { return }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        renderer.enqueue(sample)
        frames += 1
    }
}
