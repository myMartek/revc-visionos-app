// What Klepton's play-area files (KleptonRoomStore.swift, KleptonRoomSpace.swift, copied unchanged) take from the rest of
// Klepton: its two-language text helper and the two calls into its controller code. Here they are the app's own (vcT,
// GameController). The rooms themselves are the ones every AVP Play game shares (keychain group <team>.avpplay.shared).
import Foundation
import GameController

func klT(_ en: String, _ de: String) -> String { vcT(en, de) }

enum KleptonControllers {
    /// The paired spatial controllers (PS VR2 Sense), as Klepton's KleptonControllers.spatialControllers().
    static func spatialControllers() -> [GCController] {
        guard #available(visionOS 26.0, *) else { return [] }
        return GCController.controllers().filter { $0.productCategory == GCProductCategorySpatialController }
    }
    /// 0 = left, 1 = right, from the vendor name's suffix (Klepton's KleptonControllers.hand(of:)).
    static func hand(of c: GCController) -> Int {
        let name = c.vendorName ?? ""
        return name.hasSuffix("(L)") || name.hasSuffix("(Left)") ? 0 : 1
    }
}
