import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

/// "Pocket Pilot" (gunmetal): a matte handheld-controller look in cool Rebel-cockpit greys. Flat colours, crisp edges, keys on a hard lip.
/// Every colour carries one meaning: orange = take off, green = land, red = emergency.
enum Theme {
    static let body = Color(hex: 0xC4C8CC)
    static let ink = Color(hex: 0x181A1D)
    static let ink2 = Color(hex: 0x44494F)
    static let recess = Color(hex: 0xA9AEB3)
    static let edge = Color(hex: 0x8A9096)
    static let cap = Color(hex: 0xE9EBED)
    static let capLip = Color(hex: 0x7E848A)
    static let take = Color(hex: 0xFF5B1F)
    static let takeLip = Color(hex: 0xB53A0B)
    static let land = Color(hex: 0x2FBF71)
    static let landLip = Color(hex: 0x1B7A46)
    static let ghost = Color(hex: 0xB0B5BA)
    static let ghostLip = Color(hex: 0x7E848A)
    static let dis = Color(hex: 0xB9BDC1)
    static let disFg = Color(hex: 0x757A80)
    static let disLip = Color(hex: 0xA2A7AC)
    static let red = Color(hex: 0xE5391F)
    static let redLip = Color(hex: 0x8F1D0B)
    static let redText = Color(hex: 0xB82D16)
    static let ok = Color(hex: 0x14803F)
    static let live = Color(hex: 0x35D07F)
    static let bezel = Color(hex: 0x15171A)
}

extension View {
    /// Small monospaced data type: labels, readouts, chips. Sets the design explicitly so the app-wide rounded design doesn't win.
    func dataFont(_ size: CGFloat = 11, _ weight: Font.Weight = .bold) -> some View {
        font(.system(size: size, weight: weight)).fontDesign(.monospaced)
    }
}

// MARK: Keys

/// A physical key: a flat face on a darker lip that sinks when pressed. Disabled keys go flat and grey.
struct KeyFace<Content: View>: View {
    let bg: Color
    let fg: Color
    let lip: Color
    var down = false
    var enabled = true
    var height: CGFloat = 46
    @ViewBuilder let content: Content

    var body: some View {
        content
            .foregroundStyle(enabled ? fg : Theme.disFg)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(RoundedRectangle(cornerRadius: 14).fill(enabled ? bg : Theme.dis))
            .offset(y: down ? 3 : 0)
            .background(RoundedRectangle(cornerRadius: 14).fill(enabled ? lip : Theme.disLip).offset(y: 4))
            .padding(.bottom, 4)
    }
}

struct KeyStyle: ButtonStyle {
    let bg: Color
    let fg: Color
    let lip: Color
    var height: CGFloat = 46

    func makeBody(configuration: Configuration) -> some View {
        KeyButtonBody(configuration: configuration, bg: bg, fg: fg, lip: lip, height: height)
    }
}

private struct KeyButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let bg: Color
    let fg: Color
    let lip: Color
    let height: CGFloat
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        KeyFace(bg: bg, fg: fg, lip: lip, down: configuration.isPressed && enabled, enabled: enabled, height: height) {
            configuration.label
        }
        .animation(.easeOut(duration: 0.06), value: configuration.isPressed)
    }
}

/// Round key with the same hard lip as the rectangular ones.
struct RoundKeyStyle: ButtonStyle {
    let bg: Color
    let lip: Color
    var size: CGFloat = 46

    func makeBody(configuration: Configuration) -> some View {
        RoundKeyBody(configuration: configuration, bg: bg, lip: lip, size: size)
    }
}

private struct RoundKeyBody: View {
    let configuration: ButtonStyleConfiguration
    let bg: Color
    let lip: Color
    let size: CGFloat
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let down = configuration.isPressed && enabled
        ZStack {
            Circle().fill(enabled ? lip : Theme.disLip).offset(y: 4)
            Circle().fill(enabled ? bg : Theme.dis).offset(y: down ? 3 : 0)
            configuration.label.offset(y: down ? 3 : 0).opacity(enabled ? 1 : 0.4)
        }
        .frame(width: size, height: size)
        .padding(.bottom, 4)
        .animation(.easeOut(duration: 0.06), value: configuration.isPressed)
    }
}

struct Banner: Equatable, Identifiable {
    let id = UUID()
    let text: String
    let symbol: String
    let color: Color
    let lip: Color
}

// MARK: Screen

