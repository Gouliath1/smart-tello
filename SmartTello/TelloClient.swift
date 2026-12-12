import Foundation
import Network

/// Talks to the Tello over UDP (SDK 1.3): commands go to 192.168.10.1:8889, replies come back on the same socket.
@MainActor
final class TelloClient: ObservableObject {
    struct LogLine: Identifiable {
        enum Kind { case sent, heard, error }
        let id = UUID()
        let text: String
        let kind: Kind
    }

    /// One thing the user asked for (by voice or button) and how it went.
    struct Action: Identifiable {
        enum State { case sending, ok, failed(String) }
        let id = UUID()
        let heard: String?   // what the mic understood; nil for buttons
        let command: String
        var state: State
    }

    @Published private(set) var actions: [Action] = []  // newest first
    @Published private(set) var connected = false
    @Published private(set) var battery: Int?
    @Published private(set) var log: [LogLine] = []
    @Published private(set) var cameraOn = true
    /// Experimental: after Emergency, restart the blades near the floor so the drone lands softer.
    /// Video bitrate for the Tello: 5 = 5 Mbps (sharpest), 3 = 3 Mbps, 0 = let the drone choose.
    @Published var videoBitrate: Int = UserDefaults.standard.object(forKey: "videoBitrate") as? Int ?? 5 {
        didSet {
            UserDefaults.standard.set(videoBitrate, forKey: "videoBitrate")
            if connected && cameraOn { Task { _ = await request("setbitrate \(videoBitrate)", timeout: 2) } }  // applies live
        }
    }

    @Published var softEmergency: Bool = UserDefaults.standard.bool(forKey: "softEmergency") {
        didSet { UserDefaults.standard.set(softEmergency, forKey: "softEmergency") }
    }
    @Published private(set) var flying = false  // best guess from the last takeoff/land that the drone accepted
    @Published var speed: Double = 50  // % of full speed at full stick deflection

    /// Directions currently held (button) or pulsed (voice), with when they started.
    private var active: [Direction: Date] = [:]
    private var rcTask: Task<Void, Never>?
    private let voicePulse: TimeInterval = 0.7
    private var leftStick = CGPoint.zero   // x = turn, y = up/down
    private var rightStick = CGPoint.zero  // x = left/right, y = forward/back
    private var stickWasActive = false
    private var currentRC = [0, 0, 0, 0]  // what is actually being sent (ramped)
    private var needsInit = true
    private var missed = 0  // consecutive unanswered keepalive requests
    private var startedAt = Date.distantPast
    private var reconnectScheduled = false
    /// The Tello sends replies to the source port it first heard `command` from, so we always use the same one.
    private let localPort: NWEndpoint.Port = 9000
    private let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
    private var lastNetwork = ""
    /// Called whenever the connection is rebuilt, so the video listener can be rebuilt too.
    var onReset: (() -> Void)?

    private var conn: NWConnection?
    private var pending: (id: Int, cont: CheckedContinuation<String, Never>)?
    private var nextID = 0
    private var busy = false
    private var gate: [CheckedContinuation<Void, Never>] = []
    private var keepalive: Task<Void, Never>?

    // MARK: Lifecycle

