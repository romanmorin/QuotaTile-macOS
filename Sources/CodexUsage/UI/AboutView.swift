import SwiftUI

@MainActor struct AboutView: View {
    @ObservedObject var store: UsageStore
    var icon: NSImage? = NSApplication.shared.applicationIconImage
    var version: String = AppInfo.versionAndBuild()

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if let icon {
                    Image(nsImage: icon).resizable().scaledToFit()
                        .frame(width: 96, height: 96).accessibilityHidden(true)
                }
                VStack(spacing: 4) {
                    Text("QuotaTile").font(.title2.weight(.semibold))
                    Text(version).font(.callout).foregroundStyle(.secondary)
                }
                Text(store.text("Your Codex usage at a glance."))
                    .fixedSize(horizontal: false, vertical: true)
                if let url = AppInfo.officialUsageURL {
                    Link(destination: url) {
                        Text(store.text("Official Usage")).foregroundStyle(.primary)
                    }
                    .modifier(NativeUsageButtonStyle())
                    .help(store.text("Open the official Codex usage page"))
                }
                Text(store.text("Unofficial utility. Not affiliated with or endorsed by OpenAI."))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 360).padding(.top, 8)
                projectLinks
                Divider().frame(maxWidth: 180).padding(.vertical, 4)
                DiagnosticsCopyButton(store: store) { store.copySupportDiagnostics() }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(32)
        }
    }

    var projectLinks: some View {
        HStack(spacing: 18) {
            if let url = AppInfo.privacyURL {
                Link(store.text("Privacy"), destination: url).help(url.absoluteString)
            }
            if let url = AppInfo.securityURL {
                Link(store.text("Security"), destination: url).help(url.absoluteString)
            }
        }
        .font(.callout)
    }
}

@MainActor struct DiagnosticsCopyButton: View {
    @ObservedObject var store: UsageStore
    let copy: () -> Bool
    @State private var copiedUntil: ContinuousClock.Instant?

    var body: some View {
        Button(store.text(copiedUntil == nil ? "Copy Diagnostics" : "Copied")) {
            copiedUntil = copy() ? .now + .seconds(2) : nil
        }
        .controlSize(.small)
        .help(store.text("Copy a support summary without account details or personal paths."))
        .task(id: copiedUntil) {
            guard let deadline = copiedUntil else { return }
            do { try await Task.sleep(until: deadline, clock: .continuous) }
            catch { return }
            if copiedUntil == deadline { copiedUntil = nil }
        }
        .onDisappear { copiedUntil = nil }
        // Settings is retained across closes, so its tab can stay mounted.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
            if event.object is SettingsWindow { copiedUntil = nil }
        }
    }
}
