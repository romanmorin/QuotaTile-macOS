import SwiftUI
import ServiceManagement
import IconSwitching

struct SettingsView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var appearance: MenuAppearance
    @ObservedObject var appAppearance: AppAppearancePreferences
    @StateObject private var login: LoginItemController
    var touchBar: UsageTouchBarController?
    var applicationIcon: ApplicationIconController?
    var iconPreview: (ApplicationIconChoice) -> NSImage?

    init(store: UsageStore, appearance: MenuAppearance = MenuAppearance(),
         appAppearance: AppAppearancePreferences = AppAppearancePreferences(),
         touchBar: UsageTouchBarController? = nil, applicationIcon: ApplicationIconController? = nil,
         login: LoginItemController = LoginItemController(),
         iconPreview: @escaping (ApplicationIconChoice) -> NSImage? = { ApplicationIconChoice.preview($0) }) {
        self.store = store
        self.appearance = appearance
        self.appAppearance = appAppearance
        self.touchBar = touchBar
        self.applicationIcon = applicationIcon
        self.iconPreview = iconPreview
        _login = StateObject(wrappedValue: login)
    }
    private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        LabeledContent {
            content().frame(maxWidth: .infinity, alignment: .trailing)
        } label: {
            Text(label).frame(width: 150, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
    private func sizeRow(_ key: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        let label = store.text(key)
        let points = store.localizer.format("%ld pt", Int(value.wrappedValue))
        return row(label) {
            HStack(spacing: 8) {
                Text(points).monospacedDigit().accessibilityHidden(true)
                Stepper(label, value: value, in: range)
                    .labelsHidden()
                    .accessibilityValue(Text(points))
            }.fixedSize()
        }
    }
    private func colorRow(_ key: String, custom: MenuColor?, set: @escaping (MenuColor?) -> Void) -> some View {
        row(store.text(key)) {
            HStack(spacing: 10) {
                Picker(store.text(key), selection: Binding(get: { custom != nil }, set: {
                    set($0 ? MenuColor(red: 0.1, green: 0.45, blue: 0.9) : nil)
                })) {
                    Text(store.text("System")).tag(false)
                    Text(store.text("Custom")).tag(true)
                }.labelsHidden().fixedSize()
                if let custom {
                    ColorPicker(store.text(key), selection: Binding(get: { Color(nsColor: custom.native) }, set: {
                        set(MenuColor(NSColor($0)))
                    }), supportsOpacity: false).labelsHidden()
                }
            }
        }
    }
    var body: some View {
        TabView {
            Form {
                Section(store.text("General")) {
                    row(store.text("Automatic refresh")) {
                        Picker(store.text("Automatic refresh"), selection: $store.interval) {
                            ForEach([1, 5, 15, 30], id: \.self) { value in
                                Text(store.localizer.format(value == 1 ? "%ld minute" : "%ld minutes", value)).tag(value)
                            }
                        }.labelsHidden()
                    }
                    Toggle(store.text("Launch at Login"), isOn: Binding(get: { login.requested }, set: login.setEnabled))
                    note(store.text(login.statusDescription))
                    if let error = login.error {
                        Text(store.text(error)).font(.caption).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Section(store.text("Menu Bar")) {
                    Toggle(store.text("Show menu-bar icon"), isOn: $store.showIcon)
                    Group {
                        row(store.text("Menu-bar symbol")) {
                            Picker(store.text("Menu-bar symbol"), selection: Binding(get: { appearance.symbol }, set: appearance.setSymbol)) {
                                ForEach(MenuSymbol.allCases) { symbol in
                                    Text(store.text(symbol.title)).tag(symbol)
                                }
                            }.labelsHidden()
                        }
                        sizeRow("Icon size", value: Binding(get: { Double(appearance.iconSize) },
                                                            set: appearance.setIconSize), range: 12...18)
                        colorRow("Icon colour", custom: appearance.iconColor, set: appearance.setIconColor)
                    }.disabled(!store.showIcon)
                    sizeRow("Percentage size", value: Binding(get: { Double(appearance.textSize) },
                                                              set: appearance.setTextSize), range: 11...16)
                    colorRow("Percentage colour", custom: appearance.textColor, set: appearance.setTextColor)
                    Button(store.text("Reset menu-bar appearance")) { appearance.reset() }
                        .modifier(NativeUsageButtonStyle())
                    note(store.text("Menu-bar percentages always mean remaining usage."))
                }
                Section(store.text("Touch Bar")) {
                    Toggle(store.text("Touch Bar usage display"), isOn: $store.touchBarEnabled)
                    Toggle(store.text("Automatically show while ChatGPT is foreground"), isOn: $store.automaticTouchBar)
                        .disabled(!store.touchBarEnabled || touchBar?.apiReady == false)
                    note(store.text("Shows Codex usage whenever the ChatGPT host is foreground, including ordinary chats. Internal Codex activity is not detected."))
                    if let touchBar { TouchBarStatusView(store: store, controller: touchBar) }
                }
                Section(store.text("Appearance and Language")) {
                    row(store.text("Appearance")) {
                        Picker(store.text("Appearance"), selection: Binding(get: { appAppearance.choice }, set: appAppearance.select)) {
                            ForEach(AppAppearance.allCases, id: \.self) { value in
                                Text(store.text(value.title)).tag(value)
                            }
                        }.labelsHidden()
                    }
                    row(store.text("Language")) {
                        Picker(store.text("Language"), selection: $store.language) {
                            ForEach(AppLanguage.settingsOrder, id: \.self) { language in
                                Text(language == .system ? store.text("System") : language.title).tag(language)
                            }
                        }.labelsHidden()
                    }
                }
                if let applicationIcon {
                    Section(store.text("Application Icon")) {
                        ApplicationIconSettingsView(localizer: store.localizer, controller: applicationIcon, preview: iconPreview)
                    }
                }
            }.formStyle(.grouped)
                .tabItem { Label(store.text("General"), systemImage: "gearshape") }
            AboutView(store: store)
                .tabItem { Label(store.text("About"), systemImage: "info.circle") }
        }.environment(\.locale, store.localizer.locale)
            .onAppear { login.refreshStatus() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in login.refreshStatus() }
    }
}
