import MapKit
import NetworkExtension
import SwiftUI

/// VPN-app-style home screen: status + Quick Connect, exact map picker, named saved places,
/// and a country list.
struct ConnectView: View {
    @EnvironmentObject private var session: SpoofSession
    @EnvironmentObject private var pairing: PairingStore
    @EnvironmentObject private var store: ConnectStore
    @Environment(\.scenePhase) private var scenePhase

    @State private var search = ""
    @State private var region: String?
    @State private var expanded: Set<String> = []
    @State private var showSettings = false
    @State private var showTunnelSetup = false
    @State private var tunnelAutoRun = false
    @StateObject private var wifi = WiFiStatus()
    @State private var showPicker = false
    @State private var pickerStart: CLLocationCoordinate2D?
    @State private var renaming: SavedPlace?
    @State private var renameText = ""
    @State private var pendingSave: CLLocation?
    @State private var showSaveNamePrompt = false
    @State private var newPlaceName = ""
    @State private var vpnConnected = LocalDevVPN.isConnected
    @State private var camera: MapCameraPosition = .automatic

    private var isBusy: Bool { store.isConnecting || store.isReadingLocation || session.isBusy }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    private var visibleCountries: [CatalogCountry] {
        CountryCatalog.all.filter { country in
            (region == nil || country.region == region) && country.matches(search)
        }
    }

    private var recentCountries: [CatalogCountry] {
        store.recentCountryCodes.compactMap { CountryCatalog.country(code: $0) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    StatusCard(camera: $camera, isBusy: isBusy, onWiFi: wifi.onWiFi) {
                        tunnelAutoRun = true
                        showTunnelSetup = true
                    }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }

                if let notice = store.notice {
                    Section {
                        NoticeRow(text: notice) { store.notice = nil }
                    }
                }

                setupSection

                Section {
                    placeButtons
                    if session.favorites.isEmpty {
                        Text("No saved places yet. Save where you are now, or pick any spot on the map and save it with a name.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(session.favorites) { place in
                        savedPlaceRow(place)
                    }
                } header: {
                    Text("Saved places")
                } footer: {
                    Text("Tap a place to go there. Swipe left to rename or delete; touch and hold for more. “Save my location” reads your real GPS — if a virtual location is on, it pauses for a few seconds and then comes back.")
                }

                if search.isEmpty, !recentCountries.isEmpty {
                    Section("Recent") {
                        recentStrip
                            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    }
                }

                Section {
                    regionStrip
                        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                }

                Section {
                    if visibleCountries.isEmpty {
                        Text("No country or city matches “\(search)”.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(visibleCountries) { country in
                        countryRow(country)
                        if expanded.contains(country.code) || (!search.isEmpty && !country.name.localizedStandardContains(search) && country.cities.count > 1) {
                            ForEach(country.cities(matching: search)) { city in
                                cityRow(country: country, city: city)
                            }
                        }
                    }
                } header: {
                    Text(region ?? "All countries")
                } footer: {
                    Text("\(CountryCatalog.all.count) countries. Tap a country to appear in its main city, or open it to pick another city.")
                }

                Section {
                    Toggle("Vary position inside the city", isOn: $store.varyPosition)
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("When on, you land at a random spot up to 200 m from the city centre instead of exactly on it.")
                        Text("LocSim \(appVersion) · tunnel app: \(LoopbackTunnel.provider.name)")
                            .font(.caption2.monospaced())
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search countries or cities")
            .navigationTitle("LocSim")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        openPicker(at: nil)
                    } label: {
                        Image(systemName: "mappin.and.ellipse")
                    }
                    .accessibilityLabel("Choose on map")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .sheet(isPresented: $showTunnelSetup, onDismiss: refreshTunnel) {
                TunnelSetupSheet(autoRun: tunnelAutoRun)
            }
            .sheet(isPresented: $showPicker) {
                LocationPickerView(start: pickerStart)
            }
            .alert("Name this place", isPresented: $showSaveNamePrompt) {
                TextField("e.g. Home, Office, Gym", text: $newPlaceName)
                Button("Save") { saveReadLocation() }
                Button("Cancel", role: .cancel) { pendingSave = nil }
            } message: {
                Text("Your real location was read. Give it a name so you can jump back here with one tap.")
            }
            .alert("Rename place", isPresented: Binding(
                get: { renaming != nil },
                set: { if !$0 { renaming = nil } }
            )) {
                TextField("Name", text: $renameText)
                Button("Save") {
                    if let place = renaming { session.renameFavorite(place, to: renameText) }
                    renaming = nil
                }
                Button("Cancel", role: .cancel) { renaming = nil }
            }
            .onAppear {
                refreshTunnel()
                session.startLocationUpdates()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { refreshTunnel() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .NEVPNStatusDidChange)) { _ in
                refreshTunnel()
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    refreshTunnel()
                }
            }
        }
    }

