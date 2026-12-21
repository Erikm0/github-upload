import MapKit
import SwiftUI

/// Choose an exact spot, like the desktop app: tap the map (long-press and drag the pin to
/// fine-tune), search an address, or paste coordinates / a map link. Then "Go here" or save it
/// under a name.
struct LocationPickerView: View {
    @EnvironmentObject private var session: SpoofSession
    @EnvironmentObject private var pairing: PairingStore
    @EnvironmentObject private var store: ConnectStore
    @Environment(\.dismiss) private var dismiss

    @StateObject private var search = PlaceSearchCompleter()
    @State private var position: MapCameraPosition
    @State private var pin: CLLocationCoordinate2D?
    @State private var pinTitle: String?
    @State private var address: String?
    @State private var query = ""
    @State private var inputError: String?
    @State private var isDraggingPin = false
    @State private var suppressNextTap = false
    @State private var mapStyleIndex = 0
    @State private var showNamePrompt = false
    @State private var nameText = ""
    @State private var savedName: String?
    @State private var lookupTask: Task<Void, Never>?
    @FocusState private var searchFocused: Bool

    init(start: CLLocationCoordinate2D?) {
        _pin = State(initialValue: start)
        if let start {
            _position = State(initialValue: .region(MKCoordinateRegion(center: start, latitudinalMeters: 1500, longitudinalMeters: 1500)))
        } else {
            _position = State(initialValue: .userLocation(fallback: .automatic))
        }
    }

