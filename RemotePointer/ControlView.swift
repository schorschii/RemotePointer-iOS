import SwiftUI
import AudioToolbox

/// Remote control screen for one connected computer.
struct ControlView: View {
    enum Mode: Hashable {
        case mouse, keyboard, scanner
    }

    let onEnd: (SessionEndReason) -> Void

    @StateObject private var session: ControlSession
    @EnvironmentObject private var store: Store
    @Environment(\.scenePhase) private var scenePhase

    @State private var mode: Mode = .mouse
    @State private var lockedFeature: Store.Feature?
    @State private var scannedCode: String?
    @State private var showHelp = false

    init(target: ConnectionTarget, onEnd: @escaping (SessionEndReason) -> Void) {
        _session = StateObject(wrappedValue: ControlSession(target: target))
        self.onEnd = onEnd
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $mode) {
                Label("mouse", systemImage: "cursorarrow.motionlines").tag(Mode.mouse)
                Label("keyboard", systemImage: "keyboard").tag(Mode.keyboard)
                Label("scanner", systemImage: "barcode.viewfinder").tag(Mode.scanner)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)

            switch mode {
            case .mouse:
                MouseControlView(session: session)
            case .keyboard:
                KeyboardControlView(session: session, onLocked: { lockedFeature = .keyboard })
            case .scanner:
                ScannerControlView(
                    paused: scannedCode != nil || lockedFeature != nil,
                    onCode: handleScanned
                )
            }
        }
        .navigationTitle(session.target.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Toggle("sync_clipboard", isOn: $session.syncClipboard)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .onAppear {
            session.onEnd = onEnd
            session.start()
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            session.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { session.appBecameActive() }
        }
        .alert("connfailed_title", isPresented: $session.showReconnect) {
            Button("reconnect") { session.reconnect() }
            Button("cancel", role: .cancel) { onEnd(.normalExit) }
        }
        .alert(lockedTitle, isPresented: Binding(
            get: { lockedFeature != nil },
            set: { if !$0 { lockedFeature = nil } }
        )) {
            Button("ok", role: .cancel) {}
            Button("more") { showHelp = true }
        } message: {
            Text("feature_locked_text")
        }
        .alert(Text(verbatim: scannedCode ?? ""), isPresented: Binding(
            get: { scannedCode != nil },
            set: { if !$0 { scannedCode = nil } }
        )) {
            Button("next_scan", role: .cancel) {}
        }
        .sheet(isPresented: $showHelp) {
            NavigationStack {
                HelpView(showsDoneButton: true)
            }
        }
    }

    private var lockedTitle: LocalizedStringKey {
        lockedFeature == .scanner ? "feature_locked_scanner" : "feature_locked_keyboard"
    }

    private func handleScanned(_ code: String, sendReturn: Bool) {
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        guard store.isUnlocked(.scanner) else {
            lockedFeature = .scanner
            return
        }
        session.sendText(code)
        if sendReturn { session.send("RETURN") }
        scannedCode = code
    }
}

// MARK: - Mouse / pointer

private struct MouseControlView: View {
    @ObservedObject var session: ControlSession

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                TapButton(accessibilityLabel: "page_up", action: { session.send("PREV") }) {
                    Image(systemName: "chevron.left").font(.system(size: 36, weight: .semibold))
                }
                .frame(width: 80)
                PressButton(accessibilityLabel: "show_pointer",
                            onPress: { session.pointer(true) },
                            onRelease: { session.pointer(false) }) {
                    Image(systemName: "scope").font(.system(size: 44))
                }
                TapButton(accessibilityLabel: "page_down", action: { session.send("NEXT") }) {
                    Image(systemName: "chevron.right").font(.system(size: 36, weight: .semibold))
                }
                .frame(width: 80)
            }
            .frame(height: 120)

            TouchpadView(session: session)

            HStack(spacing: 8) {
                PressButton(accessibilityLabel: "mouse_click_left",
                            onPress: { session.send("MDOWN") },
                            onRelease: { session.send("MUP") }) {
                    Image(systemName: "computermouse")
                }
                PressButton(accessibilityLabel: "mouse_click_right",
                            onPress: { session.send("MRIGHT") },
                            onRelease: {}) {
                    Image(systemName: "computermouse")
                }
            }
            .frame(height: 70)
        }
        .padding([.horizontal, .bottom])
    }
}

private struct TouchpadView: View {
    @ObservedObject var session: ControlSession
    @Environment(\.displayScale) private var displayScale