struct ContentView: View {
    @StateObject private var tello = TelloClient()
    @StateObject private var speech = SpeechListener()
    @StateObject private var video = TelloVideo()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showLog = false
    @State private var showSettings = false
    @State private var banner: Banner?
    @State private var flightStart: Date?
    @State private var isLandscape = false
    @State fileprivate var flash = false
    @AppStorage("fullVideo") private var fullVideo = false  // landscape: video behind the controls

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            ZStack {
                Theme.body.ignoresSafeArea()
                if landscape { landscapeLayout } else { portraitLayout }
                if let banner {
                    bannerView(banner)
                        .position(x: geo.size.width / 2, y: geo.size.height * (landscape ? 0.35 : 0.22))
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                        .allowsHitTesting(false)
                }
            }
            .statusBarHidden(landscape)
            .onAppear { isLandscape = landscape; applyGravity() }
            .onChange(of: landscape) { _, v in isLandscape = v; applyGravity() }
            .onChange(of: fullVideo) { _, _ in applyGravity() }
        }
        .preferredColorScheme(.light)
        .fontDesign(.rounded)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            FileLog.shared.log("app", "launch")
            tello.onReset = { video.restart() }
            video.start()
            tello.start()
            speech.onIntent = { intent, heard in
                switch intent {
                case .photo: tello.perform(intent, heard: heard); takePhoto()
                case .record(let on): tello.perform(intent, heard: heard); setRecording(on)
                default: tello.perform(intent, heard: heard)
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                tello.appBecameActive()
            } else {
                tello.releaseAll()  // never keep moving while backgrounded
                if video.recording { setRecording(false) }  // close the file so it isn't lost
            }
        }
        .onChange(of: tello.flying) { _, up in
            flightStart = up ? Date() : nil
            if tello.actions.first?.command == "emergency" {
                show(Banner(text: "Motors cut", symbol: "exclamationmark.octagon.fill", color: Theme.red, lip: Theme.redLip))
            } else if up {
                show(Banner(text: "Liftoff!", symbol: "airplane.departure", color: Theme.take, lip: Theme.takeLip))
            } else {
                show(Banner(text: "Landed", symbol: "checkmark.seal.fill", color: Theme.land, lip: Theme.landLip))
            }
        }
        .sheet(isPresented: $showLog) { LogSheet(tello: tello) }
        .sheet(isPresented: $showSettings) { SettingsSheet(tello: tello) }
        .persistentSystemOverlays(.hidden)      // hide the home indicator...
        .defersSystemGestures(on: .bottom)      // ...so a drag near the bottom edge isn't taken by iOS
    }

    /// Full-screen video fills the screen (crops the edges); the framed picture shows all of it.
    private func applyGravity() {
        video.view.displayLayer.videoGravity = (isLandscape && fullVideo) ? .resizeAspectFill : .resizeAspect
    }

    // MARK: Camera

    private func takePhoto() {
        guard video.hasVideo else {
            show(Banner(text: "No video yet", symbol: "video.slash", color: Theme.cap, lip: Theme.capLip))
            return
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(.easeOut(duration: 0.05)) { flash = true }
        Task {
            try? await Task.sleep(nanoseconds: 120_000_000)
            withAnimation(.easeOut(duration: 0.25)) { flash = false }
        }
        video.snapshot { image in
            guard let image else {
                show(Banner(text: "No video yet", symbol: "video.slash", color: Theme.cap, lip: Theme.capLip))
                return
            }
            MediaSaver.save(image: image) { ok in
                show(ok ? Banner(text: "Photo saved", symbol: "photo.fill", color: Theme.cap, lip: Theme.capLip)
                        : Banner(text: "Allow Photos access", symbol: "lock.fill", color: Theme.red, lip: Theme.redLip))
            }
        }
    }

    private func setRecording(_ on: Bool) {
        if on {
            guard !video.recording else { return }
            guard video.hasVideo else {
                show(Banner(text: "No video yet", symbol: "video.slash", color: Theme.cap, lip: Theme.capLip))
                return
            }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            video.startRecording()
        } else {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            video.stopRecording { url in
                guard let url else { return }
                MediaSaver.saveVideo(at: url) { ok in
                    show(ok ? Banner(text: "Video saved", symbol: "film.fill", color: Theme.cap, lip: Theme.capLip)
                            : Banner(text: "Allow Photos access", symbol: "lock.fill", color: Theme.red, lip: Theme.redLip))
                }
            }
        }
    }

    private func show(_ b: Banner) {
        UINotificationFeedbackGenerator().notificationOccurred(b.color == Theme.red ? .warning : .success)
        withAnimation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.55)) { banner = b }
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { if banner == b { banner = nil } }
        }
    }

    private func bannerView(_ b: Banner) -> some View {
        Label(b.text, systemImage: b.symbol)
            .font(.system(.title, design: .rounded, weight: .heavy))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 26)
            .padding(.vertical, 12)
            .background(Capsule().fill(b.color))
            .background(Capsule().fill(b.lip).offset(y: 5))
    }

    // MARK: Layouts

    private var portraitLayout: some View {
        VStack(spacing: 10) {
            videoBezel.frame(maxHeight: .infinity)
            HStack(alignment: .bottom) {
                leftStick(size: 136)
                Spacer(minLength: 0)
                EmergencyButton(soft: tello.softEmergency) { tello.perform(.emergency) }
                    .padding(.bottom, 26)
                Spacer(minLength: 0)
                rightStick(size: 136)
            }
            SpeedFader(value: $tello.speed)
            HStack(spacing: 10) {
                micKey(title: "Voice commands")
                languageKey.frame(width: 70)
            }
            flightRow
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    /// Landscape = handheld console: the picture sits in the middle and the controls in the wings.
    /// In full-video mode the picture fills the screen behind the controls.
    private var landscapeLayout: some View {
        let full = fullVideo
        return ZStack {
            if full { videoFeed.ignoresSafeArea() }
            HStack(alignment: .top, spacing: 10) {
                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        micKey(title: "Voice", compact: true)
                        languageKey.frame(width: 62)
                    }
                    Spacer(minLength: 0)
                    leftStick(size: 132, showTitle: !full)
                    Spacer(minLength: 0)
                    flightKey("Take off", "arrow.up", .takeoff, bg: Theme.take, lip: Theme.takeLip, primary: !tello.flying)
                }
                .frame(width: 176)

                VStack(spacing: 4) {
                    if full {
                        Color.clear.hudOverlays(self).frame(maxHeight: .infinity)
                    } else {
                        videoBezel
                            .aspectRatio(4.0 / 3.0, contentMode: .fit)
                            .frame(maxHeight: .infinity)
                    }
                    SpeedFader(value: $tello.speed)
                        .padding(.horizontal, full ? 12 : 0)
                        .background(Capsule().fill(full ? Theme.body.opacity(0.92) : .clear))
                }

                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        EmergencyButton(soft: tello.softEmergency, compact: true) { tello.perform(.emergency) }
                        stopKey.frame(width: 76)
                    }
                    Spacer(minLength: 0)
                    rightStick(size: 132, showTitle: !full)
                    Spacer(minLength: 0)
                    flightKey("Land", "arrow.down", .land, bg: Theme.land, lip: Theme.landLip, primary: tello.flying)
                }
                .frame(width: 176)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 8)
        }
    }

    // MARK: Video + HUD

    private var videoBezel: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22).fill(Theme.bezel)
            videoContent
                .clipShape(RoundedRectangle(cornerRadius: 17))
                .padding(5)
        }
    }

    /// The picture itself plus the offline / waiting states.
    private var videoFeed: some View {
        ZStack {
            Color.black
            if tello.cameraOn { VideoSurface(view: video.view) }
            placeholder
        }
    }

    private var videoContent: some View {
        videoFeed.hudOverlays(self)
    }

    @ViewBuilder private var placeholder: some View {
        if !tello.connected {
            VStack(spacing: 6) {
                Image(systemName: "wifi.slash").font(.largeTitle)
                Text("Not connected").font(.title3.weight(.bold))
                Text("Join the TELLO-… Wi-Fi in Settings").font(.subheadline).opacity(0.8)
                Button { tello.reconnect() } label: { Text("Retry").font(.headline) }
                    .buttonStyle(KeyStyle(bg: Theme.take, fg: Theme.ink, lip: Theme.takeLip, height: 40))
                    .frame(width: 120)
                    .padding(.top, 6)
            }
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
        } else if !tello.cameraOn {
            Label("Camera off", systemImage: "video.slash").foregroundStyle(.white.opacity(0.7))
        } else if !video.hasVideo {
            VStack(spacing: 8) {
                ProgressView().tint(.white)
                Text("Waiting for video…").font(.subheadline).foregroundStyle(.white.opacity(0.7))
            }
        }
    }

    fileprivate var hud: some View {
        HStack(spacing: 5) {
            chip {
                Circle().fill(tello.connected ? Theme.live : Theme.red).frame(width: 8, height: 8)
                Text(statusText)
            }
            if tello.connected, let b = tello.battery {
                chip { BatteryBars(level: b) }
            }
            if video.recording, let start = video.recordStart {
                chip {
                    Circle().fill(Theme.red).frame(width: 8, height: 8)
                    TimelineView(.periodic(from: start, by: 1)) { ctx in
                        let t = max(0, Int(ctx.date.timeIntervalSince(start)))
                        Text(String(format: "REC %02d:%02d", t / 60, t % 60))
                    }
                }
            }
            if tello.flying, let start = flightStart {
                chip {
                    TimelineView(.periodic(from: start, by: 1)) { ctx in
                        let t = max(0, Int(ctx.date.timeIntervalSince(start)))
                        Text(String(format: "%02d:%02d", t / 60, t % 60))
                    }
                }
            }
            Spacer(minLength: 0)
            if isLandscape {
                squareButton(fullVideo ? "Framed video" : "Full-screen video",
                             fullVideo ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { fullVideo.toggle() }
                }
            }
            squareButton("Toggle camera", tello.cameraOn ? "video.fill" : "video.slash") { tello.setCamera(!tello.cameraOn) }
            squareButton("Show log", "list.bullet") { showLog = true }
            squareButton("Settings", "gearshape.fill") { showSettings = true }
        }
    }

    private var statusText: String {
        guard tello.connected else { return "OFFLINE" }
        return tello.flying ? "FLYING" : "GROUND"
    }

    private func chip<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 5) { content() }
            .dataFont(11)
            .foregroundStyle(Theme.cap)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.ink))
    }

    private func squareButton(_ label: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Theme.cap)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 9).fill(Theme.ink))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// Photo and record keys down the right edge of the picture, like a camera app.
    fileprivate var captureKeys: some View {
        VStack(spacing: 14) {
            Button { takePhoto() } label: {
                Circle().strokeBorder(Theme.ink, lineWidth: 3).padding(9)
                    .overlay(Circle().fill(Theme.ink).padding(15))
            }
            .buttonStyle(RoundKeyStyle(bg: Theme.cap, lip: Theme.capLip))
            .accessibilityLabel("Take photo")

            Button { setRecording(!video.recording) } label: {
                if video.recording {
                    RoundedRectangle(cornerRadius: 3).fill(Theme.red).frame(width: 16, height: 16)
                } else {
                    Circle().fill(Theme.red).frame(width: 20, height: 20)
                }
            }
            .buttonStyle(RoundKeyStyle(bg: video.recording ? Theme.ink : Theme.cap,
                                       lip: video.recording ? .black : Theme.capLip))
            .accessibilityLabel(video.recording ? "Stop recording" : "Start recording")
        }
        .disabled(!video.hasVideo && !video.recording)
        .padding(.trailing, 10)
    }

    /// Altitude ladder: ticks down the left edge with a tag that rides at the drone's height (0 to 3 m).
    @ViewBuilder fileprivate var ladder: some View {
        if tello.flying, let h = tello.heightCm {
            GeometryReader { g in
                let frac = 1 - min(Double(h), 300) / 300
                ZStack(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(0..<9, id: \.self) { i in
                            Rectangle().fill(.white).frame(width: i % 2 == 0 ? 12 : 7, height: 2)
                                .shadow(color: .black.opacity(0.6), radius: 1, y: 1)
                            if i < 8 { Spacer(minLength: 0) }
                        }
                    }
                    Text(String(format: "%.1fm", Double(h) / 100))
                        .dataFont(12, .heavy)
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.take))
                        .offset(y: frac * (g.size.height - 24))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: h)
                }
            }
            .frame(width: 70)
            .padding(.leading, 8)
            .padding(.top, 50)
            .padding(.bottom, 56)
            .allowsHitTesting(false)
        }
    }

    /// The live line shows words still being heard. Once they became a command, the command row says it all.
    private var showLiveLine: Bool {
        guard speech.listening else { return false }
        guard let last = tello.actions.first else { return true }
        let live = speech.liveText.trimmingCharacters(in: .whitespaces).lowercased()
        if live.isEmpty { return false }  // the last command row stays on screen instead of a prompt
        return live != (last.heard ?? "").trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// Live transcript while listening, and always the last command with the drone's answer.
    @ViewBuilder fileprivate var caption: some View {
        let last = tello.actions.first
        if speech.listening || last != nil {
            VStack(alignment: .leading, spacing: 4) {
                if showLiveLine {
                    HStack(spacing: 6) {
                        Image(systemName: "waveform").foregroundStyle(Theme.ok)
                        Text(speech.liveText.isEmpty ? "Say a command…" : "“\(speech.liveText)”")
                            .dataFont(12)
                            .lineLimit(1)
                            .foregroundStyle(speech.liveText.isEmpty ? Theme.ink2 : Theme.ink)
                    }
                }
                if let last { ActionRow(action: last, showFailure: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.cap))
        }
    }

    // MARK: Controls

    private func leftStick(size: CGFloat, showTitle: Bool = true) -> some View {
        Joystick(title: "Altitude · turn", topIcon: "chevron.up", bottomIcon: "chevron.down",
                 leftIcon: "arrow.counterclockwise", rightIcon: "arrow.clockwise",
                 size: size, showTitle: showTitle, enabled: tello.connected, lockAxis: true) { tello.setLeftStick($0, $1) }
    }

    private func rightStick(size: CGFloat, showTitle: Bool = true) -> some View {
        Joystick(title: "Move · sideways", topIcon: "chevron.up", bottomIcon: "chevron.down",
                 leftIcon: "arrow.left", rightIcon: "arrow.right",
                 size: size, showTitle: showTitle, enabled: tello.connected) { tello.setRightStick($0, $1) }
    }

    /// `compact` (landscape): no LED, the whole key turns green while listening.
    private func micKey(title: String, compact: Bool = false) -> some View {
        Button { speech.toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: "mic.fill")
                Text(compact ? title : (speech.listening ? "Listening" : title)).lineLimit(1).minimumScaleFactor(0.8)
                if !compact {
                    Spacer(minLength: 4)
                    Circle().fill(speech.listening ? Theme.live : Color(hex: 0x8F949A)).frame(width: 10, height: 10)
                }
            }
            .font(.headline)
            .padding(.horizontal, compact ? 8 : 14)
        }
        .buttonStyle(KeyStyle(bg: compact && speech.listening ? Theme.live : Theme.cap, fg: Theme.ink,
                              lip: compact && speech.listening ? Color(hex: 0x1F8F59) : Theme.capLip))
        .accessibilityLabel(speech.listening ? "Stop listening" : "Start voice commands")
    }

    private var languageKey: some View {
        Menu {
            Picker("Voice language", selection: Binding(get: { speech.locale }, set: { speech.setLocale($0) })) {
                Text("English").tag("en-US")
                Text("Français").tag("fr-FR")
            }
        } label: {
            KeyFace(bg: Theme.ghost, fg: Theme.ink, lip: Theme.ghostLip) {
                Label(speech.locale == "fr-FR" ? "FR" : "EN", systemImage: "globe").font(.headline)
            }
        }
        .accessibilityLabel("Voice language")
    }

    private var flightRow: some View {
        HStack(spacing: 10) {
            flightKey("Take off", "arrow.up", .takeoff, bg: Theme.take, lip: Theme.takeLip, primary: !tello.flying)
            flightKey("Land", "arrow.down", .land, bg: Theme.land, lip: Theme.landLip, primary: tello.flying)
            stopKey.frame(width: 92)
        }
    }

    /// The action that fits the drone's state is coloured; the other stays reachable, since app state can be stale.
    private func flightKey(_ title: String, _ symbol: String, _ intent: Intent, bg: Color, lip: Color, primary: Bool) -> some View {
        Button {
            FileLog.shared.log("ui", "tap \(title)")
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            tello.perform(intent)
        } label: {
            Label(title, systemImage: symbol).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
        }
        .buttonStyle(KeyStyle(bg: primary ? bg : Theme.ghost, fg: Theme.ink, lip: primary ? lip : Theme.ghostLip))
        .disabled(!tello.connected)
    }

    private var stopKey: some View {
        Button {
            FileLog.shared.log("ui", "tap Hold")
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            tello.perform(.stop)
        } label: {
            Label("Hold", systemImage: "pause.fill").font(.headline)
        }
        .buttonStyle(KeyStyle(bg: Theme.ink, fg: Theme.cap, lip: .black))
        .disabled(!tello.connected)
        .accessibilityLabel("Hold in place")
        .accessibilityHint("The drone stops moving and hovers.")
    }
}

