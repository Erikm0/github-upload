import NetworkExtension
import SwiftUI

/// Step-by-step setup of the local loopback tunnel (Clash Mi + loopback profile).
/// Used inside a NavigationStack (Settings) or wrapped by `TunnelSetupSheet`.
struct TunnelSetupView: View {
    /// Run the connection check as soon as the screen opens (used after a failed connect).
    var autoRun = false

    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var pairing: PairingStore

    @State private var checks: [TunnelCheck] = []
    @State private var checking = false
    @State private var reportCopied = false
    @State private var hasClashMi = LoopbackTunnel.hasClashMi
    @State private var hasLocalDevVPN = LoopbackTunnel.hasLocalDevVPN
    @State private var connected = LoopbackTunnel.isConnected
    @State private var copiedLink = false
    @State private var copiedYAML = false
    @State private var showProfile = false

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Circle()
                        .fill(connected ? LocusTheme.statusGood : LocusTheme.statusWarn)
                        .frame(width: 12, height: 12)
                        .shadow(color: (connected ? LocusTheme.statusGood : LocusTheme.statusWarn).opacity(0.7), radius: 4)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(connected ? "Tunnel is on" : "Tunnel is off")
                            .font(.headline)
                        Text(connected
                             ? "LocSim can reach iOS's location service."
                             : "Finish the steps below, then come back here.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            } footer: {
                Text("This tunnel only sends traffic for \(TunnelConfig.targetIP) back into this iPhone, so LocSim can talk to the phone's own developer services. It does not change your IP address, and other traffic goes out directly as usual.")
            }

            Section {
                Button {
                    runCheck()
                } label: {
                    HStack {
                        Label(checking ? "Checking…" : "Run check", systemImage: "stethoscope")
                        if checking {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(checking)
                ForEach(checks) { check in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: check.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(check.ok ? LocusTheme.statusGood : LocusTheme.statusBad)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(check.title)
                                .font(.subheadline.weight(.semibold))
                            Text(check.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
                if !checks.isEmpty {
                    Button {
                        UIPasteboard.general.string = TunnelDiagnostics.reportText(checks)
                        reportCopied = true
                    } label: {
                        Label(reportCopied ? "Report copied" : "Copy report", systemImage: reportCopied ? "checkmark" : "doc.on.doc")
                    }
                }
            } header: {
                Text("Check connection")
            } footer: {
                Text("If connecting fails, run this: it shows which step is missing. The first red line is the one to fix.")
            }

            if hasLocalDevVPN {
                Section("Tunnel app already installed") {
                    Text("An older tunnel app is installed on this iPhone and will be used. Tap Start tunnel below.")
                        .font(.subheadline)
                }
            } else {
                Section {
                    stepRow(number: 1, title: "Install Clash Mi", detail: "Free app from the App Store (by Supernova Nebula LLC). It provides the local tunnel LocSim needs.", done: hasClashMi)
                    Button {
                        LoopbackTunnel.openAppStore()
                    } label: {
                        Label(hasClashMi ? "Clash Mi is installed" : "Get Clash Mi (App Store)", systemImage: hasClashMi ? "checkmark.circle.fill" : "arrow.down.app.fill")
                    }
                    .disabled(hasClashMi)
                } header: {
                    Text("Step 1")
                }

                Section {
                    stepRow(number: 2, title: "Add the loopback profile (once)", detail: "Copy the link, open Clash Mi, tap + (add profile / “Add config link”), paste the link, save it, and select it.", done: false)
                    Button {
                        LoopbackTunnel.copyProfileLink()
                        copiedLink = true
                    } label: {
                        Label(copiedLink ? "Link copied" : "Copy profile link", systemImage: copiedLink ? "checkmark" : "link")
                    }
                    Button {
                        LoopbackTunnel.openTunnelApp()
                    } label: {
                        Label("Open Clash Mi", systemImage: "arrow.up.forward.app")
                    }
                    .disabled(!hasClashMi)
                    DisclosureGroup("Show the profile", isExpanded: $showProfile) {
                        Text(LoopbackTunnel.profileYAML)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                        Button {
                            LoopbackTunnel.copyProfileYAML()
                            copiedYAML = true
                        } label: {
                            Label(copiedYAML ? "Profile copied" : "Copy profile text", systemImage: copiedYAML ? "checkmark" : "doc.on.doc")
                        }
                    }
                } header: {
                    Text("Step 2")
                } footer: {
                    Text("Link: \(LoopbackTunnel.profileLink) (the same 10-line profile StikDebug uses).")
                }
            }

            Section {
                Button {
                    LoopbackTunnel.openInstalled()
                } label: {
                    Label(connected ? "Tunnel is on" : "Start tunnel", systemImage: "power.circle.fill")
                        .font(.headline)
                }
                .disabled(!LoopbackTunnel.isInstalled)
            } header: {
                Text(hasLocalDevVPN ? "Switch it on" : "Step 3: switch it on")
            } footer: {
                Text("Or open \(LoopbackTunnel.provider.name) and turn its connection on yourself. Be on Wi‑Fi for the first virtual location. iPhone allows only one VPN at a time, so another VPN app (e.g. NordVPN) has to be off while this tunnel is on.")
            }
        }
        .navigationTitle("Local tunnel")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            refresh()
            if autoRun, checks.isEmpty { runCheck() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NEVPNStatusDidChange)) { _ in
            refresh()
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                refresh()
            }
        }
    }

    private func stepRow(number: Int, title: String, detail: String, done: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(done ? LocusTheme.statusGood : LocusTheme.accent.opacity(0.25))
                    .frame(width: 28, height: 28)
                if done {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black)
                } else {
                    Text("\(number)")
                        .font(.subheadline.weight(.bold))
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func refresh() {
        hasClashMi = LoopbackTunnel.hasClashMi
        hasLocalDevVPN = LoopbackTunnel.hasLocalDevVPN
        connected = LoopbackTunnel.isConnected
    }

    private func runCheck() {
        guard !checking else { return }
        checking = true
        reportCopied = false
        Task {
            checks = await TunnelDiagnostics.run(hasPairingFile: pairing.hasPairingFile)
            checking = false
            refresh()
        }
    }
}

/// `TunnelSetupView` presented modally, with its own navigation bar and Done button.
struct TunnelSetupSheet: View {
    var autoRun = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TunnelSetupView(autoRun: autoRun)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}
