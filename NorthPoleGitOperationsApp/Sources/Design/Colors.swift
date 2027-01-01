import SwiftUI

/// Semantic colors backed by Assets.xcassets/Colors (light and dark variants).
/// Values come from design part 3. Adjust them in the asset catalog after the M2 comparison (Q4).
extension Color {
    static let outline = Color("outline")
    static let cardBackground = Color("cardBackground")
    static let cardHover = Color("cardHover")
    static let cardSelected = Color("cardSelected")
    static let textPrimary = Color("textPrimary")
    static let textSecondary = Color("textSecondary")
    static var themeAccent: Color { adaptiveAccent(Color("themeAccent")) }
    static var statusSuccess: Color { adaptiveAccent(.green) }
    static var statusWarning: Color { adaptiveAccent(.orange) }
    static var statusDanger: Color { adaptiveAccent(.red) }
    static var statusInfo: Color { adaptiveAccent(.blue) }
    static let sidePanelBackground = Color("sidePanelBackground")
    static let searchAddressBackground = Color("searchAddressBackground")
    static let headerBackground = Color("headerBackground")
    static let tabStripBackground = Color.headerBackground
    static let canvasBackground = Color("canvasBackground")

    static func adaptiveAccent(_ color: Color) -> Color {
        accentsEnabled ? color : .textSecondary
    }

    private static var accentsEnabled: Bool {
        UserDefaults.standard.object(forKey: "rbwm.accentsEnabled") as? Bool ?? true
    }
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case dark
    case light
    case system

    var id: Self { self }

    var title: String {
        switch self {
        case .dark: "Dark"
        case .light: "Light"
        case .system: "System"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .dark: .dark
        case .light: .light
        case .system: nil
        }
    }
}

private struct AppAppearanceModifier: ViewModifier {
    @AppStorage("rbwm.appearance") private var appearanceRawValue = AppAppearance.system.rawValue
    @AppStorage("rbwm.accentsEnabled") private var accentsEnabled = true

    func body(content: Content) -> some View {
        let appearance = AppAppearance(rawValue: appearanceRawValue) ?? .system
        content
            .preferredColorScheme(appearance.colorScheme)
            .tint(accentsEnabled ? Color("themeAccent") : Color.textSecondary)
    }
}

extension View {
    func rbwmAppearance() -> some View {
        modifier(AppAppearanceModifier())
    }
}

/// A bordered surface used for cards and grouped controls.
struct NorthPoleSurface: ViewModifier {
    var radius: CGFloat = 14
    var fill: Color = .cardBackground

    func body(content: Content) -> some View {
        content
            .background(fill, in: RoundedRectangle(cornerRadius: radius))
            .overlay {
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(Color.outline, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

struct NorthPoleActionStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("rbwm.accentsEnabled") private var accentsEnabled = true
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(
                prominent && accentsEnabled
                    ? (colorScheme == .dark ? Color(red: 0.06, green: 0.10, blue: 0.15) : .white)
                    : Color.textPrimary
            )
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background {
                RoundedRectangle(cornerRadius: 10)
                    .fill(prominent && accentsEnabled ? Color("themeAccent") :
                        (configuration.isPressed ? Color.cardSelected : Color.searchAddressBackground))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(prominent ? Color.clear : Color.outline, lineWidth: 1)
            }
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct NorthPoleEyebrow: View {
    let title: String

    var body: some View {
        Text(title.uppercased())
            .rbwmFont(size: 10, weight: .bold)
            .tracking(1.5)
            .foregroundStyle(Color.themeAccent)
    }
}

/// Horizontal navigation for independent windows.
struct NorthPoleInlineTabs<Item: Hashable>: View {
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String
    let icon: (Item) -> String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(items, id: \.self) { item in
                    Button {
                        selection = item
                    } label: {
                        Label(title(item), systemImage: icon(item))
                            .rbwmFont(size: 12, weight: selection == item ? .semibold : .medium)
                            .foregroundStyle(selection == item ? Color.themeAccent : Color.textSecondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(selection == item ? Color.cardSelected : Color.cardBackground,
                                        in: RoundedRectangle(cornerRadius: 9))
                            .overlay {
                                RoundedRectangle(cornerRadius: 9)
                                    .strokeBorder(selection == item ? Color.themeAccent.opacity(0.5) : Color.outline, lineWidth: 1)
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selection == item ? .isSelected : [])
                }
            }
            .padding(.vertical, 2)
        }
    }
}
