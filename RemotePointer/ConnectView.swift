import SwiftUI

/// Start screen: lists computers found on the local network and allows a manual connection.
struct ConnectView: View {
    private enum Route: Hashable {
        case control(ConnectionTarget)
        case help
    }

    @StateObject private var discovery = DiscoveryService()
    @Environment(\.scenePhase) private var scenePhase

    @State private var path: [Route] = []
    @State private var authCodeComputer: ControlComputer?
    @State private var authCode = ""
    @State private var showManualConnection = false
    @State private var endMessage: String?

    var body: some View {
        NavigationStack(path: $path) {
            content
                .contentShape(Rectangle())
                // hidden demo mode (e.g. for App Store review): tap the start screen 3 times
                .simultaneousGesture(TapGesture(count: 3).onEnded {
                    if path.isEmpty { path.append(.control(.demo)) }
                })
                .navigationTitle("app_name")
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Menu {
                            Button {
                                showManualConnection = true
                            } label: {
                                Label("manual_connection", systemImage: "plus")
                            }
                            Button {
                                path.append(.help)
                            } label: {
                                Label("information", systemImage: "info.circle")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .control(let target):
                        ControlView(target: target) { reason in
                            path.removeAll()
                            endMessage = reason.message
                        }
                    case .help:
                        HelpView()
                    }
                }
        }
        .onChange(of: path) { newPath in
            updateDiscovery(active: newPath.isEmpty && scenePhase == .active)
        }
        .onChange(of: scenePhase) { phase in
            updateDiscovery(active: path.isEmpty && phase == .active)
        }
        .onAppear {
            updateDiscovery(active: path.isEmpty)
        }
        .alert("auth_code", isPresented: Binding(
            get: { authCodeComputer != nil },
            set: { if !$0 { authCodeComputer = nil } }
        )) {
            TextField("auth_code", text: $authCode)
                .keyboardType(.numberPad)
            Button("cancel", role: .cancel) {}
            Button("ok") {
                if let computer = authCodeComputer {
                    connect(ConnectionTarget(name: computer.hostname, address: computer.address,
                                             port: Constants.controlPort, authCode: authCode))
                }
            }
        } message: {
            if let computer = authCodeComputer {
                Text(verbatim: "\(computer.hostname) (\(computer.address))")
            }
        }
        .sheet(isPresented: $showManualConnection) {
            ManualConnectionView { target in
                showManualConnection = false
                connect(target)
            }
        }
        .alert("connfailed_title", isPresented: Binding(
            get: { endMessage != nil },
            set: { if !$0 { endMessage = nil } }
        )) {
            Button("ok", role: .cancel) {}
        } message: {
            Text(endMessage ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        if discovery.computers.isEmpty {
            ScrollView {
                VStack(spacing: 24) {
                    ProgressView()
                    Text(linkified(String(format: String(localized: "add_computer"),
                                               Constants.desktopAppVersion, Constants.downloadURL.absoluteString)))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .padding(32)
            }
        } else {
            List(discovery.computers) { computer in
                Button {
                    authCode = AuthCodeStore.code(for: computer.address)
                    authCodeComputer = computer
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(computer.hostname)
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Text(computer.address)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    /// Makes the URLs in a (localized) text tappable.
    private func linkified(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return result
        }
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let url = match.url,
                  let range = Range(match.range, in: text),
                  let lower = AttributedString.Index(range.lowerBound, within: result),
                  let upper = AttributedString.Index(range.upperBound, within: result) else { continue }
            result[lower..<upper].link = url
        }
        return result
    }

    private func updateDiscovery(active: Bool) {
        if active { discovery.start() } else { discovery.stop() }
    }

    private func connect(_ target: ConnectionTarget) {
        let defaults = UserDefaults.standard
        defaults.set(target.address, forKey: PrefKey.address)
        defaults.set(Int(target.port), forKey: PrefKey.port)
        AuthCodeStore.save(target.authCode, for: target.address)
        path.append(.control(target))
    }
}

/// Form for connecting to a computer by IP address.
private struct ManualConnectionView: View {
    let onConnect: (ConnectionTarget) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var address = UserDefaults.standard.string(forKey: PrefKey.address) ?? ""
    @State private var port: String = {
        let saved = UserDefaults.standard.integer(forKey: PrefKey.port)
        return String(saved > 0 ? saved : Int(Constants.controlPort))
    }()
    @State private var authCode = AuthCodeStore.code(for: UserDefaults.standard.string(forKey: PrefKey.address) ?? "")

    private var parsedPort: UInt16? { UInt16(port.trimmingCharacters(in: .whitespaces)) }
    private var trimmedAddress: String { address.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        NavigationStack {
            Form {
                TextField("ip_address", text: $address)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: address) { newAddress in
                        // fill in the code remembered for this address
                        authCode = AuthCodeStore.code(for: newAddress)
                    }
                TextField("port", text: $port)
                    .keyboardType(.numberPad)
                TextField("auth_code", text: $authCode)
                    .keyboardType(.numberPad)
            }
            .navigationTitle("manual_connection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("ok") {
                        guard let parsedPort else { return }
                        onConnect(ConnectionTarget(name: trimmedAddress, address: trimmedAddress,
                                                   port: parsedPort, authCode: authCode))
                    }
                    .disabled(trimmedAddress.isEmpty || parsedPort == nil)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
