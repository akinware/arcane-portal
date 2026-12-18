import AppKit
import NXLibraryCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class SteamPersonalizations {
    static let shared = SteamPersonalizations()
    let metadata = SteamPersonalizationStore(directory: AppData.supportRoot.appendingPathComponent("integrations/steam/personal"))
    var artwork: SteamPersonalizationStore { metadata }
}
