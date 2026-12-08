import Foundation
import StoreKit

/// In-app purchases that unlock the keyboard and barcode scanner features.
@MainActor
final class Store: ObservableObject {
    enum Feature: String, CaseIterable {
        case keyboard
        case scanner

        /// App Store Connect product identifier (non-consumable).
        var productID: String { "systems.sieber.RemotePointer." + rawValue }

        /// Feature identifier for unlock codes (same as the Android app, so codes work on both).
        var unlockFeatureID: String { "systems.sieber.remotespotlight." + rawValue }

        var prefKey: String {
            switch self {
            case .keyboard: return PrefKey.purchasedKeyboard
            case .scanner: return PrefKey.purchasedScanner
            }
        }
    }

    @Published private(set) var products: [Feature: Product] = [:]
    @Published private(set) var unlocked: Set<Feature> = []
    @Published var errorMessage: String?

    private var updatesTask: Task<Void, Never>?

    init() {
        // cached state first: StoreKit may need a moment to report entitlements
        for feature in Feature.allCases where UserDefaults.standard.bool(forKey: feature.prefKey) {
            unlocked.insert(feature)
        }
        updatesTask = Task { [weak self] in
            for await result in Transaction.updates {
                await self?.handle(result)
            }
        }
        Task {
            await loadProducts()
            await refreshEntitlements()
        }
    }

    deinit {
        updatesTask?.cancel()
    }

    func isUnlocked(_ feature: Feature) -> Bool {
        unlocked.contains(feature)
    }

    func loadProducts() async {
        do {
            let loaded = try await Product.products(for: Feature.allCases.map(\.productID))
            var map: [Feature: Product] = [:]
            for product in loaded {
                if let feature = Feature.allCases.first(where: { $0.productID == product.id }) {
                    map[feature] = product
                }
            }
            products = map
        } catch {
            print("Store: cannot load products: \(error)")
        }
    }

    func refreshEntitlements() async {
        for await result in Transaction.currentEntitlements {
            await handle(result)
        }
    }

    func purchase(_ feature: Feature) async {
        if products[feature] == nil { await loadProducts() }
        guard let product = products[feature] else {
            errorMessage = String(localized: "could_not_fetch_prices")
            return
        }
        do {
            switch try await product.purchase() {
            case .success(let result):
                await handle(result)
            case .userCancelled, .pending:
                break
            @unknown default:
                break
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func restore() async {
        do {
            try await AppStore.sync()
        } catch {
            errorMessage = error.localizedDescription
        }
        await refreshEntitlements()
    }

    // MARK: - Manual unlock with a code bought outside the App Store

    struct UnlockResult {
        var licensee: String?
        var remaining: Int?
    }

    struct UnlockError: LocalizedError {
        var errorDescription: String?
    }

    private static let unlockURL = URL(string: "https://apps.sieber.systems/activate")!
    private static let licenseeKey = "licensee"

    @Published private(set) var licensee: String? = UserDefaults.standard.string(forKey: Store.licenseeKey)

    /// Validates an unlock code with the activation server and unlocks the feature.
    func unlock(_ feature: Feature, code: String) async throws -> UnlockResult {
        var request = URLRequest(url: Self.unlockURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue(feature.unlockFeatureID, forHTTPHeaderField: "X-Unlock-Feature")
        request.setValue(code.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "X-Unlock-Code")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw UnlockError(errorDescription: String(localized: "check_internet_conn"))
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // the activation server answers with the non-standard status 999 on success
        guard status == 999 else {
            throw UnlockError(errorDescription: String(localized: "invalid_code") + " (\(status))")
        }

        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let result = UnlockResult(licensee: json?["licensee"] as? String, remaining: json?["remaining"] as? Int)
        if let name = result.licensee, !name.isEmpty {
            licensee = name
            UserDefaults.standard.set(name, forKey: Self.licenseeKey)
        }
        unlocked.insert(feature)
        UserDefaults.standard.set(true, forKey: feature.prefKey)
        return result
    }

    private func handle(_ result: VerificationResult<Transaction>) async {
        guard case .verified(let transaction) = result else { return }
        if transaction.revocationDate == nil,
           let feature = Feature.allCases.first(where: { $0.productID == transaction.productID }) {
            unlocked.insert(feature)
            UserDefaults.standard.set(true, forKey: feature.prefKey)
        }
        await transaction.finish()
    }
}