    // MARK: - Setup

    @ViewBuilder
    private var setupSection: some View {
        if !pairing.hasPairingFile || !vpnConnected || (!wifi.onWiFi && !session.isSpoofing) {
            Section {
                if !wifi.onWiFi && !session.isSpoofing {
                    SetupRow(
                        icon: "wifi.exclamationmark",
                        title: "Connect to Wi‑Fi",
                        detail: "You're on mobile data. The first connection needs Wi‑Fi; once the virtual location is on, mobile data is fine.",
                        action: "Check"
                    ) {
                        tunnelAutoRun = true
                        showTunnelSetup = true
                    }
                }
                if !pairing.hasPairingFile {
                    SetupRow(
                        icon: "key.fill",
                        title: "Pair this iPhone",
                        detail: "One-time setup. iOS 27: pair on the iPhone itself. iOS 18–26: import a pairing file made with idevice_pair.",
                        action: "Open"
                    ) { showSettings = true }
                }
                if !vpnConnected {
                    SetupRow(
                        icon: "lock.shield.fill",
                        title: "Turn on the local tunnel",
                        detail: "LocSim reaches iOS's location service through a local tunnel app (Clash Mi, free). It doesn't change your IP and nothing leaves your phone.",
                        action: "Set up"
                    ) {
                        tunnelAutoRun = false
                        showTunnelSetup = true
                    }
                }
            } header: {
                Text("Setup")
            }
        }
    }

    // MARK: - Saved places & map picker

