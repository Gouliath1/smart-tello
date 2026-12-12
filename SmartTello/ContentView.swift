import SwiftUI

/// Game-style palette: deep sky navy with bright, saturated accents. Dark text sits on the bright fills.
enum Theme {
    static let navy = Color(red: 0.03, green: 0.09, blue: 0.20)
    static let ocean = Color(red: 0.07, green: 0.30, blue: 0.62)
    static let cyan = Color(red: 0.24, green: 0.84, blue: 0.95)
    static let sun = Color(red: 1.0, green: 0.69, blue: 0.13)
    static let mint = Color(red: 0.20, green: 0.83, blue: 0.60)
    static let coral = Color(red: 1.0, green: 0.36, blue: 0.45)
    static let glass = Color.black.opacity(0.45)
}

/// Chunky arcade button: a solid face on a darker lip that sinks when pressed.
struct ChunkyStyle: ButtonStyle {
    var color: Color
    var text: Color = Theme.navy
    var radius: CGFloat = 16

    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed
        configuration.label
            .foregroundStyle(text)
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: radius).fill(color)
                    .overlay(RoundedRectangle(cornerRadius: radius).fill(Color.white.opacity(down ? 0 : 0.18)).padding(.bottom, 20))
            )
            .background(
                RoundedRectangle(cornerRadius: radius).fill(color)
                    .overlay(RoundedRectangle(cornerRadius: radius).fill(Color.black.opacity(0.35)))
                    .offset(y: 5)
            )
            .offset(y: down ? 4 : 0)
            .padding(.bottom, 5)
            .animation(.easeOut(duration: 0.08), value: down)
    }
}

struct Banner: Equatable, Identifiable {
    let id = UUID()
    let text: String
    let symbol: String
    let color: Color
}

