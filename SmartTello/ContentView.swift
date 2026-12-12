import SwiftUI

struct ContentView: View {
    @StateObject private var tello = TelloClient()
    @StateObject private var speech = SpeechListener()
    @StateObject private var video = TelloVideo()
    @Environment(\.scenePhase) private var scenePhase
    @State private var showLog = false
    @State private var showSettings = false

    var body: some View {
        VStack(spacing: 12) {
            cockpit
            sticks        // where resting thumbs land
            speedRow
            voiceRow
            flightRow     // bottom edge: deliberate taps
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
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
        .sheet(isPresented: $showLog) { LogSheet(tello: tello) }
        .sheet(isPresented: $showSettings) { SettingsSheet(tello: tello) }
        .persistentSystemOverlays(.hidden)      // hide the home indicator...
        .defersSystemGestures(on: .bottom)      // ...so a drag near the bottom edge isn't taken by iOS
    }

    // MARK: Cockpit (video + status + voice feedback)

    /// The camera view is the hero; status sits on top of it and voice feedback underneath, as a caption.
    private var cockpit: some View {
        ZStack {
            Color.black
            if tello.cameraOn { VideoSurface(view: video.view) }
            placeholder
        }
        .frame(maxWidth: .infinity, minHeight: 150, maxHeight: .infinity)  // takes all slack; controls stay in thumb reach below
        .overlay(alignment: .top) { topBar.padding(8) }
        .overlay(alignment: .bottom) { caption.padding(8) }
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.12)))
    }

    @ViewBuilder private var placeholder: some View {
        if !tello.connected {
            VStack(spacing: 8) {
                Image(systemName: "wifi.slash").font(.title)
                Text("Not connected").font(.headline)
                Text("Join the TELLO-… Wi-Fi in Settings").font(.subheadline).opacity(0.8)
                Button("Retry") { tello.reconnect() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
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

    private var topBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(tello.connected ? .green : .red).frame(width: 10, height: 10)
                Text(statusText).font(.subheadline.weight(.semibold))
                if tello.connected, let b = tello.battery {
                    Label("\(b)%", systemImage: batterySymbol(b))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(b < 20 ? .red : .primary)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .background(.ultraThinMaterial, in: Capsule())
            .accessibilityElement(children: .combine)

            Spacer(minLength: 0)
            roundButton("Toggle camera", tello.cameraOn ? "video.fill" : "video.slash") {
                tello.setCamera(!tello.cameraOn)
            }
            roundButton("Show log", "list.bullet.rectangle") { showLog = true }
            roundButton("Settings", "gearshape.fill") { showSettings = true }
        }
    }

    private var statusText: String {
        guard tello.connected else { return "Offline" }
        return tello.flying ? "Flying" : "On ground"
    }

    private func batterySymbol(_ b: Int) -> String {
        switch b {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    private func roundButton(_ label: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .background(.ultraThinMaterial, in: Circle())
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
                        Image(systemName: "waveform").foregroundStyle(.green)
                        Text(speech.liveText.isEmpty ? "Say a command…" : "“\(speech.liveText)”")
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                            .foregroundStyle(speech.liveText.isEmpty ? .secondary : .primary)
                    }
                }
                if let last { ActionRow(action: last, showFailure: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    // MARK: Voice + speed

    private var voiceRow: some View {
        HStack(spacing: 10) {
            Button { speech.toggle() } label: {
                Label(speech.listening ? "Listening" : "Voice commands",
                      systemImage: speech.listening ? "mic.fill" : "mic")
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            .tint(speech.listening ? .green : .accentColor)
            .accessibilityHint(speech.listening ? "Stops listening" : "Starts listening for spoken flight commands")

            Menu {
                Picker("Voice language", selection: Binding(get: { speech.locale }, set: { speech.setLocale($0) })) {
                    Text("English").tag("en-US")
                    Text("Français").tag("fr-FR")
                }
            } label: {
                Label(speech.locale == "fr-FR" ? "FR" : "EN", systemImage: "globe")
                    .frame(minWidth: 52, minHeight: 36)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Voice language")
        }
    }

    private var speedRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "tortoise.fill").foregroundStyle(.secondary).accessibilityHidden(true)
            Slider(value: $tello.speed, in: 20...100, step: 10)
                .accessibilityLabel("Speed")
                .accessibilityValue("\(Int(tello.speed)) percent")
            Image(systemName: "hare.fill").foregroundStyle(.secondary).accessibilityHidden(true)
            Text("\(Int(tello.speed))%")
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .frame(width: 44, alignment: .trailing)
        }
    }

    // MARK: Flight

    /// The action that fits the drone's state is filled; the other stays reachable, since app state can be stale.
    private var flightRow: some View {
        HStack(spacing: 10) {
            flightButton("Take off", "airplane.departure", .takeoff, tint: .green, primary: !tello.flying)
            flightButton("Land", "airplane.arrival", .land, tint: .orange, primary: tello.flying)
            flightButton("Stop", "hand.raised.fill", .stop, tint: .accentColor, primary: false)
                .frame(maxWidth: 104)
        }
    }

    private func flightButton(_ title: String, _ symbol: String, _ intent: Intent, tint: Color, primary: Bool) -> some View {
        Button {
            FileLog.shared.log("ui", "tap \(title)")
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            tello.perform(intent)
        } label: {
            Label(title, systemImage: symbol)
                .labelStyle(.titleAndIcon)
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.borderedProminent)
        .tint(primary ? tint : Color(.tertiarySystemFill))
        .foregroundStyle(primary ? Color.white : tint)
        .disabled(!tello.connected)
    }

    private var sticks: some View {
        HStack(alignment: .bottom) {
            Joystick(title: "Altitude · turn", top: "UP", bottom: "DOWN",
                     leftIcon: "arrow.counterclockwise", rightIcon: "arrow.clockwise",
                     lockAxis: true) { tello.setLeftStick($0, $1) }
            Spacer(minLength: 0)
            EmergencyButton(soft: tello.softEmergency) { tello.perform(.emergency) }
                .padding(.bottom, 24)
            Spacer(minLength: 0)
            Joystick(title: "Move · sideways", top: "FORWARD", bottom: "BACK",
                     leftIcon: "arrow.left", rightIcon: "arrow.right") { tello.setRightStick($0, $1) }
        }
        .opacity(tello.connected ? 1 : 0.45)
    }
}

/// Cuts the motors the instant the finger touches down, with no hold or confirm: in an emergency speed wins.
struct EmergencyButton: View {
    var soft = false
    let action: () -> Void
    @State private var pressed = false

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                Circle().fill(Color.red.opacity(pressed ? 0.9 : 0.16))
                Circle().stroke(Color.red.opacity(0.6), lineWidth: 3)
                Image(systemName: "exclamationmark.octagon.fill")
                    .font(.title)
                    .foregroundStyle(pressed ? Color.white : Color.red)
            }
            .frame(width: 64, height: 64)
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

            Text("Emergency").font(.caption2.weight(.bold)).foregroundStyle(.red)
            Text(soft ? "drop & catch" : "cuts motors").font(.caption2).foregroundStyle(.secondary)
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
                    .foregroundStyle(.secondary)
                if let heard = action.heard {
                    Text("“\(heard)”").foregroundStyle(.secondary).lineLimit(1)
                }
                Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                Text(action.command).bold()
                Spacer(minLength: 4)
                badge
            }
            .font(.callout)
            if showFailure, case .failed(let why) = action.state {
                Text(why).font(.caption).foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder private var badge: some View {
        switch action.state {
        case .sending: ProgressView().controlSize(.small)
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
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
        case .sent: return .green
        case .heard: return .primary
        case .error: return .red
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
    var lockAxis = false
    let onChange: (CGFloat, CGFloat) -> Void
    @State private var offset: CGSize = .zero
    @State private var locked: Axis?
    private let size: CGFloat = 140
    private let knob: CGFloat = 48

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                Circle().fill(Color(.secondarySystemFill))
                Circle().stroke(Color.secondary.opacity(0.3), lineWidth: 1)
                Rectangle().fill(Color.secondary.opacity(0.25)).frame(width: 1, height: size - 28)
                Rectangle().fill(Color.secondary.opacity(0.25)).frame(width: size - 28, height: 1)
                Circle().fill(Color.accentColor.opacity(0.9)).frame(width: knob, height: knob).offset(offset)
            }
            .frame(width: size, height: size)
            .overlay(alignment: .top) { edgeText(top).padding(.top, 8) }
            .overlay(alignment: .bottom) { edgeText(bottom).padding(.bottom, 8) }
            .overlay(alignment: .leading) { edgeIcon(leftIcon).padding(.leading, 10) }
            .overlay(alignment: .trailing) { edgeIcon(rightIcon).padding(.trailing, 10) }
            .overlay { TouchPad(onChange: moved, onEnd: released) }
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) joystick")
        .accessibilityHint("Touch and drag to fly. Not available with VoiceOver; use voice commands.")
    }

    private func moved(_ p: CGPoint, _ viewSize: CGSize) {
        let r = (size - knob) / 2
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
        withAnimation(.spring(duration: 0.15)) { offset = .zero }
        onChange(0, 0)
    }

    private func edgeText(_ t: String) -> some View {
        Text(t).font(.caption2.weight(.bold)).foregroundStyle(.secondary)
    }

    private func edgeIcon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 14, weight: .bold)).foregroundStyle(.secondary)
    }
}