    private var mapStyle: MapStyle {
        switch mapStyleIndex {
        case 1: return .imagery
        case 2: return .hybrid
        default: return .standard
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchArea
                ZStack(alignment: .bottom) {
                    map
                    if searchFocused, !query.isEmpty, !search.results.isEmpty {
                        suggestions
                    }
                }
                bottomCard
            }
            .navigationTitle("Choose a location")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Map style", selection: $mapStyleIndex) {
                            Label("Standard", systemImage: "map").tag(0)
                            Label("Satellite", systemImage: "globe.europe.africa").tag(1)
                            Label("Hybrid", systemImage: "square.2.layers.3d").tag(2)
                        }
                    } label: {
                        Image(systemName: "square.2.layers.3d")
                    }
                    .accessibilityLabel("Map style")
                }
            }
            .alert("Name this place", isPresented: $showNamePrompt) {
                TextField("e.g. Home, Office, Gym", text: $nameText)
                Button("Save") { savePin() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("It appears under Saved places, so you can jump here with one tap.")
            }
            .onAppear {
                if let pin { lookUpAddress(pin) }
            }
        }
    }

    // MARK: - Search / coordinates

    private var searchArea: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Address, place, or coordinates / map link", text: $query)
                    .focused($searchFocused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit(submitQuery)
                    .onChange(of: query) { _, newValue in
                        inputError = nil
                        search.query = newValue
                    }
                if !query.isEmpty {
                    Button {
                        query = ""
                        search.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(.secondarySystemBackground)))

            if let inputError {
                Text(inputError)
                    .font(.caption)
                    .foregroundStyle(LocusTheme.statusBad)
            } else {
                Text("Tap the map to place the pin · long-press and drag it to fine-tune")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var suggestions: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(search.results.prefix(8).enumerated()), id: \.offset) { _, completion in
                    Button {
                        select(completion)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(completion.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            if !completion.subtitle.isEmpty {
                                Text(completion.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 14)
                }
            }
        }
        .frame(maxHeight: 280)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.regularMaterial))
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.top, 4)
    }

    private func submitQuery() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // Coordinates or a map link? Use them directly.
        if text.rangeOfCharacter(from: .decimalDigits) != nil {
            switch CoordinateParser.parse(text) {
            case .success(let coordinate):
                setPin(coordinate, title: nil, moveCamera: true)
                query = ""
                search.query = ""
                searchFocused = false
                return
            case .failure(let error):
                if error == .linkWithoutCoordinates || text.lowercased().hasPrefix("geo:") {
                    inputError = error.localizedDescription
                    return
                }
            }
        }
        // Otherwise: a free-text place search (Apple Maps).
        Task {
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = text
            if let item = try? await MKLocalSearch(request: request).start().mapItems.first {
                setPin(item.placemark.coordinate, title: item.name, moveCamera: true)
                query = ""
                search.query = ""
                searchFocused = false
            } else {
                inputError = "No place found for “\(text)”. Try a more specific address, or paste coordinates."
            }
        }
    }

    private func select(_ completion: MKLocalSearchCompletion) {
        Task {
            let request = MKLocalSearch.Request(completion: completion)
            if let item = try? await MKLocalSearch(request: request).start().mapItems.first {
                setPin(item.placemark.coordinate, title: item.name ?? completion.title, moveCamera: true)
                query = ""
                search.query = ""
                searchFocused = false
            } else {
                inputError = "Couldn't open that result. Try another one."
            }
        }
    }

    // MARK: - Map

    private var map: some View {
        MapReader { proxy in
            Map(position: $position) {
                UserAnnotation()

                if let sim = session.simulated, session.isSpoofing {
                    Annotation("Now", coordinate: sim) {
                        Circle()
                            .fill(LocusTheme.statusGood)
                            .frame(width: 14, height: 14)
                            .overlay(Circle().stroke(.white, lineWidth: 2))
                    }
                }

                if let pin {
                    Annotation("", coordinate: pin, anchor: .bottom) {
                        MapDropPin(
                            selected: false,
                            isDragging: isDraggingPin,
                            onSelect: {
                                suppressNextTap = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { suppressNextTap = false }
                            },
                            onRemove: {},
                            onDragBegan: {
                                searchFocused = false
                                suppressNextTap = true
                                isDraggingPin = true
                            },
                            onDragMoved: { globalPoint in
                                if let coordinate = proxy.convert(globalPoint, from: .global) {
                                    self.pin = coordinate
                                }
                            },
                            onDragEnded: {
                                isDraggingPin = false
                                if let pin = self.pin { setPin(pin, title: nil, moveCamera: false) }
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { suppressNextTap = false }
                            }
                        )
                    }
                }
            }
            .mapStyle(mapStyle)
            .mapControls {
                MapUserLocationButton()
                MapCompass()
                MapScaleView()
            }
            .onTapGesture { point in
                searchFocused = false
                guard !suppressNextTap, !isDraggingPin else { return }
                if let coordinate = proxy.convert(point, from: .local) {
                    setPin(coordinate, title: nil, moveCamera: false)
                }
            }
        }
    }

    private func setPin(_ coordinate: CLLocationCoordinate2D, title: String?, moveCamera: Bool) {
        pin = coordinate
        pinTitle = title
        savedName = nil
        if moveCamera {
            withAnimation(.easeInOut(duration: 0.5)) {
                position = .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: 1200, longitudinalMeters: 1200))
            }
        }
        lookUpAddress(coordinate)
    }

    private func lookUpAddress(_ coordinate: CLLocationCoordinate2D) {
        address = nil
        lookupTask?.cancel()
        lookupTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            let name = await ConnectStore.suggestedName(for: coordinate)
            guard !Task.isCancelled, let current = pin,
                  abs(current.latitude - coordinate.latitude) < 0.000001,
                  abs(current.longitude - coordinate.longitude) < 0.000001 else { return }
            address = name
        }
    }

    // MARK: - Bottom card

    private var bottomCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let pin {
                VStack(alignment: .leading, spacing: 3) {
                    Text(pinTitle ?? address ?? "Selected point")
                        .font(.headline)
                        .lineLimit(2)
                    if pinTitle != nil, let address {
                        Text(address)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        Text(CoordinateParser.decimalText(pin))
                            .font(.caption.monospaced())
                        Button {
                            UIPasteboard.general.string = CoordinateParser.decimalText(pin)
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.caption)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(LocusTheme.accent)
                        .accessibilityLabel("Copy coordinates")
                    }
                    Text(CoordinateParser.dmsText(pin))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                    if let savedName {
                        Label("Saved as “\(savedName)”", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(LocusTheme.statusGood)
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        nameText = pinTitle ?? address ?? ""
                        showNamePrompt = true
                    } label: {
                        Label("Save…", systemImage: "star.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.bordered)
                    .tint(LocusTheme.accent)

                    Button {
                        store.connect(toCoordinate: pin, title: pinTitle ?? address ?? "", session: session, pairing: pairing)
                        dismiss()
                    } label: {
                        Label("Go here", systemImage: "location.fill")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LocusTheme.accent)
                    .foregroundStyle(.black)
                    .disabled(store.isConnecting || session.isBusy)
                }
            } else {
                Text("Tap the map, search an address, or paste coordinates to choose where you want to be.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.systemBackground))
    }

    private func savePin() {
        guard let pin else { return }
        let name = nameText.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = name.isEmpty ? (pinTitle ?? address ?? CoordinateParser.decimalText(pin)) : name
        session.addFavorite(name: finalName, coordinate: pin)
        savedName = finalName
    }
}