struct ContentView: View {
    @StateObject private var tello = TelloClient()
    @StateObject private var speech = SpeechListener()
    @StateObject private var video = TelloVideo()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showLog = false
    @State private var showSettings = false
    @State private var banner: Banner?

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            ZStack {
                background
                if landscape { landscapeLayout } else { portraitLayout }
                if let banner {
                    bannerView(banner)
                        .position(x: geo.size.width / 2, y: geo.size.height * (landscape ? 0.4 : 0.22))
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                        .allowsHitTesting(false)
                }
            }
            .statusBarHidden(landscape)
        }
        .preferredColorScheme(.dark)
        .fontDesign(.rounded)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            FileLog.shared.log("app", "launch")
            tello.onReset = { video.restart() }
            video.start()
            tello.start()
            speech.onIntent = { intent, heard in tello.perform(intent, heard: heard) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                tello.appBecameActive()
            } else {
                tello.releaseAll()  // never keep moving while backgrounded
            }
        }
        .onChange(of: tello.flying) { _, up in
            if tello.actions.first?.command == "emergency" {
                show(Banner(text: "Motors cut", symbol: "exclamationmark.octagon.fill", color: Theme.coral))
            } else if up {
                show(Banner(text: "Liftoff!", symbol: "airplane.departure", color: Theme.sun))
            } else {
                show(Banner(text: "Landed", symbol: "checkmark.seal.fill", color: Theme.mint))
            }
        }
        .sheet(isPresented: $showLog) { LogSheet(tello: tello) }
        .sheet(isPresented: $showSettings) { SettingsSheet(tello: tello) }
        .persistentSystemOverlays(.hidden)      // hide the home indicator...
        .defersSystemGestures(on: .bottom)      // ...so a drag near the bottom edge isn't taken by iOS
    }

    private var background: some View {
        ZStack {
            LinearGradient(colors: [Theme.navy, Color(red: 0.05, green: 0.17, blue: 0.40), Theme.ocean],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Theme.cyan.opacity(0.22), .clear],
                           center: .topTrailing, startRadius: 0, endRadius: 420)
        }
        .ignoresSafeArea()
    }

    private func show(_ b: Banner) {
        UINotificationFeedbackGenerator().notificationOccurred(b.color == Theme.coral ? .warning : .success)
        withAnimation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.55)) { banner = b }
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { if banner == b { banner = nil } }
        }
    }

    private func bannerView(_ b: Banner) -> some View {
        Label(b.text, systemImage: b.symbol)
            .font(.system(.title, design: .rounded, weight: .heavy))
            .foregroundStyle(Theme.navy)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .background(b.color, in: Capsule())
            .shadow(color: b.color.opacity(0.6), radius: 18)
    }

    // MARK: Layouts

    private var portraitLayout: some View {
        VStack(spacing: 12) {
            cockpit(rounded: true)
            sticks(size: 148, compact: false)
            speedRow
            HStack(spacing: 10) {
                micButton(compact: false)
                languageMenu
            }
            flightRow
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    /// Landscape: the picture fills the screen and the controls float on top, sticks under the thumbs.
    private var landscapeLayout: some View {
        ZStack {
            videoLayer.ignoresSafeArea()
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 8) {
                    statusPill
                    Spacer(minLength: 8)
                    speedRow.frame(width: 190)
                    micButton(compact: true).frame(width: 52)
                    languageMenu
                    hudButtons
                }
                Spacer(minLength: 0)
                HStack(alignment: .bottom) {
                    Joystick(title: "Altitude · turn", top: "UP", bottom: "DOWN",
                             leftIcon: "arrow.counterclockwise", rightIcon: "arrow.clockwise",
                             size: 150, lockAxis: true) { tello.setLeftStick($0, $1) }
                .opacity(tello.connected ? 1 : 0.5)
                    Spacer(minLength: 8)
                    VStack(spacing: 8) {
                        caption
                        HStack(alignment: .bottom, spacing: 10) {
                            EmergencyButton(soft: tello.softEmergency, compact: true) { tello.perform(.emergency) }
                            flightRow.frame(maxWidth: 380)
                        }
                    }
                    Spacer(minLength: 8)
                    Joystick(title: "Move · sideways", top: "FORWARD", bottom: "BACK",
                             leftIcon: "arrow.left", rightIcon: "arrow.right",
                             size: 150) { tello.setRightStick($0, $1) }
                .opacity(tello.connected ? 1 : 0.5)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }

    // MARK: Cockpit (video + status + voice feedback)

    private var videoLayer: some View {
        ZStack {
            Color.black
            if tello.cameraOn { VideoSurface(view: video.view) }
            placeholder
        }
    }

    /// Portrait: the picture is the hero; status sits on top and voice feedback underneath, as a caption.
    private func cockpit(rounded: Bool) -> some View {
        videoLayer
            .frame(maxWidth: .infinity, minHeight: 150, maxHeight: .infinity)
            .overlay(alignment: .top) {
                HStack(spacing: 8) {
                    statusPill
                    Spacer(minLength: 0)
                    hudButtons
                }
                .padding(8)
            }
            .overlay(alignment: .bottom) { caption.padding(8) }
            .clipShape(RoundedRectangle(cornerRadius: 22))
            .overlay(
                RoundedRectangle(cornerRadius: 22)
                    .strokeBorder(LinearGradient(colors: [Theme.cyan.opacity(0.8), Theme.ocean.opacity(0.6)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 2)
            )
            .shadow(color: Theme.cyan.opacity(0.25), radius: 14)
    }

    @ViewBuilder private var placeholder: some View {
        if !tello.connected {
            VStack(spacing: 8) {
                Image(systemName: "wifi.slash").font(.largeTitle).foregroundStyle(Theme.cyan)
                Text("Not connected").font(.title3.weight(.bold))
                Text("Join the TELLO-… Wi-Fi in Settings").font(.subheadline).opacity(0.8)
                Button("Retry") { tello.reconnect() }
                    .font(.headline)
                    .buttonStyle(ChunkyStyle(color: Theme.sun))
                    .frame(width: 140)
                    .padding(.top, 4)
            }
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
        } else if !tello.cameraOn {
            Label("Camera off", systemImage: "video.slash").foregroundStyle(.white.opacity(0.7))
        } else if !video.hasVideo {
            VStack(spacing: 8) {
                ProgressView().tint(Theme.cyan)
                Text("Waiting for video…").font(.subheadline).foregroundStyle(.white.opacity(0.7))
            }
        }
    }

    private var statusPill: some View {
        HStack(spacing: 8) {
            Circle().fill(tello.connected ? Theme.mint : Theme.coral).frame(width: 10, height: 10)
            Text(statusText).font(.subheadline.weight(.bold))
            if tello.connected, let b = tello.battery {
                BatteryMeter(level: b)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
        .background(Theme.glass, in: Capsule())
        .accessibilityElement(children: .combine)
    }

    private var statusText: String {
        guard tello.connected else { return "Offline" }
        return tello.flying ? "Flying" : "On ground"
    }

    private var hudButtons: some View {
        HStack(spacing: 8) {
            roundButton("Toggle camera", tello.cameraOn ? "video.fill" : "video.slash") {
                tello.setCamera(!tello.cameraOn)
            }
            roundButton("Show log", "list.bullet.rectangle") { showLog = true }
            roundButton("Settings", "gearshape.fill") { showSettings = true }
        }
    }

    private func roundButton(_ label: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Theme.glass, in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.18)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// Live transcript while listening, and always the last command with the drone's answer.
    @ViewBuilder private var caption: some View {
        let last = tello.actions.first
        if speech.listening || last != nil {
            VStack(alignment: .leading, spacing: 4) {
                if speech.listening {
                    HStack(spacing: 6) {
                        Image(systemName: "waveform").foregroundStyle(Theme.mint)
                        Text(speech.liveText.isEmpty ? "Say a command…" : "“\(speech.liveText)”")
                            .font(.callout.weight(.semibold))
                            .lineLimit(1)
                            .foregroundStyle(speech.liveText.isEmpty ? .white.opacity(0.6) : .white)
                    }
                }
                if let last { ActionRow(action: last, showFailure: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Theme.glass, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.12)))
        }
    }

    // MARK: Controls

    private func sticks(size: CGFloat, compact: Bool) -> some View {
        HStack(alignment: .bottom) {
            Joystick(title: "Altitude · turn", top: "UP", bottom: "DOWN",
                     leftIcon: "arrow.counterclockwise", rightIcon: "arrow.clockwise",
                     size: size, lockAxis: true) { tello.setLeftStick($0, $1) }
                .opacity(tello.connected ? 1 : 0.5)
            Spacer(minLength: 0)
            EmergencyButton(soft: tello.softEmergency, compact: compact) { tello.perform(.emergency) }
                .padding(.bottom, 24)
            Spacer(minLength: 0)
            Joystick(title: "Move · sideways", top: "FORWARD", bottom: "BACK",
                     leftIcon: "arrow.left", rightIcon: "arrow.right",
                     size: size) { tello.setRightStick($0, $1) }
                .opacity(tello.connected ? 1 : 0.5)
        }
    }

    private var speedRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "tortoise.fill").foregroundStyle(.white.opacity(0.6)).accessibilityHidden(true)
            Slider(value: $tello.speed, in: 20...100, step: 10)
                .tint(Theme.sun)
                .accessibilityLabel("Speed")
                .accessibilityValue("\(Int(tello.speed)) percent")
            Image(systemName: "hare.fill").foregroundStyle(Theme.sun).accessibilityHidden(true)
            Text("\(Int(tello.speed))%")
                .font(.subheadline.monospacedDigit().weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 44, alignment: .trailing)
        }
    }

    private func micButton(compact: Bool) -> some View {
        Button { speech.toggle() } label: {
            Group {
                if compact {
                    Image(systemName: speech.listening ? "waveform" : "mic.fill")
                } else {
                    Label(speech.listening ? "Listening" : "Voice commands",
                          systemImage: speech.listening ? "waveform" : "mic.fill")
                }
            }
            .font(.headline)
            .lineLimit(1)
            .frame(minHeight: 24)
        }
        .buttonStyle(ChunkyStyle(color: speech.listening ? Theme.mint : Theme.cyan))
        .overlay {
            if speech.listening && !reduceMotion {
                PhaseAnimator([false, true]) { grown in
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(Theme.mint, lineWidth: 3)
                        .scaleEffect(grown ? 1.1 : 1)
                        .opacity(grown ? 0 : 0.9)
                } animation: { _ in .easeOut(duration: 1.0) }
                .padding(.bottom, 5)
                .allowsHitTesting(false)
            }
        }
        .accessibilityLabel(speech.listening ? "Stop listening" : "Start voice commands")
    }

    private var languageMenu: some View {
        Menu {
            Picker("Voice language", selection: Binding(get: { speech.locale }, set: { speech.setLocale($0) })) {
                Text("English").tag("en-US")
                Text("Français").tag("fr-FR")
            }
        } label: {
            Label(speech.locale == "fr-FR" ? "FR" : "EN", systemImage: "globe")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .frame(minWidth: 52, minHeight: 36)
                .padding(.horizontal, 8)
                .background(Theme.glass, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18)))
        }
        .accessibilityLabel("Voice language")
    }

    /// The action that fits the drone's state is bright; the other stays reachable, since app state can be stale.
    private var flightRow: some View {
        HStack(spacing: 10) {
            flightButton("Take off", "airplane.departure", .takeoff, color: Theme.sun, primary: !tello.flying)
            flightButton("Land", "airplane.arrival", .land, color: Theme.mint, primary: tello.flying)
            flightButton("Stop", "hand.raised.fill", .stop, color: Theme.cyan, primary: false)
                .frame(maxWidth: 104)
        }
    }

    private func flightButton(_ title: String, _ symbol: String, _ intent: Intent, color: Color, primary: Bool) -> some View {
        Button {
            FileLog.shared.log("ui", "tap \(title)")
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            tello.perform(intent)
        } label: {
            Label(title, systemImage: symbol)
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(minHeight: 24)
        }
        .buttonStyle(ChunkyStyle(color: primary ? color : Color.white.opacity(0.16),
                                 text: primary ? Theme.navy : .white))
        .disabled(!tello.connected)
        .opacity(tello.connected ? 1 : 0.45)
    }
}

/// Four-segment battery gauge: green, amber when low, red when critical.
struct BatteryMeter: View {
    let level: Int

    var body: some View {
        let filled = max(level > 0 ? 1 : 0, min(4, Int((Double(level) / 25).rounded(.up))))
        let color: Color = level < 20 ? Theme.coral : (level < 50 ? Theme.sun : Theme.mint)
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                ForEach(0..<4, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(i < filled ? color : Color.white.opacity(0.2))
                        .frame(width: 5, height: 12)
                }
            }
            Text("\(level)%").font(.subheadline.monospacedDigit().weight(.bold)).foregroundStyle(color)
        }
        .accessibilityLabel("Battery \(level) percent")
    }
}