    private var placeButtons: some View {
        HStack(spacing: 10) {
            Button {
                saveMyLocation()
            } label: {
                HStack(spacing: 6) {
                    if store.isReadingLocation {
                        ProgressView()
                    } else {
                        Image(systemName: "square.and.arrow.down.fill")
                    }
                    Text("Save my location")
                }
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
            .buttonStyle(.bordered)
            .tint(LocusTheme.accent)
            .disabled(isBusy)

            Button {
                openPicker(at: nil)
            } label: {
                Label("Choose on map", systemImage: "mappin.and.ellipse")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .tint(LocusTheme.accent)
            .foregroundStyle(.black)
        }
        .padding(.vertical, 4)
    }

    private func savedPlaceRow(_ place: SavedPlace) -> some View {
        Button {
            store.connect(toSaved: place, session: session, pairing: pairing)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "mappin.circle.fill")
                    .font(.title2)
                    .foregroundStyle(LocusTheme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(place.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(String(format: "%.5f, %.5f", place.latitude, place.longitude))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if isCurrent(place) {
                    Text("Connected")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(LocusTheme.statusGood)
                }
            }
            .contentShape(Rectangle())
        }
        .disabled(isBusy)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                session.removeFavorite(place)
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                startRename(place)
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            .tint(.orange)
        }
        .contextMenu {
            Button {
                store.connect(toSaved: place, session: session, pairing: pairing)
            } label: {
                Label("Go here", systemImage: "location.fill")
            }
            Button {
                startRename(place)
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            Button {
                openPicker(at: place.coordinate)
            } label: {
                Label("Show on map", systemImage: "map")
            }
            Button(role: .destructive) {
                session.removeFavorite(place)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private func isCurrent(_ place: SavedPlace) -> Bool {
        guard session.isSpoofing, let sim = session.simulated else { return false }
        return abs(sim.latitude - place.latitude) < 0.00005 && abs(sim.longitude - place.longitude) < 0.00005
    }

    private func startRename(_ place: SavedPlace) {
        renameText = place.name
        renaming = place
    }

    /// Opens the map picker at `coordinate`, else at the current virtual location, else at the real one.
    private func openPicker(at coordinate: CLLocationCoordinate2D?) {
        pickerStart = coordinate ?? (session.isSpoofing ? session.simulated : nil) ?? session.realCoordinate
        showPicker = true
    }

    private func saveMyLocation() {
        Task {
            guard let fix = await store.readRealLocation(session: session, pairing: pairing) else { return }
            pendingSave = fix
            newPlaceName = await ConnectStore.suggestedName(for: fix.coordinate) ?? "My location"
            showSaveNamePrompt = true
        }
    }

    private func saveReadLocation() {
        guard let fix = pendingSave else { return }
        let trimmed = newPlaceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? "My location" : trimmed
        session.addFavorite(name: name, coordinate: fix.coordinate)
        store.notice = "Saved “\(name)” (accurate to about \(Int(fix.horizontalAccuracy.rounded())) m)."
        pendingSave = nil
    }

    // MARK: - Lists

    private var recentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(recentCountries) { country in
                    Button {
                        store.connect(to: country, session: session, pairing: pairing)
                    } label: {
                        HStack(spacing: 6) {
                            Text(country.flag)
                            Text(country.name)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private var regionStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                regionChip(title: "All", value: nil)
                ForEach(CountryCatalog.regions, id: \.self) { name in
                    regionChip(title: name, value: name)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func regionChip(title: String, value: String?) -> some View {
        let selected = region == value
        return Button {
            region = value
        } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(selected ? .black : .primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Capsule().fill(selected ? LocusTheme.accent : Color.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    private func isActive(_ country: CatalogCountry, city: CatalogCity? = nil) -> Bool {
        guard session.isSpoofing, let target = store.currentTarget(simulated: session.simulated),
              target.kind == .country, target.countryCode == country.code else { return false }
        if let city { return target.subtitle == city.name }
        return true
    }

    private func countryRow(_ country: CatalogCountry) -> some View {
        HStack(spacing: 12) {
            Button {
                store.connect(to: country, session: session, pairing: pairing)
            } label: {
                HStack(spacing: 12) {
                    Text(country.flag)
                        .font(.system(size: 30))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(country.name)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        Text(country.cities.count > 1 ? "\(country.defaultCity.name) + \(country.cities.count - 1) more" : country.defaultCity.name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if isActive(country) {
                        Text("Connected")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(LocusTheme.statusGood)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(isBusy)

            if country.cities.count > 1 {
                Button {
                    if expanded.contains(country.code) {
                        expanded.remove(country.code)
                    } else {
                        expanded.insert(country.code)
                    }
                } label: {
                    Image(systemName: expanded.contains(country.code) ? "chevron.up" : "chevron.down")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(expanded.contains(country.code) ? "Hide cities" : "Show cities")
            }
        }
    }

    private func cityRow(country: CatalogCountry, city: CatalogCity) -> some View {
        Button {
            store.connect(to: country, city: city, session: session, pairing: pairing)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "building.2")
                    .foregroundStyle(.secondary)
                    .frame(width: 30)
                Text(city.name)
                    .foregroundStyle(.primary)
                Spacer()
                if isActive(country, city: city) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(LocusTheme.statusGood)
                }
            }
            .padding(.leading, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(isBusy)
    }

    private func refreshTunnel() {
        vpnConnected = LocalDevVPN.isConnected
    }
}

// MARK: - Status card

private struct StatusCard: View {
    @EnvironmentObject private var session: SpoofSession
    @EnvironmentObject private var pairing: PairingStore
    @EnvironmentObject private var store: ConnectStore
    @Binding var camera: MapCameraPosition
    let isBusy: Bool
    let onWiFi: Bool
    /// Opens the tunnel setup with the connection check running.
    let onDiagnose: () -> Void

    private var target: ConnectTarget? { store.currentTarget(simulated: session.simulated) }

    private var hasProblem: Bool { session.lastError != nil || session.status.isDropped }

    private var stateColor: Color {
        if store.isConnecting { return LocusTheme.statusWarn }
        switch session.status {
        case .active: return LocusTheme.statusGood
        case .connecting, .reconnecting: return LocusTheme.statusWarn
        case .dropped: return LocusTheme.statusBad
        case .idle: return Color.secondary
        }
    }

    private var headline: String {
        if store.isConnecting { return "Connecting…" }
        switch session.status {
        case .active: return "Virtual location on"
        case .connecting: return "Connecting…"
        case .reconnecting: return "Reconnecting…"
        case .dropped: return "Interrupted"
        case .idle: return "Showing your real location"
        }
    }

    private var placeTitle: String {
        guard session.isSpoofing else { return "Not connected" }
        if let target {
            if target.kind == .country, let country = CountryCatalog.country(code: target.countryCode) {
                return "\(country.flag) \(country.name)"
            }
            return "📍 \(target.title)"
        }
        return "📍 Custom location"
    }

    private var placeSubtitle: String {
        guard session.isSpoofing, let sim = session.simulated else {
            return "Pick a country below or tap Quick Connect"
        }
        if let target { return target.subtitle }
        return String(format: "%.4f, %.4f (set on the Map tab)", sim.latitude, sim.longitude)
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                Map(position: $camera, interactionModes: []) {
                    if let sim = session.simulated, session.isSpoofing {
                        Annotation("", coordinate: sim) {
                            Circle()
                                .fill(LocusTheme.statusGood)
                                .frame(width: 16, height: 16)
                                .overlay(Circle().stroke(.white, lineWidth: 3))
                                .shadow(color: LocusTheme.statusGood.opacity(0.8), radius: 8)
                        }
                    }
                }
                .mapStyle(.standard(pointsOfInterest: .excludingAll))
                .frame(height: 150)
                .allowsHitTesting(false)

                HStack(spacing: 8) {
                    Circle()
                        .fill(stateColor)
                        .frame(width: 9, height: 9)
                        .shadow(color: stateColor.opacity(0.8), radius: 4)
                    Text(headline)
                        .font(.footnote.weight(.semibold))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(.ultraThinMaterial))
                .padding(12)
            }

            VStack(spacing: 14) {
                VStack(spacing: 4) {
                    Text(placeTitle)
                        .font(.title2.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(placeSubtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }

                if case .dropped(let reason) = session.status, !reason.isEmpty {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(LocusTheme.statusBad)
                        .multilineTextAlignment(.center)
                } else if let error = session.lastError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(LocusTheme.statusBad)
                        .multilineTextAlignment(.center)
                }

                if hasProblem {
                    if !onWiFi && !session.isSpoofing {
                        Label("You're on mobile data. Connect to Wi‑Fi, then try again.", systemImage: "wifi.exclamationmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(LocusTheme.statusWarn)
                    }
                    Button {
                        onDiagnose()
                    } label: {
                        Label("Check connection", systemImage: "stethoscope")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                }

                if session.isSpoofing {
                    Button(role: .destructive) {
                        store.disconnect(session: session, pairing: pairing)
                    } label: {
                        Text("Disconnect")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LocusTheme.danger)
                    .disabled(isBusy)
                } else {
                    Button {
                        store.quickConnect(session: session, pairing: pairing)
                    } label: {
                        VStack(spacing: 2) {
                            if isBusy {
                                ProgressView().tint(.black)
                            } else {
                                Text("Quick Connect")
                                    .font(.headline)
                            }
                            if let last = store.lastTarget {
                                Text("to \(last.title) · \(last.subtitle)")
                                    .font(.caption)
                                    .lineLimit(1)
                            }
                        }
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LocusTheme.accent)
                    .disabled(isBusy)
                }
            }
            .padding(16)
        }
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onAppear { recenter() }
        .onChange(of: session.simulated?.latitude) { _, _ in recenter() }
        .onChange(of: session.simulated?.longitude) { _, _ in recenter() }
        .onChange(of: session.isSpoofing) { _, _ in recenter() }
    }

    private func recenter() {
        if session.isSpoofing, let sim = session.simulated {
            withAnimation(.easeInOut(duration: 0.6)) {
                camera = .region(MKCoordinateRegion(center: sim, latitudinalMeters: 60_000, longitudinalMeters: 60_000))
            }
        } else {
            withAnimation(.easeInOut(duration: 0.6)) {
                camera = .region(MKCoordinateRegion(
                    center: CLLocationCoordinate2D(latitude: 25, longitude: 10),
                    span: MKCoordinateSpan(latitudeDelta: 120, longitudeDelta: 170)
                ))
            }
        }
    }
}

// MARK: - Small rows

private struct SetupRow: View {
    let icon: String
    let title: String
    let detail: String
    let action: String
    let perform: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(LocusTheme.statusWarn)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(action, action: perform)
                .buttonStyle(.bordered)
                .font(.subheadline.weight(.semibold))
        }
        .padding(.vertical, 2)
    }
}

private struct NoticeRow: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(LocusTheme.accent)
            Text(text)
                .font(.subheadline)
            Spacer(minLength: 8)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss")
        }
    }
}
