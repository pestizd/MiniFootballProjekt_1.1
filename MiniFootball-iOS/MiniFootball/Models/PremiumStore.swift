import Foundation
import Observation
import StoreKit

/// Premium unlock: a one-time, non-consumable purchase through the App Store.
/// Free players get two kits, two balls and the Stadium pitch; Premium unlocks
/// every pitch, ball, kit, pattern and custom colours.
///
/// Debug builds also have a switch in Settings that unlocks Premium for
/// testing without buying it. It does not exist in release builds.
@MainActor
@Observable
final class PremiumStore {
    static let productID = "com.pestizd.minifootball.premium"

    private static let purchasedKey = "minifootball.premium.purchased"
    private static let debugKey = "minifootball.premium.debugUnlocked"

    private(set) var product: Product?
    /// Owned through the App Store. Cached so the game knows before StoreKit answers.
    private(set) var purchased: Bool {
        didSet { UserDefaults.standard.set(purchased, forKey: Self.purchasedKey) }
    }
    private(set) var isWorking = false
    var message: String?

    #if DEBUG || TESTER_SWITCH
    var debugUnlocked: Bool {
        didSet { UserDefaults.standard.set(debugUnlocked, forKey: Self.debugKey) }
    }
    #else
    let debugUnlocked = false
    #endif

    var isUnlocked: Bool { purchased || debugUnlocked }

    @ObservationIgnored private var updates: Task<Void, Never>?

    init() {
        purchased = UserDefaults.standard.bool(forKey: Self.purchasedKey)
        #if DEBUG || TESTER_SWITCH
        debugUnlocked = UserDefaults.standard.bool(forKey: Self.debugKey)
        #endif
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let transaction) = result {
                    await transaction.finish()
                    await self?.refresh()
                }
            }
        }
        Task { [weak self] in
            await self?.refresh()
            await self?.loadProduct()
        }
    }

    var priceText: String? { product?.displayPrice }

    func loadProduct() async {
        guard product == nil else { return }
        product = try? await Product.products(for: [Self.productID]).first
    }

    /// Re-reads what the App Store says this Apple ID owns.
    func refresh() async {
        var owns = false
        for await result in Transaction.currentEntitlements {
            if case .verified(let t) = result, t.productID == Self.productID, t.revocationDate == nil {
                owns = true
            }
        }
        purchased = owns
    }

    func purchase() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        await loadProduct()
        guard let product else {
            message = "Premium isn't available right now. Check your connection and try again."
            return
        }
        do {
            switch try await product.purchase() {
            case .success(let verification):
                if case .verified(let transaction) = verification {
                    await transaction.finish()
                    purchased = true
                    Haptics.shared.win()
                } else {
                    message = "The purchase couldn't be verified."
                }
            case .pending:
                message = "Your purchase is waiting for approval."
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            message = error.localizedDescription
        }
    }

    func restore() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        try? await AppStore.sync()
        await refresh()
        message = purchased ? "Premium restored. Enjoy!" : "No Premium purchase was found for this Apple ID."
    }
}
