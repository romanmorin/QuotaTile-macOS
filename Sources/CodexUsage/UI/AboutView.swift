import SwiftUI

@MainActor struct AboutView: View {
    @ObservedObject var store: UsageStore
    var icon: NSImage? = NSApplication.shared.applicationIconImage
    var version: String = AppInfo.versionAndBuild()
    @State private var copied = false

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
                Button(store.text(copied ? "Copied" : "Copy Diagnostics")) {
                    copied = store.copySupportDiagnostics()
                }
                .controlSize(.small)
                .help(store.text("Copy a support summary without account details or personal paths."))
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