fileprivate extension View {
    /// Status chips, altitude ladder and the command caption, drawn over the picture.
    func hudOverlays(_ c: ContentView) -> some View {
        self
            .overlay(alignment: .topLeading) { c.hud.padding(8) }
            .overlay(alignment: .leading) { c.ladder }
            .overlay(alignment: .bottom) { c.caption.padding(8) }
            .overlay(alignment: .trailing) { c.captureKeys }
            .overlay { if c.flash { Color.white.opacity(0.75).allowsHitTesting(false) } }
    }
}

// MARK: Parts

struct BatteryBars: View {
    let level: Int

    var body: some View {
        let filled = max(level > 0 ? 1 : 0, min(4, Int((Double(level) / 25).rounded(.up))))
        let color: Color = level < 20 ? Color(hex: 0xFF6A4D) : (level < 50 ? Color(hex: 0xFFB020) : Theme.live)
        HStack(spacing: 5) {
            HStack(spacing: 2) {
                ForEach(0..<4, id: \.self) { i in
                    Rectangle().fill(i < filled ? color : Color.white.opacity(0.25)).frame(width: 4, height: 10)
                }
            }
            Text("\(level)%")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Battery \(level) percent")
    }
}

/// Hardware-style speed fader: a slot, tick marks and a cap you drag. Snaps to steps of 10.
struct SpeedFader: View {
    @Binding var value: Double
    private let capW: CGFloat = 22

