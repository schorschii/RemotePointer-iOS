import SwiftUI
import StoreKit

/// Information screen: about, purchases, help and open source notes.
struct HelpView: View {
    var showsDoneButton = false

    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var unlockFeature: Store.Feature?
    @State private var unlockCode = ""
    @State private var unlocking = false
    @State private var unlockMessage: (title: String, text: String)?

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    private var feedbackURL: URL {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = Constants.emailAddress
        components.queryItems = [URLQueryItem(name: "subject", value: "Feedback RemotePointer")]
        return components.url!
    }

    var body: some View {
        List {
            Section {
                LabeledContent("app_version", value: version)
                LabeledContent("copyright", value: Constants.copyright)
                Link(destination: Constants.websiteURL) {
                    LabeledContent("website", value: Constants.websiteURL.host ?? "")
                }
                Link(destination: feedbackURL) {
                    LabeledContent("email", value: Constants.emailAddress)
                }
                if let licensee = store.licensee {
                    LabeledContent("licensee", value: licensee)
                }
            }

            Section("features") {
                FeatureRow(feature: .keyboard, title: "keyboard", description: "keyboard_description",
                           onDoubleTap: { openUnlockInput(.keyboard) })
                FeatureRow(feature: .scanner, title: "barcode_scanner", description: "barcode_scanner_description",
                           onDoubleTap: { openUnlockInput(.scanner) })
                Button("restore_purchases") {
                    Task { await store.restore() }
                }
            }

            Section("help") {
                Text("help_text")
                Link(destination: Constants.downloadURL) {
                    LabeledContent("desktop_app",
                                   value: Constants.downloadURL.absoluteString)
                }
            }

            Section("open_source") {
                Text("open_source_text")
                Link(Constants.repoURL.absoluteString, destination: Constants.repoURL)
            }
        }
        .navigationTitle("information")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsDoneButton {
                ToolbarItem(placement: .confirmationAction) {
                    Button("done") { dismiss() }
                }
            }
        }
        .alert("purchase_failed", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("ok", role: .cancel) {}
        } message: {
            Text(store.errorMessage ?? "")
        }
        .alert(unlockFeature == .scanner ? "barcode_scanner" : "keyboard", isPresented: Binding(
            get: { unlockFeature != nil },
            set: { if !$0 { unlockFeature = nil } }
        )) {
            TextField("unlock_code", text: $unlockCode)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            Button("cancel", role: .cancel) {}
            Button("ok") {
                if let feature = unlockFeature { unlock(feature, code: unlockCode) }
            }
        } message: {
            Text("unlock_code")
        }
        .alert(Text(verbatim: unlockMessage?.title ?? ""), isPresented: Binding(
            get: { unlockMessage != nil },
            set: { if !$0 { unlockMessage = nil } }
        )) {
            Button("ok", role: .cancel) {}
        } message: {
            Text(verbatim: unlockMessage?.text ?? "")
        }
        .overlay {
            if unlocking { ProgressView() }
        }
        .task {
            await store.loadProducts()
        }
    }

    private func openUnlockInput(_ feature: Store.Feature) {
        unlockCode = ""
        unlockFeature = feature
    }

    private func unlock(_ feature: Store.Feature, code: String) {
        unlocking = true
        Task {
            defer { unlocking = false }
            do {
                let result = try await store.unlock(feature, code: code)
                var lines: [String] = []
                if let licensee = result.licensee, !licensee.isEmpty { lines.append(licensee) }
                if let remaining = result.remaining {
                    lines.append(String(format: String(localized: "activations_remaining"), remaining))
                }
                unlockMessage = (String(localized: "activation_success"), lines.joined(separator: "\n\n"))
            } catch {
                unlockMessage = (String(localized: "activation_failed"), error.localizedDescription)
            }
        }
    }
}

private struct FeatureRow: View {
    let feature: Store.Feature
    let title: LocalizedStringKey
    let description: LocalizedStringKey
    /// Hidden manual unlock with a code (double tap on the feature text).
    let onDoubleTap: () -> Void

    @EnvironmentObject private var store: Store
    @State private var purchasing = false

    var body: some View {
        HStack(spacing: 12) {
            let unlocked = store.isUnlocked(feature)
            Image(systemName: unlocked ? "checkmark.circle.fill" : "lock.fill")
                .font(.title2)
                .foregroundStyle(unlocked ? Color.green : Color.secondary)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(description).font(.footnote).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: onDoubleTap)
            Spacer()
            if !unlocked {
                if purchasing {
                    ProgressView()
                } else {
                    Button {
                        purchasing = true
                        Task {
                            await store.purchase(feature)
                            purchasing = false
                        }
                    } label: {
                        if let product = store.products[feature] {
                            Text(product.displayPrice)
                        } else {
                            Text("buy_now")
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