/// Cuts the motors the instant the finger touches down, with no hold or confirm: in an emergency speed wins.
struct EmergencyButton: View {
    var soft = false
    var compact = false
    let action: () -> Void
    @State private var pressed = false

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                Circle().fill(Theme.coral.opacity(0.35)).offset(y: pressed ? 0 : 5)
                Circle().fill(pressed ? Color.white : Theme.coral).offset(y: pressed ? 4 : 0)
                Image(systemName: "exclamationmark.octagon.fill")
                    .font(compact ? .title3 : .title)
                    .foregroundStyle(pressed ? Theme.coral : Color.white)
                    .offset(y: pressed ? 4 : 0)
            }
            .frame(width: compact ? 52 : 64, height: compact ? 52 : 64)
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
                Text("Emergency").font(.caption2.weight(.heavy)).foregroundStyle(Theme.coral)
                Text(soft ? "drop & catch" : "cuts motors").font(.caption2).foregroundStyle(.white.opacity(0.7))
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
                    .foregroundStyle(.white.opacity(0.6))
                if let heard = action.heard {
                    Text("“\(heard)”").foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                Image(systemName: "arrow.right").font(.caption).foregroundStyle(.white.opacity(0.6))
                Text(action.command).bold().foregroundStyle(.white)
                Spacer(minLength: 4)
                badge
            }
            .font(.callout)
            if showFailure, case .failed(let why) = action.state {
                Text(why).font(.caption).foregroundStyle(Theme.coral)
            }
        }
    }

    @ViewBuilder private var badge: some View {
        switch action.state {
        case .sending: ProgressView().controlSize(.small).tint(Theme.cyan)
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.mint)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.coral)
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
        .presentationDetents([.medium])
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
        case .sent: return Theme.mint
        case .heard: return .primary
        case .error: return Theme.coral
        }
    }
}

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