    var body: some View {
        HStack(spacing: 10) {
            Text("SLOW").dataFont(11, .heavy).foregroundStyle(Theme.ink2)
            GeometryReader { g in
                let w = g.size.width
                let x = (value - 20) / 80 * (w - capW) + capW / 2
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.ink).frame(height: 8)
                    HStack(spacing: 0) {
                        ForEach(0..<9, id: \.self) { i in
                            Rectangle().fill(Theme.ink2).frame(width: 2, height: 6)
                            if i < 8 { Spacer(minLength: 0) }
                        }
                    }
                    .padding(.horizontal, capW / 2 - 1)
                    .offset(y: 16)
                    RoundedRectangle(cornerRadius: 7).fill(Theme.cap)
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.ink, lineWidth: 2))
                        .overlay(Rectangle().fill(Theme.take).frame(width: 3).padding(.vertical, 6))
                        .frame(width: capW, height: 32)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Theme.ink).offset(y: 3))
                        .position(x: x, y: g.size.height / 2)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0).onChanged { v in
                        let f = min(max((v.location.x - capW / 2) / (w - capW), 0), 1)
                        let stepped = ((20 + f * 80) / 10).rounded() * 10
                        if stepped != value {
                            value = stepped
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                    }
                )
            }
            .frame(height: 44)
            Text("TURBO").dataFont(11, .heavy).foregroundStyle(Theme.ink2)
            Text("\(Int(value))").dataFont(13, .heavy).foregroundStyle(Theme.ink).frame(width: 28, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Speed")
        .accessibilityValue("\(Int(value)) percent")
        .accessibilityAdjustableAction { dir in
            value = min(100, max(20, value + (dir == .increment ? 10 : -10)))
        }
    }
}