    func start() {
        startMonitoring()
        startStateListener()
        guard conn == nil else { return }
        FileLog.shared.log("net", "connecting to 192.168.10.1:8889 from local port \(localPort) (Wi-Fi only)")
        startedAt = Date()
        let params = NWParameters.udp
        params.requiredInterfaceType = .wifi
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.any), port: localPort)
        let c = NWConnection(host: "192.168.10.1", port: 8889, using: params)
        c.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in self?.handle(state) }
        }
        c.start(queue: .global(qos: .userInitiated))
        conn = c
        receive()
    }

    func reconnect(_ reason: String = "manual") {
        guard !reconnectScheduled else { return }
        reconnectScheduled = true
        FileLog.shared.log("net", "reconnect (\(reason))")
        keepalive?.cancel()
        conn?.cancel()
        conn = nil
        connected = false
        missed = 0
        if let p = pending {
            pending = nil
            p.cont.resume(returning: "timeout")
        }
        Task {
            // Give the old socket a moment to release the local port.
            try? await Task.sleep(nanoseconds: 400_000_000)
            reconnectScheduled = false
            start()
            onReset?()
        }
    }

    /// Call when the app returns to the foreground (the user may have just joined the Tello Wi-Fi).
    func appBecameActive() {
        // Skip the activation that happens at launch; start() already connected.
        if !connected, Date().timeIntervalSince(startedAt) > 5 { reconnect("app active") }
    }

    /// Rebuilds the sockets whenever the Wi-Fi network changes (e.g. home Wi-Fi to TELLO-xxxx).
    private func startMonitoring() {
        guard lastNetwork.isEmpty else { return }
        lastNetwork = "unknown"
        monitor.pathUpdateHandler = { [weak self] path in
            let id = path.status == .satisfied
                ? path.gateways.map { "\($0)" }.joined(separator: ",") + "|" + path.availableInterfaces.map(\.name).joined(separator: ",")
                : "down"
            Task { @MainActor in self?.networkChanged(id) }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    private func networkChanged(_ id: String) {
        defer { lastNetwork = id }
        guard lastNetwork != "unknown" else { return }  // first report at launch
        guard id != lastNetwork else { return }
        FileLog.shared.log("net", "wifi network changed: \(lastNetwork) -> \(id)")
        if id == "down" { connected = false } else { reconnect("network changed") }
    }

    private func handle(_ state: NWConnection.State) {
        FileLog.shared.log("net", "state \(state)")
        switch state {
        case .ready:
            FileLog.shared.log("net", "local endpoint: \(String(describing: conn?.currentPath?.localEndpoint))")
            keepalive?.cancel()
            keepalive = Task { [weak self] in
                // "command" enters SDK mode; then poll battery every 5 s so the Tello never auto-lands on idle.
                guard let self else { return }
                self.needsInit = true
                while !Task.isCancelled {
                    if self.needsInit {
                        let r = await self.request("command", timeout: 3)
                        guard r == "ok" else {
                            self.connected = false
                            self.missed += 1
                            if self.missed >= 6 {  // socket may be stale after a Wi-Fi change: rebuild it
                                self.reconnect("no answer after \(self.missed) tries")
                                return
                            }
                            try? await Task.sleep(nanoseconds: 2_000_000_000)
                            continue
                        }
                        self.missed = 0
                        self.needsInit = false
                        if self.cameraOn { _ = await self.startStream() }
                    }
                    let r = await self.request("battery?", timeout: 3)
                    let ok = r != "timeout"
                    if ok != self.connected { FileLog.shared.log("net", ok ? "tello responding" : "tello NOT responding") }
                    self.connected = ok
                    if !ok {
                        self.needsInit = true
                    } else {
                        self.missed = 0
                    }  // re-enter SDK mode when it comes back
                    if let b = Int(r) { self.battery = b }
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                }
            }
        case .failed(let error):
            connected = false
            addLog("Network: \(error.localizedDescription)", .error)
            Task {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                self.reconnect()
            }
        case .waiting(let error):
            connected = false
            addLog("Network: \(error.localizedDescription)", .error)
        default:
            break
        }
    }

    private func receive() {
        conn?.receiveMessage { [weak self] data, _, _, error in
            Task { @MainActor in
                guard let self else { return }
                if let data, let text = String(data: data, encoding: .utf8) {
                    self.deliver(text.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                if error == nil { self.receive() }
            }
        }
    }

    private func deliver(_ reply: String) {
        guard let p = pending else {
            FileLog.shared.log("udp<", "unmatched reply: \(reply)")
            return
        }
        pending = nil
        p.cont.resume(returning: reply)
    }

    // MARK: Sending

    private func rawSend(_ cmd: String, quiet: Bool = false) {
        if !quiet && cmd != "battery?" { FileLog.shared.log("udp>", cmd) }
        conn?.send(content: Data(cmd.utf8), completion: .contentProcessed { error in
            if let error { FileLog.shared.log("udp>", "send error for \(cmd): \(error)") }
        })
    }

    private func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { gate.append($0) }
    }

    private func release() {
        if gate.isEmpty { busy = false } else { gate.removeFirst().resume() }
    }

    /// Sends one command and waits for the Tello's reply. Commands are serialized.
    private func request(_ cmd: String, timeout: TimeInterval) async -> String {
        let queuedAt = Date()
        await acquire()
        defer { release() }
        let sentAt = Date()
        let reply: String = await withCheckedContinuation { cont in
            nextID += 1
            let id = nextID
            pending = (id, cont)
            rawSend(cmd)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard let self, let p = self.pending, p.id == id else { return }
                self.pending = nil
                p.cont.resume(returning: "timeout")
            }
        }
        if cmd != "battery?" || reply == "timeout" {
            let waited = Int(sentAt.timeIntervalSince(queuedAt) * 1000)
            let took = Int(Date().timeIntervalSince(sentAt) * 1000)
            FileLog.shared.log("udp<", "\(cmd) -> \(reply)  (took \(took) ms, waited \(waited) ms in queue)")
        }
        return reply
    }

    /// Runs an intent. Emergency and stop skip the queue so they act immediately.
    func perform(_ intent: Intent, heard: String? = nil) {
        if let heard { addLog("“\(heard)”", .heard) }
        FileLog.shared.log("cmd", "perform \(intent.label) via \(heard == nil ? "button" : "voice")")
        if case .emergency = intent {} else { catchTask?.cancel() }  // any other command ends a catch attempt
        let id = begin(heard: heard, command: intent.label)
        switch intent {
        case .emergency:
            let h0 = knownHeightCm()
            let t0 = Date()
            rawSend("emergency")  // first, nothing may delay the cut
            releaseAll()
            flying = false
            if softEmergency { catchTask = Task { await self.catchFall(from: h0, at: t0) } }
            needsInit = true  // re-enter SDK mode afterwards
            finish(id, .ok)
        case .stop:
            // The standard Tello has no `stop` command; zero speeds make it hover.
            if heard != nil && sticksActive {
                dropVoiceMoves()  // spoken "stop" ends voice moves but doesn't fight a finger on the sticks
            } else {
                releaseAll()
                hover()
            }
            finish(id, .ok)
        case .move(let d):
            if heard != nil && sticksActive {
                // A held stick wins; also keeps misheard words from nudging the drone mid-flight.
                FileLog.shared.log("move", "ignored voice \(d.rawValue): stick in use")
                finish(id, .failed("ignored, stick in use"))
            } else {
                pulse(d)
                finish(id, .ok)
            }
        case .photo, .record:
            finish(id, .ok)  // handled by the screen (needs the video), nothing for the drone
        case .turn, .go:
            if heard != nil && sticksActive {
                FileLog.shared.log("move", "ignored voice \(intent.label): stick in use")
                finish(id, .failed("ignored, stick in use"))
                return
            }
            dropVoiceMoves()
            hover()  // settle first: the drone ignores or aborts these if rc packets keep arriving
            let cmd = intent.sdk(step: 0)
            Task {
                let reply = await request(cmd, timeout: 20)
                if reply == "ok" {
                    finish(id, .ok)
                    addLog("\(cmd): ok", .sent)
                } else {
                    let why = reply == "timeout" ? "no answer from the drone" : "drone said “\(reply)”"
                    finish(id, .failed(why))
                    addLog("\(cmd): \(why)", .error)
                }
            }
        case .takeoff, .land:
            if case .takeoff = intent { dropVoiceMoves() } else { releaseAll() }  // takeoff keeps held sticks
            let cmd = intent.sdk(step: 0)
            Task {
                let reply = await request(cmd, timeout: 15)
                if reply == "ok" {
                    if case .takeoff = intent { flying = true } else { flying = false }
                    finish(id, .ok)
                    addLog("\(cmd): ok", .sent)
                    return
                }
                var why = reply == "timeout" ? "no answer from the drone" : "drone said “\(reply)”"
                if reply != "timeout" { why += await diagnostics() }
                finish(id, .failed(why))
                addLog("\(cmd): \(why)", .error)
            }
        }
    }

    // MARK: Flight state (UDP 8890) and soft emergency

    private var stateListener: NWListener?
    @Published private(set) var heightCm: Int?  // from the state stream, in cm
    private var heightAt = Date.distantPast
    private var catchTask: Task<Void, Never>?
    private static let catchMinCm = 100.0      // below this, don't bother: let it fall
    private static let catchTriggerCm = 80.0   // restart blades when the drone is about this high

    /// Latest height from the drone's state stream, if it is fresh.
    private func knownHeightCm() -> Int? {
        Date().timeIntervalSince(heightAt) < 1 ? heightCm : nil
    }

    private func startStateListener() {
        guard stateListener == nil else { return }
        do {
            let params = NWParameters.udp
            params.requiredInterfaceType = .wifi
            let l = try NWListener(using: params, on: 8890)
            l.newConnectionHandler = { [weak self] c in
                c.start(queue: .global())
                self?.receiveState(c)
            }
            l.start(queue: .global())
            stateListener = l
            FileLog.shared.log("state", "listening on 8890")
        } catch {
            FileLog.shared.log("state", "listener failed: \(error)")
        }
    }

    private nonisolated func receiveState(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            if let data, let text = String(data: data, encoding: .utf8) {
                // "pitch:0;roll:0;...;h:20;...": h is height in cm
                for pair in text.split(separator: ";") {
                    let kv = pair.split(separator: ":")
                    if kv.count == 2, kv[0] == "h", let h = Int(kv[1]) {
                        Task { @MainActor in
                            if self?.heightCm != h { self?.heightCm = h }
                            self?.heightAt = Date()
                        }
                    }
                }
            }
            if error == nil { self?.receiveState(c) } else { c.cancel() }
        }
    }

    /// After Emergency: estimate the fall, and when the drone is near the floor restart the blades
    /// (`takeoff` spins them up), then land. Unverified on hardware; everything is logged for tuning.
    private func catchFall(from h0: Int?, at t0: Date) async {
        guard let h0, Double(h0) >= Self.catchMinCm else {
            FileLog.shared.log("soft", "skipped: height \(h0.map(String.init) ?? "unknown") cm, too low or unknown")
            addLog("soft emergency skipped (height \(h0.map { "\($0) cm" } ?? "unknown"))", .error)
            return
        }
        FileLog.shared.log("soft", "armed: fell from \(h0) cm, restart at \(Int(Self.catchTriggerCm)) cm")
        var lastLog = 0.0
        while !Task.isCancelled {
            let t = Date().timeIntervalSince(t0)
            if t > 2.5 { FileLog.shared.log("soft", "gave up after \(t) s"); return }
            var h = Double(h0) - 490 * t * t  // free fall, in cm
            if heightAt > t0 { h = min(h, Double(heightCm ?? Int(h))) }  // trust a lower live reading
            if t - lastLog > 0.05 {
                lastLog = t
                FileLog.shared.log("soft", String(format: "t=%.2f est/live h=%.0f cm", t, h))
            }
            if h <= Self.catchTriggerCm {
                FileLog.shared.log("soft", String(format: "restart blades at t=%.2f, h=%.0f cm", t, h))
                addLog("soft emergency: restarting blades", .sent)
                rawSend("command")
                rawSend("takeoff")
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                if !Task.isCancelled {
                    rawSend("land")
                    FileLog.shared.log("soft", "land sent")
                }
                return
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func hover() {
        currentRC = [0, 0, 0, 0]  // stop ramping, brake at once
        FileLog.shared.log("udp>", "rc 0 0 0 0 (hover)")
        rawSend("rc 0 0 0 0", quiet: true)
        rawSend("rc 0 0 0 0", quiet: true)
    }

    /// Asked after the drone refuses a command, to help explain why.
    private func diagnostics() async -> String {
        let b = await request("battery?", timeout: 2)
        let t = await request("temp?", timeout: 2)
        FileLog.shared.log("diag", "after refusal: battery=\(b) temp=\(t)")
        return " (battery \(b), temp \(t))"
    }

    private func begin(heard: String?, command: String) -> UUID {
        let a = Action(heard: heard, command: command, state: .sending)
        actions.insert(a, at: 0)
        if actions.count > 20 { actions.removeLast() }
        return a.id
    }

    private func finish(_ id: UUID, _ state: Action.State) {
        if let i = actions.firstIndex(where: { $0.id == id }) { actions[i].state = state }
    }

    // MARK: Continuous movement (rc)

    /// Joystick input, each axis -1...1 (up and right positive).
    func setLeftStick(_ x: CGFloat, _ y: CGFloat) { leftStick = deadzone(x, y); sticksChanged("left") }
    func setRightStick(_ x: CGFloat, _ y: CGFloat) { rightStick = deadzone(x, y); sticksChanged("right") }

    private func deadzone(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: abs(x) < 0.12 ? 0 : x, y: abs(y) < 0.12 ? 0 : y)
    }

    private var sticksActive: Bool { leftStick != .zero || rightStick != .zero }

    private func sticksChanged(_ which: String) {
        if sticksActive != stickWasActive {
            stickWasActive = sticksActive
            FileLog.shared.log("move", sticksActive ? "sticks active (\(which))" : "sticks released")
        }
        if sticksActive { ensureRC() }
    }

    /// Voice command: move in `d` for a short burst.
    private func pulse(_ d: Direction) {
        let t = Date()
        active[d] = t
        FileLog.shared.log("move", "start \(d.rawValue) speed=\(Int(speed)) via voice (\(voicePulse)s)")
        ensureRC()
        Task {
            try? await Task.sleep(nanoseconds: UInt64(voicePulse * 1_000_000_000))
            drop(d, startedAt: t)
        }
    }

    /// Ends voice-triggered moves only; sticks held by a finger keep going.
    private func dropVoiceMoves() {
        if !active.isEmpty { FileLog.shared.log("move", "drop voice moves") }
        active.removeAll()
    }

    func releaseAll() {
        if !active.isEmpty || sticksActive { FileLog.shared.log("move", "release all") }
        active.removeAll()
        leftStick = .zero
        rightStick = .zero
        stickWasActive = false
    }

    private func drop(_ d: Direction, startedAt t: Date) {
        guard active[d] == t else { return }  // a newer press owns this direction
        active[d] = nil
        FileLog.shared.log("move", "stop \(d.rawValue)")
    }

    /// Wanted rc values [left/right, forward/back, up/down, turn] from sticks and voice pulses.
    private func targetRC() -> [Int] {
        let s = speed
        func dir(_ plus: Direction, _ minus: Direction) -> Int {
            (active[plus] != nil ? Int(s) : 0) - (active[minus] != nil ? Int(s) : 0)
        }
        func clamp(_ v: Int) -> Int { max(-100, min(100, v)) }
        // A finger on a stick owns that axis; voice moves only fill axes the sticks leave idle.
        func axis(_ stick: CGFloat, _ voice: Int) -> Int {
            stick != 0 ? clamp(Int(stick * s)) : clamp(voice)
        }
        return [
            axis(rightStick.x, dir(.right, .left)),
            axis(rightStick.y, dir(.forward, .back)),
            axis(leftStick.y, dir(.up, .down)),
            axis(leftStick.x, 0),
        ]
    }

    /// Moves `c` toward `t` by a limited step, so speed changes ramp instead of jumping.
    private static func approach(_ c: Int, _ t: Int) -> Int {
        if c == t { return c }
        let speedingUp = abs(t) > abs(c) && (c == 0 || (c > 0) == (t > 0))
        let step = speedingUp ? 20 : 40  // brake harder than accelerate
        return c + max(-step, min(step, t - c))
    }

    /// Sends `rc` at 20 Hz while anything is moving or still ramping down, then zeros.
    private func ensureRC() {
        guard rcTask == nil else { return }
        rcTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                let target = self.targetRC()
                let zero = [0, 0, 0, 0]
                if target == zero && self.currentRC == zero { break }
                for i in 0..<4 { self.currentRC[i] = Self.approach(self.currentRC[i], target[i]) }
                let c = self.currentRC
                self.rawSend("rc \(c[0]) \(c[1]) \(c[2]) \(c[3])", quiet: true)
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            guard let self else { return }
            self.rawSend("rc 0 0 0 0", quiet: true)
            self.rawSend("rc 0 0 0 0", quiet: true)
            self.rcTask = nil
        }
    }

    /// Asks for the picture quality chosen in Settings (960x720, 30 fps, bitrate), then starts the stream.
    /// Older firmware may refuse a setting; that is only logged, the stream still starts.
    private func startStream() async -> String {
        for cmd in ["setresolution high", "setfps high", "setbitrate \(videoBitrate)"] {
            let r = await request(cmd, timeout: 2)
            if r != "ok" { FileLog.shared.log("video", "\(cmd) -> \(r)") }
        }
        return await request("streamon", timeout: 3)
    }

    func setCamera(_ on: Bool) {
        cameraOn = on
        Task {
            let reply = on ? await startStream() : await request("streamoff", timeout: 3)
            addLog("camera \(on ? "on" : "off"): \(reply)", reply == "ok" ? .sent : .error)
        }
    }

    func addLog(_ text: String, _ kind: LogLine.Kind) {
        FileLog.shared.log("ui", text)
        log.insert(LogLine(text: text, kind: kind), at: 0)
        if log.count > 40 { log.removeLast() }
    }
}
