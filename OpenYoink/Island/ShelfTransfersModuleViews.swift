import SwiftUI

struct IslandShelfModuleView: View {
    @Environment(ShelfStore.self) private var shelfStore

    var body: some View {
        VStack(spacing: 8) {
            IslandModuleHeader(
                title: "Shelf",
                subtitle: String(localized: "\(shelfStore.items.count) items"),
                systemImage: "tray.full"
            )
            ShelfView(presentationStyle: .island)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