/// Cuts the motors the instant the finger touches down, with no hold or confirm: in an emergency speed wins.
struct EmergencyButton: View {
    var soft = false
    var compact = false
    let action: () -> Void
    @State private var pressed = false

    var body: some View {
        let size: CGFloat = compact ? 44 : 58
        VStack(spacing: 4) {
            ZStack {
                Circle().fill(Theme.redLip).offset(y: 5)
                Circle().fill(Theme.red).offset(y: pressed ? 4 : 0)
                Image(systemName: "exclamationmark")
                    .font(.system(size: compact ? 20 : 26, weight: .heavy))
                    .foregroundStyle(.white)
                    .offset(y: pressed ? 4 : 0)
            }
            .frame(width: size, height: size)
            .padding(.bottom, 5)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !pressed else { return }
                        pressed = true
                        UINotificationFeedbackGenerator().notificationOccurred(.warning)
                        action()
                    }
                    .onEnded { _ in pressed = false }
            )
            if !compact {
                Text(soft ? "E-STOP · SOFT" : "E-STOP").dataFont(10, .heavy).foregroundStyle(Theme.redText)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Emergency stop")
        .accessibilityHint("Cuts the motors immediately. The drone will fall.")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }
}

/// One command: what was heard, what it became, and the drone's answer.
struct ActionRow: View {
    let action: TelloClient.Action
    let showFailure: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: action.heard == nil ? "hand.tap" : "mic.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.ink2)
                if let heard = action.heard, !sameAsCommand {
                    Text("“\(heard)”").foregroundStyle(Theme.ink2).lineLimit(1)
                    Image(systemName: "arrow.right").font(.caption).foregroundStyle(Theme.ink2)
                }
                Text(action.command.uppercased()).foregroundStyle(Theme.ink)
                Spacer(minLength: 4)
                badge
            }
            .dataFont(12)
            if showFailure, case .failed(let why) = action.state {
                Text(why).font(.caption).foregroundStyle(Theme.redText)
            }
        }
    }

    /// "right" heard and "RIGHT" sent: show it once.
    private var sameAsCommand: Bool {
        (action.heard ?? "").trimmingCharacters(in: .whitespaces).lowercased() == action.command.lowercased()
    }

    @ViewBuilder private var badge: some View {
        switch action.state {
        case .sending: ProgressView().controlSize(.small)
        case .ok: Image(systemName: "checkmark").font(.footnote.weight(.heavy)).foregroundStyle(Theme.ok)
        case .failed: Image(systemName: "xmark").font(.footnote.weight(.heavy)).foregroundStyle(Theme.redText)
        }
    }
}