    /// Max movement (in pixels) and duration of a touch that is treated as a tap.
    private let clickMaxPixels: CGFloat = 5
    private let clickMaxDuration: TimeInterval = 0.4
    /// Time after a tap in which a second touch starts a double-click or a drag (tap-and-drag).
    private let doubleTapWindow: TimeInterval = 0.3

    /// Pending single click of the previous tap; cancelled if a second touch follows in time.
    private final class PendingClick {
        var work: DispatchWorkItem?
        func cancel() -> Bool {
            guard let work, !work.isCancelled else { return false }
            work.cancel()
            self.work = nil
            return true
        }
    }

    @State private var pendingClick = PendingClick()
    @State private var touchStart: Date?
    @State private var lastTranslation: CGSize = .zero
    @State private var sentX = 0
    @State private var sentY = 0
    /// The current touch directly followed a tap: moving it drags, lifting it quickly double-clicks.
    @State private var isSecondTouch = false
    /// The mouse button is held down on the computer (tap-and-drag in progress).
    @State private var isDragging = false
    @GestureState private var isTouching = false

    var body: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(Color(.secondarySystemBackground))
            .overlay(
                Text("touchpad")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isTouching) { _, state, _ in state = true }
                    .onChanged { value in touchChanged(value.translation) }
                    .onEnded { value in touchEnded(value.translation) }
            )
            // the gesture may be cancelled by the system without calling onEnded;
            // never leave the mouse button pressed on the computer
            .onChange(of: isTouching) { touching in
                if !touching { touchEnded(lastTranslation) }
            }
            .onDisappear {
                _ = pendingClick.cancel()
                if isDragging {
                    session.send("MUP")
                    isDragging = false
                }
            }
            .accessibilityLabel(Text("touchpad"))
    }

    private func touchChanged(_ translation: CGSize) {
        if touchStart == nil {
            touchStart = Date()
            sentX = 0
            sentY = 0
            isDragging = false
            // a touch shortly after a tap: the tap's click is replaced by a double-click or a drag
            isSecondTouch = pendingClick.cancel()
        }
        lastTranslation = translation
        // the server expects pixel deltas
        let x = Int(translation.width * displayScale)
        let y = Int(translation.height * displayScale)
        if isSecondTouch && !isDragging {
            // hold the pointer still until it is clear this is a drag and not a double tap,
            // so the button goes down where the item was tapped
            guard CGFloat(abs(x)) >= clickMaxPixels || CGFloat(abs(y)) >= clickMaxPixels else { return }
            session.send("MDOWN")
            isDragging = true
        }
        if x != sentX || y != sentY {
            session.send("M|\(x - sentX)|\(y - sentY)")
            sentX = x
            sentY = y
        }
    }

    private func touchEnded(_ translation: CGSize) {
        guard let start = touchStart else { return }
        touchStart = nil
        let isTap = Date().timeIntervalSince(start) < clickMaxDuration
            && abs(translation.width * displayScale) < clickMaxPixels
            && abs(translation.height * displayScale) < clickMaxPixels

        if isDragging {
            session.send("MUP")
            isDragging = false
        } else if isSecondTouch {
            // second tap: double-click; a held second touch without movement counts as a single click
            session.send("MLEFT")
            if isTap { session.send("MLEFT") }
        } else if isTap {
            // wait whether a second touch follows before clicking
            let pending = pendingClick
            let work = DispatchWorkItem { [session] in
                // the click has fired: later touches are no longer a second tap
                pending.work = nil
                session.send("MLEFT")
            }
            pendingClick.work = work
            DispatchQueue.main.asyncAfter(deadline: .now() + doubleTapWindow, execute: work)
        }
        isSecondTouch = false
    }
}

// MARK: - Keyboard

private struct KeyboardControlView: View {
    @ObservedObject var session: ControlSession
    let onLocked: () -> Void

    @EnvironmentObject private var store: Store
    @State private var sendImmediately = true
    @State private var keyboardVisible = true
    @State private var text = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Toggle("send_immediately", isOn: $sendImmediately)

