import SwiftUI

/// App root after setup: the VPN-style Connect screen first, the original Locus map second.
struct MainTabView: View {
    @State private var selection = 0

    var body: some View {
        TabView(selection: $selection) {
            ConnectView()
                .tabItem { Label("Connect", systemImage: "globe.europe.africa.fill") }
                .tag(0)

            RootView()
                .tabItem { Label("Map", systemImage: "map.fill") }
                .tag(1)
        }
        .tint(LocusTheme.accent)
    }
}
