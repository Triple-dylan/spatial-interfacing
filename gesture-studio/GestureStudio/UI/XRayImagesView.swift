import SwiftUI

/// The X-ray pictures, placed exactly over their windows, between the video and the overlay.
struct XRayImagesView: View {
    @EnvironmentObject private var controller: StudioController

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(windowRects) { item in
                if let image = controller.xrayImages[item.id] {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                        .frame(width: item.rect.w, height: item.rect.h)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        // Slight flicker, like a live scanner feed.
                        .opacity(0.9 + 0.1 * GestureOverlayView.hash(Int(truncatingIfNeeded: controller.videoFlickerTick) &+ item.id))
                        .position(x: item.rect.center.x, y: item.rect.center.y)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private struct Item: Identifiable {
        let id: Int
        let rect: CGRectLike
    }

    private var windowRects: [Item] {
        var items = controller.windows.map { Item(id: $0.id, rect: $0.rect) }
        if let draft = controller.draftWindow {
            items.append(Item(id: -1, rect: draft.rect))
        }
        return items
    }
}