/// App settings.
struct SettingsSheet: View {
    @ObservedObject var tello: TelloClient
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Quality", selection: $tello.videoBitrate) {
                        Text("Max").tag(5)
                        Text("Balanced").tag(3)
                        Text("Auto").tag(0)
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Video")
                } footer: {
                    Text("Max is sharpest but needs a strong Wi-Fi link and can drop more frames. Balanced or Auto is smoother when the signal is weak or the drone runs hot.")
                }
                Section {
                    Toggle("Soft emergency", isOn: $tello.softEmergency)
                } header: {
                    Text("Experimental")
                } footer: {
                    Text("After Emergency, the blades restart just above the floor to land softer. Test over a soft surface first.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Full history plus the log file for sharing.
struct LogSheet: View {
    @ObservedObject var tello: TelloClient
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(tello.log) { line in
                Text(line.text)
                    .font(.callout)
                    .foregroundStyle(color(for: line.kind))
            }
            .listStyle(.plain)
            .navigationTitle("Log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: FileLog.shared.url) { Label("Share log file", systemImage: "square.and.arrow.up") }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func color(for kind: TelloClient.LogLine.Kind) -> Color {
        switch kind {
        case .sent: return Theme.ok
        case .heard: return .primary
        case .error: return Theme.redText
        }
    }
}

// MARK: Joystick

/// Transparent UIKit view that follows one finger from touch-down to lift, even when the finger slides off the pad.
struct TouchPad: UIViewRepresentable {
    let onChange: (CGPoint, CGSize) -> Void
    let onEnd: () -> Void

    func makeUIView(context: Context) -> PadView {
        let v = PadView()
        v.backgroundColor = .clear
        v.isMultipleTouchEnabled = false
        return v
    }

    func updateUIView(_ v: PadView, context: Context) {
        v.onChange = onChange
        v.onEnd = onEnd
    }

    final class PadView: UIView {
        var onChange: ((CGPoint, CGSize) -> Void)?
        var onEnd: (() -> Void)?
        private var tracking: UITouch?

        /// Only start a drag inside the round pad.
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            hypot(point.x - bounds.midX, point.y - bounds.midY) <= bounds.width / 2
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard tracking == nil, let t = touches.first else { return }
            tracking = t
            onChange?(t.location(in: self), bounds.size)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let t = tracking, touches.contains(t) else { return }
            onChange?(t.location(in: self), bounds.size)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches) }

        private func finish(_ touches: Set<UITouch>) {
            guard let t = tracking, touches.contains(t) else { return }
            tracking = nil
            onEnd?()
        }
    }
}