                if sendImmediately {
                    ZStack {
                        KeyCaptureView(isFirstResponder: $keyboardVisible,
                                       onInsert: typed,
                                       onDelete: { session.send("BACKSPACE") })
                            .frame(width: 1, height: 1)
                            .opacity(0.01)
                        Button {
                            keyboardVisible.toggle()
                        } label: {
                            Image(systemName: "keyboard")
                                .font(.system(size: 64))
                                .frame(maxWidth: .infinity, minHeight: 110)
                        }
                        .accessibilityLabel(Text("show_or_hide_keyboard"))
                    }
                } else {
                    TextEditor(text: $text)
                        .frame(minHeight: 110)
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty {
                                Text("send_text_placeholder")
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 8)
                                    .allowsHitTesting(false)
                            }
                        }
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(.separator)))
                }

                Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        key("escape_key", command: "ESCAPE", label: Text("escape_key").bold())
                        key("up_arrow_key", command: "UP", label: Image(systemName: "arrow.up"))
                        if sendImmediately {
                            Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                        } else {
                            TapButton(accessibilityLabel: "send", action: sendText) {
                                Text("send").bold()
                            }
                        }
                    }
                    GridRow {
                        key("left_arrow_key", command: "LEFT", label: Image(systemName: "arrow.left"))
                        key("down_arrow_key", command: "DOWN", label: Image(systemName: "arrow.down"))
                        key("right_arrow_key", command: "RIGHT", label: Image(systemName: "arrow.right"))
                    }
                }
                .frame(height: 110)

                HStack(spacing: 8) {
                    key("previous", command: "PLAYPREV", label: Image(systemName: "backward.end.fill"))
                    key("play_pause", command: "PLAYPAUSE", label: Image(systemName: "playpause.fill"))
                    key("next", command: "PLAYNEXT", label: Image(systemName: "forward.end.fill"))
                    key("volume_down", command: "VOLUMEDOWN", label: Image(systemName: "speaker.minus.fill"))
                    key("volume_up", command: "VOLUMEUP", label: Image(systemName: "speaker.plus.fill"))
                }
                .frame(height: 50)

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                    ForEach(1...12, id: \.self) { number in
                        TapButton(accessibilityLabel: LocalizedStringKey(String("F\(number)")),
                                  action: { session.send("F\(number)") }) {
                            Text(verbatim: "F\(number)").bold()
                        }
                        .frame(height: 44)
                    }
                }
            }
            .padding()
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: sendImmediately) { immediately in
            keyboardVisible = immediately
        }
    }

    private func key<Label: View>(_ accessibilityLabel: LocalizedStringKey, command: String, label: Label) -> some View {
        TapButton(accessibilityLabel: accessibilityLabel, action: { session.send(command) }) { label }
    }

    private func typed(_ input: String) {
        let lines = input.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            if index > 0 { session.send("RETURN") }
            if line.isEmpty { continue }
            guard store.isUnlocked(.keyboard) else {
                keyboardVisible = false
                onLocked()
                return
            }
            session.sendText(line)
        }
    }

    private func sendText() {
        guard store.isUnlocked(.keyboard) else {
            onLocked()
            return
        }
        session.sendLines(text)
        text = ""
    }
}

// MARK: - Scanner

private struct ScannerControlView: View {
    let paused: Bool
    let onCode: (String, Bool) -> Void

    @State private var sendReturn = true
    @AppStorage("scan-mode") private var mode: ScanMode = .code

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $mode) {
                Text("scan_mode_code").tag(ScanMode.code)
                Text("scan_mode_text").tag(ScanMode.text)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.bottom, 8)

            ZStack(alignment: .bottom) {
                BarcodeScannerView(mode: mode, paused: paused) { code in
                    onCode(code, sendReturn)
                }
                .ignoresSafeArea(edges: .bottom)

                VStack(spacing: 12) {
                    Text(mode == .code ? "scan_hint_code" : "scan_hint_text")
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                        .padding(.horizontal)
                        .allowsHitTesting(false)

                    Toggle("send_return", isOn: $sendReturn)
                        .padding()
                        .background(.ultraThinMaterial)
                }
            }
        }
    }
}

// MARK: - Buttons

/// Large button that fires on tap.
private struct TapButton<Label: View>: View {
    let accessibilityLabel: LocalizedStringKey
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) {
            label()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(ControlButtonStyle())
        .accessibilityLabel(Text(accessibilityLabel))
    }
}

/// Large button reporting touch down and touch up separately.
private struct PressButton<Label: View>: View {
    let accessibilityLabel: LocalizedStringKey
    let onPress: () -> Void
    let onRelease: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var pressed = false

    var body: some View {
        label()
            .font(.system(size: 28))
            .foregroundStyle(Color.accentColor)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(pressed ? Color(.tertiarySystemFill) : Color(.secondarySystemBackground))
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !pressed {
                            pressed = true
                            onPress()
                        }
                    }
                    .onEnded { _ in
                        pressed = false
                        onRelease()
                    }
            )
            .accessibilityElement()
            .accessibilityLabel(Text(accessibilityLabel))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                onPress()
                onRelease()
            }
    }
}

private struct ControlButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3)
            .foregroundStyle(Color.accentColor)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(configuration.isPressed ? Color(.tertiarySystemFill) : Color(.secondarySystemBackground))
            )
    }
}
