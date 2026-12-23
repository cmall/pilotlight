#if DEBUG
import SwiftUI
import WidgetKit

/// Every widget at its real size with live data, for checking layouts (-widgets).
struct WidgetGallery: View {
    @State private var fleet = SharedStore.fleet

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                let s = fleet?.servers.first
                HStack(spacing: 14) {
                    tile(170, 170) { ServersWidgetView(fleet: fleet, family: .systemSmall) }
                    tile(170, 170) { ServerWidgetView(fleet: fleet, server: s, family: .systemSmall) }
                }
                tile(364, 170) { ServersWidgetView(fleet: fleet, family: .systemMedium) }
                tile(364, 170) { ServerWidgetView(fleet: fleet, server: s, family: .systemMedium) }
                HStack(spacing: 14) {
                    tile(170, 170) { MediaWidgetView(fleet: fleet, family: .systemSmall) }
                    tile(170, 170) { InternetWidgetView(fleet: fleet, family: .systemSmall) }
                }
                tile(364, 170) { MediaWidgetView(fleet: fleet, family: .systemMedium) }
                tile(364, 382) { ServersWidgetView(fleet: fleet, family: .systemLarge) }
                HStack(spacing: 14) {
                    ServersWidgetView(fleet: fleet, family: .accessoryRectangular).frame(width: 172, height: 76)
                    ServersWidgetView(fleet: fleet, family: .accessoryCircular).frame(width: 76, height: 76)
                }
            }
            .padding()
        }
        .defaultScrollAnchor(DebugLaunch.value("-widgets") == "bottom" ? .bottom : .top)
        .background(Color(.systemGray4))
        .task {
            fleet = await StatusRefresher.refresh(maxAge: 0, canNotify: true)
        }
    }

    private func tile<V: View>(_ w: CGFloat, _ h: CGFloat, @ViewBuilder content: () -> V) -> some View {
        content().padding(16).frame(width: w, height: h)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 24))
    }
}
#endif