/// Thumbstick in a recessed socket: rubber knob with ridges, direction glyphs at the four sides.
/// Reports (x, y) in -1...1 while held (y up positive), springs back to 0 on release.
/// The knob stays at the edge if the finger leaves the pad. With `lockAxis`, a drag sticks to one axis.
struct Joystick: View {
    let title: String
    let topIcon: String
    let bottomIcon: String
    let leftIcon: String
    let rightIcon: String
    var size: CGFloat = 136
    var showTitle = true
    var enabled = true
    var lockAxis = false
    let onChange: (CGFloat, CGFloat) -> Void
    @State private var offset: CGSize = .zero
    @State private var locked: Axis?
    @State private var held = false
    private var knob: CGFloat { size * 0.42 }
    private static let centreZone: CGFloat = 0.4  // share of travel where the axis lock is free

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().fill(Theme.recess)
                Circle().stroke(Color.black.opacity(0.14), lineWidth: 8).offset(y: 4).clipShape(Circle())
                Circle().strokeBorder(Theme.edge, lineWidth: 3)
                if lockAxis {
                    Circle().stroke(Theme.ink2.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [3, 4]))
                        .frame(width: (size - knob) * Self.centreZone, height: (size - knob) * Self.centreZone)
                }
                knobView.offset(offset)
            }
            .frame(width: size, height: size)
            .overlay(alignment: .top) { glyph(topIcon).padding(.top, 9) }
            .overlay(alignment: .bottom) { glyph(bottomIcon).padding(.bottom, 9) }
            .overlay(alignment: .leading) { glyph(leftIcon).padding(.leading, 9) }
            .overlay(alignment: .trailing) { glyph(rightIcon).padding(.trailing, 9) }
            .overlay { TouchPad(onChange: moved, onEnd: released) }
            if showTitle { Text(title.uppercased()).dataFont(10, .bold).foregroundStyle(Theme.ink2) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) joystick")
        .accessibilityHint("Touch and drag to fly. Not available with VoiceOver; use voice commands.")
    }

    private var knobView: some View {
        ZStack {
            Circle().fill(enabled ? Color(hex: 0x2B2B2B) : Color(hex: 0x6E7378))
            ForEach(0..<4, id: \.self) { i in
                Circle().stroke(enabled ? Color(hex: 0x3B3B3B) : Color(hex: 0x7F8489), lineWidth: 2.5)
                    .padding(CGFloat(i) * knob * 0.12 + 6)
            }
            Circle().strokeBorder(enabled ? Color(hex: 0x0D0D0D) : Color(hex: 0x575C61), lineWidth: 3)
        }
        .frame(width: knob, height: knob)
        .background(Circle().fill(enabled ? Color.black : Color(hex: 0x42464A)).offset(y: 4))
        .overlay { if held { Circle().stroke(Theme.take, lineWidth: 3).padding(-5) } }
    }

    private func glyph(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 11, weight: .heavy)).foregroundStyle(Theme.ink2)
    }

    private func moved(_ p: CGPoint, _ viewSize: CGSize) {
        let r = (size - knob) / 2
        if !held { held = true; UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        let dx = p.x - viewSize.width / 2
        let dy = p.y - viewSize.height / 2
        guard lockAxis else {
            var x = dx, y = dy
            let d = hypot(x, y)
            if d > r { x *= r / d; y *= r / d }  // finger outside the pad: hold at the edge
            offset = CGSize(width: x, height: y)
            onChange(x / r, -y / r)
            return
        }
        // Left stick: one axis at a time, with a free centre. Inside the centre zone nothing is sent and the
        // axis is unlocked, so swinging through the middle switches between up/down and turn.
        // A clear push across to the other axis switches too, without passing the centre.
        let zone = r * Self.centreZone
        let d = hypot(dx, dy)
        if d < zone {
            locked = nil
            offset = CGSize(width: dx, height: dy)
            onChange(0, 0)
            return
        }
        if locked == nil {
            locked = abs(dx) > abs(dy) ? .horizontal : .vertical
        } else if locked == .horizontal, abs(dy) > abs(dx) * 1.3, abs(dy) > zone * 1.5 {
            locked = .vertical
        } else if locked == .vertical, abs(dx) > abs(dy) * 1.3, abs(dx) > zone * 1.5 {
            locked = .horizontal
        }
        let along = locked == .horizontal ? dx : dy
        let mag = min(abs(along), r)
        let signed = along < 0 ? -mag : mag
        // Value ramps from 0 at the edge of the centre zone to 1 at full travel, so there is no jump.
        let value = (mag - zone) / (r - zone) * (along < 0 ? -1 : 1)
        offset = locked == .horizontal ? CGSize(width: signed, height: 0) : CGSize(width: 0, height: signed)
        if locked == .horizontal { onChange(value, 0) } else { onChange(0, -value) }
    }

    private func released() {
        locked = nil
        held = false
        withAnimation(.spring(duration: 0.18, bounce: 0.35)) { offset = .zero }
        onChange(0, 0)
    }
}