/// Virtual joystick: reports (x, y) in -1...1 while held (y up positive), springs back to 0 on release.
/// The knob stays at the edge if the finger leaves the pad. With `lockAxis`, a drag sticks to one axis.
struct Joystick: View {
    let title: String
    let top: String
    let bottom: String
    let leftIcon: String
    let rightIcon: String
    var size: CGFloat = 148
    var lockAxis = false
    let onChange: (CGFloat, CGFloat) -> Void
    @State private var offset: CGSize = .zero
    @State private var locked: Axis?
    @State private var held = false
    private var knob: CGFloat { size * 0.34 }

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                Circle().fill(RadialGradient(colors: [Color.white.opacity(0.04), Color.white.opacity(0.16)],
                                             center: .center, startRadius: 0, endRadius: size / 2))
                Circle().strokeBorder(held ? Theme.cyan : Color.white.opacity(0.28), lineWidth: held ? 3 : 1.5)
                Circle().stroke(Color.white.opacity(0.14), style: StrokeStyle(lineWidth: 1, dash: [2, 6]))
                    .padding(size * 0.2)
                Rectangle().fill(Color.white.opacity(0.10)).frame(width: 1, height: size - 28)
                Rectangle().fill(Color.white.opacity(0.10)).frame(width: size - 28, height: 1)
                Circle()
                    .fill(RadialGradient(colors: [.white, Theme.cyan],
                                         center: UnitPoint(x: 0.35, y: 0.3), startRadius: 2, endRadius: knob * 0.8))
                    .frame(width: knob, height: knob)
                    .scaleEffect(held ? 1.1 : 1)
                    .shadow(color: held ? Theme.cyan.opacity(0.9) : .black.opacity(0.35), radius: held ? 14 : 4, y: held ? 0 : 2)
                    .offset(offset)
            }
            .frame(width: size, height: size)
            .shadow(color: held ? Theme.cyan.opacity(0.35) : .clear, radius: 18)
            .overlay(alignment: .top) { edgeText(top).padding(.top, 8) }
            .overlay(alignment: .bottom) { edgeText(bottom).padding(.bottom, 8) }
            .overlay(alignment: .leading) { edgeIcon(leftIcon).padding(.leading, 10) }
            .overlay(alignment: .trailing) { edgeIcon(rightIcon).padding(.trailing, 10) }
            .overlay { TouchPad(onChange: moved, onEnd: released) }
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundStyle(.white.opacity(0.85))
                .shadow(color: .black.opacity(0.6), radius: 2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) joystick")
        .accessibilityHint("Touch and drag to fly. Not available with VoiceOver; use voice commands.")
    }

    private func moved(_ p: CGPoint, _ viewSize: CGSize) {
        let r = (size - knob) / 2
        if !held { held = true; UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        var dx = p.x - viewSize.width / 2
        var dy = p.y - viewSize.height / 2
        if lockAxis {
            if locked == nil, hypot(dx, dy) > r * 0.25 {
                locked = abs(dx) > abs(dy) ? .horizontal : .vertical
            }
            if locked == .horizontal { dy = 0 }
            else if locked == .vertical { dx = 0 }
            else { dx = 0; dy = 0 }  // wait for the first clear direction
        }
        let d = hypot(dx, dy)
        if d > r { dx *= r / d; dy *= r / d }  // finger outside the pad: hold at the edge
        offset = CGSize(width: dx, height: dy)
        onChange(dx / r, -dy / r)
    }

    private func released() {
        locked = nil
        held = false
        withAnimation(.spring(duration: 0.18, bounce: 0.35)) { offset = .zero }
        onChange(0, 0)
    }

    private func edgeText(_ t: String) -> some View {
        Text(t).font(.caption2.weight(.heavy)).foregroundStyle(.white.opacity(0.75))
    }

    private func edgeIcon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 14, weight: .bold)).foregroundStyle(.white.opacity(0.75))
    }
}
