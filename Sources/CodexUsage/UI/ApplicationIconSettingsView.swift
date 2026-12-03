import SwiftUI
import IconSwitching

struct ApplicationIconSettingsView: View {
    let localizer: Localizer
    @ObservedObject var controller: ApplicationIconController
    var preview: (ApplicationIconChoice) -> NSImage? = { ApplicationIconChoice.preview($0) }
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.usageAccessibility) private var injectedAccessibility
    @FocusState private var focused: ApplicationIconChoice?

    private var increaseContrast: Bool { injectedAccessibility?.increaseContrast ?? (contrast == .increased) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 18) {
                ForEach(ApplicationIconChoice.allCases, id: \.self) { choice in
                    iconButton(choice)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(localizer.text("Application Icon"))
            .disabled(controller.applying || !controller.available)
            Text(localizer.text(controller.available
                ? "Apply restarts QuotaTile and keeps your settings."
                : "Icon switching is unavailable here. Keep QuotaTile in its original folder."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button(localizer.text(controller.applying ? "Preparing icon…" : "Apply and Restart")) { controller.apply() }
                .modifier(NativeUsageButtonStyle()).disabled(!controller.canApply)
            if let error = controller.error {
                Text(localizer.text(error)).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func iconButton(_ choice: ApplicationIconChoice) -> some View {
        let selected = controller.selected == choice
        return Button {
            controller.selected = choice
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    if let image = preview(choice) {
                        Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                    } else { Color.clear }
                }
                .frame(width: 88, height: 88).padding(7)
                .overlay {
                    RoundedRectangle(cornerRadius: 23, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: increaseContrast ? 2.5 : 1.5)
                }
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor)
                            .font(.system(size: 17, weight: .semibold))
                            .background(.background, in: Circle()).padding(2)
                    }
                }
                .overlay {
                    if focused == choice {
                        RoundedRectangle(cornerRadius: 26, style: .continuous)
                            .strokeBorder(.primary.opacity(0.65), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            .padding(-3)
                    }
                }
                .accessibilityHidden(true)
                Text(localizer.text(choice.title))
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 129)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focused, equals: choice)
        .accessibilityLabel(localizer.text(choice.title))
        .accessibilityIdentifier("application-icon-" + choice.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onMoveCommand { direction in
            guard !controller.applying, controller.available else { return }
            let next = Self.neighbor(of: choice, direction: direction)
            controller.selected = next
            focused = next
        }
    }

    // Spatial navigation stays in the 2-column grid; Tab remains native Button traversal.
    static func neighbor(of choice: ApplicationIconChoice, direction: MoveCommandDirection) -> ApplicationIconChoice {
        let choices = ApplicationIconChoice.allCases
        guard let index = choices.firstIndex(of: choice) else { return choice }
        let next: Int
        switch direction {
        case .left: next = index % 2 == 0 ? index : index - 1
        case .right: next = index % 2 == 0 ? index + 1 : index
        case .up: next = index - 2
        case .down: next = index + 2
        @unknown default: return choice
        }
        return choices.indices.contains(next) ? choices[next] : choice
    }
}
