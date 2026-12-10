import SwiftUI
import UIKit

// MARK: - iOS 27 Zen Frosted Liquid Glass Design System

enum AppAtmosphereTheme: String, CaseIterable, Codable, Identifiable, Sendable {
    // Light first: it is the default for new installs
    case pearlAlabaster = "pearlAlabaster"
    case obsidianAurora = "obsidianAurora"
    case midnightSapphire = "midnightSapphire"
    case celadonMist = "celadonMist"

    static let defaultTheme: AppAtmosphereTheme = .pearlAlabaster

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .obsidianAurora: return String(localized: "曜石微光")
        case .midnightSapphire: return String(localized: "深海静夜")
        case .celadonMist: return String(localized: "松烟墨玉")
        case .pearlAlabaster: return String(localized: "晨雾宣纸")
        }
    }

    var subtitle: String {
        switch self {
        case .obsidianAurora: return String(localized: "深炭黑与冷银微光")
        case .midnightSapphire: return String(localized: "午夜深蓝与雾白折射")
        case .celadonMist: return String(localized: "极暗松石与温润玉泽")
        case .pearlAlabaster: return String(localized: "柔和浅雾与通透磨砂玻璃")
        }
    }

    var isLightCanvas: Bool {
        self == .pearlAlabaster
    }

    var preferredColorScheme: ColorScheme {
        isLightCanvas ? .light : .dark
    }

    // Each dark theme owns one hue: obsidian has none (neutral graphite with silver light),
    // midnight is navy, celadon is pine-green ink. Values stay low so text keeps its contrast.
    var baseCanvasColors: [Color] {
        switch self {
        case .obsidianAurora:
            return [
                Color(red: 0.075, green: 0.075, blue: 0.080),
                Color(red: 0.045, green: 0.045, blue: 0.048),
                Color(red: 0.018, green: 0.018, blue: 0.020)
            ]
        case .midnightSapphire:
            return [
                Color(red: 0.050, green: 0.095, blue: 0.225),
                Color(red: 0.030, green: 0.058, blue: 0.150),
                Color(red: 0.014, green: 0.026, blue: 0.080)
            ]
        case .celadonMist:
            return [
                Color(red: 0.055, green: 0.140, blue: 0.120),
                Color(red: 0.032, green: 0.088, blue: 0.076),
                Color(red: 0.014, green: 0.042, blue: 0.038)
            ]
        case .pearlAlabaster:
            return [
                Color(red: 0.925, green: 0.938, blue: 0.960),
                Color(red: 0.892, green: 0.914, blue: 0.948),
                Color(red: 0.940, green: 0.946, blue: 0.962)
            ]
        }
    }

    var ambientOrbs: [Color] {
        switch self {
        case .obsidianAurora:
            return [
                Color(red: 0.86, green: 0.88, blue: 0.92).opacity(0.10),
                Color(red: 0.70, green: 0.72, blue: 0.76).opacity(0.06),
                Color(red: 0.92, green: 0.90, blue: 0.86).opacity(0.05)
            ]
        case .midnightSapphire:
            return [
                Color(red: 0.24, green: 0.46, blue: 1.00).opacity(0.26),
                Color(red: 0.46, green: 0.38, blue: 0.96).opacity(0.18),
                Color(red: 0.62, green: 0.78, blue: 1.00).opacity(0.12)
            ]
        case .celadonMist:
            return [
                Color(red: 0.26, green: 0.80, blue: 0.62).opacity(0.28),
                Color(red: 0.36, green: 0.62, blue: 0.44).opacity(0.18),
                Color(red: 0.86, green: 0.82, blue: 0.58).opacity(0.09)
            ]
        case .pearlAlabaster:
            return [
                Color(red: 0.46, green: 0.66, blue: 0.92).opacity(0.22),
                Color(red: 0.38, green: 0.78, blue: 0.72).opacity(0.18),
                Color(red: 0.90, green: 0.74, blue: 0.56).opacity(0.16)
            ]
        }
    }

    /// A faint wash of the theme's hue on glass, so cards read as part of the theme
    /// instead of the system material's neutral grey.
    var glassTint: Color? {
        switch self {
        case .obsidianAurora, .pearlAlabaster: return nil
        case .midnightSapphire: return Color(red: 0.32, green: 0.50, blue: 1.00).opacity(0.07)
        case .celadonMist: return Color(red: 0.30, green: 0.82, blue: 0.64).opacity(0.06)
        }
    }

    /// Colours for the theme's swatch in Settings: the canvas alone is too dark to tell apart.
    var swatchColors: [Color] {
        switch self {
        case .obsidianAurora:
            return [Color(red: 0.42, green: 0.43, blue: 0.46), Color(red: 0.05, green: 0.05, blue: 0.055)]
        case .midnightSapphire:
            return [Color(red: 0.26, green: 0.44, blue: 0.92), Color(red: 0.03, green: 0.06, blue: 0.16)]
        case .celadonMist:
            return [Color(red: 0.28, green: 0.70, blue: 0.56), Color(red: 0.03, green: 0.09, blue: 0.08)]
        case .pearlAlabaster:
            return [Color.white, Color(red: 0.80, green: 0.85, blue: 0.93)]
        }
    }
}

extension EnvironmentValues {
    /// The active theme, set at the root so glass surfaces can pick up its tint.
    @Entry var atmosphereTheme: AppAtmosphereTheme = .defaultTheme
}

// MARK: - Restrained Editorial Palette

enum GlassPalette {
    static let celadon = Color(red: 0.28, green: 0.76, blue: 0.68)
    static let iris = Color(red: 0.58, green: 0.62, blue: 0.92)
    static let champagne = Color(red: 0.88, green: 0.74, blue: 0.48)
    static let roseQuartz = Color(red: 0.90, green: 0.48, blue: 0.54)
    static let skyMist = Color(red: 0.50, green: 0.74, blue: 0.92)

    static func stageColor(_ stage: LearningStage) -> Color {
        switch stage {
        case .immersion: return skyMist
        case .dictation: return celadon
        case .analysis: return iris
        case .recitation: return champagne
        case .retelling: return celadon
        }
    }
}

// MARK: - Atmospheric Light Field

struct AmbientGlassBackground: View {
    let theme: AppAtmosphereTheme

    var body: some View {
        ZStack {
            LinearGradient(
                colors: theme.baseCanvasColors,
                startPoint: .top,
                endPoint: .bottom
            )

            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                let orbs = theme.ambientOrbs

                ZStack {
                    Ellipse()
                        .fill(orbs[0])
                        .frame(width: w * 1.1, height: h * 0.48)
                        .blur(radius: 90)
                        .offset(x: -w * 0.15, y: -h * 0.26)

                    Circle()
                        .fill(orbs[1])
                        .frame(width: w * 0.88, height: w * 0.88)
                        .blur(radius: 95)
                        .offset(x: w * 0.24, y: h * 0.16)

                    Circle()
                        .fill(orbs[2])
                        .frame(width: w * 0.70, height: w * 0.70)
                        .blur(radius: 85)
                        .offset(x: -w * 0.12, y: h * 0.34)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - True Translucent Frosted Liquid Glass Surface (Zero Opaque Paint Blocking Blur)

struct FrostedGlassModifier: ViewModifier {
    var cornerRadius: CGFloat = 24
    var tint: Color = .clear
    var frostIntensity: Double = 0.55
    var isInteractiveHighlight: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.atmosphereTheme) private var theme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let isLight = (colorScheme == .light)

        let topRimAlpha = isLight ? 0.68 : (0.16 + frostIntensity * 0.10)
        let bottomRimAlpha = isLight ? 0.22 : 0.05
        // Delicate translucent wash so Gaussian backdrop blur remains genuinely visible
        let washAlpha = isLight
            ? (0.06 + frostIntensity * 0.16)
            : (0.02 + frostIntensity * 0.05)

        content
            .background {
                ZStack {
                    shape.fill(frostIntensity > 0.65 ? AnyShapeStyle(.regularMaterial) : AnyShapeStyle(.ultraThinMaterial))

                    shape.fill(Color.white.opacity(washAlpha))

                    if !isLight, let themeTint = theme.glassTint {
                        shape.fill(themeTint)
                    }

                    if tint != .clear {
                        shape.fill(tint.opacity(isInteractiveHighlight ? 0.10 : 0.04))
                    }
                }
                .shadow(
                    color: Color.black.opacity(isLight ? 0.05 : 0.22),
                    radius: 18,
                    x: 0,
                    y: 8
                )
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(isInteractiveHighlight ? min(0.95, topRimAlpha * 1.25) : topRimAlpha),
                            Color.white.opacity(bottomRimAlpha)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.8
                )
            }
    }
}

extension View {
    func ios27FrostedGlass(
        cornerRadius: CGFloat = 24,
        tint: Color = .clear,
        frostIntensity: Double = 0.55,
        highlighted: Bool = false
    ) -> some View {
        modifier(
            FrostedGlassModifier(
                cornerRadius: cornerRadius,
                tint: tint,
                frostIntensity: frostIntensity,
                isInteractiveHighlight: highlighted
            )
        )
    }
}

// MARK: - Editorial Components

struct FrostedGlassCard<Content: View>: View {
    var cornerRadius: CGFloat = 24
    var padding: CGFloat = 20
    var tint: Color = .clear
    var frostIntensity: Double = 0.55
    var highlighted: Bool = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .ios27FrostedGlass(
                cornerRadius: cornerRadius,
                tint: tint,
                frostIntensity: frostIntensity,
                highlighted: highlighted
            )
    }
}

struct GlassActionButton: View {
    let title: LocalizedStringKey
    var icon: String? = nil
    var tint: Color = GlassPalette.celadon
    var prominent: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            GlassCapsuleLabel(title: title, icon: icon, prominent: prominent)
        }
        .buttonStyle(.plain)
    }
}

/// The look of `GlassActionButton`, for controls that bring their own action (`ShareLink`, `Menu`).
struct GlassCapsuleLabel: View {
    let title: LocalizedStringKey
    var icon: String? = nil
    var prominent: Bool = true
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isLight = (colorScheme == .light)

        HStack(spacing: 6) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
            }
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(
            prominent
                ? (isLight ? Color.white : Color(red: 0.04, green: 0.05, blue: 0.08))
                : Color.primary.opacity(0.90)
        )
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .background {
            if prominent {
                Capsule(style: .continuous)
                    .fill(isLight ? Color(red: 0.08, green: 0.10, blue: 0.15) : Color.white.opacity(0.92))
            } else {
                Capsule(style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                    }
            }
        }
    }
}

struct SpecularRingGauge: View {
    let progress: Double
    let accent: Color
    var size: CGFloat = 64
    var lineWidth: CGFloat = 5
    var centerTop: String
    var centerBottom: LocalizedStringKey

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.08), lineWidth: lineWidth)

            Circle()
                .trim(from: 0, to: min(1.0, max(0.02, progress)))
                .stroke(
                    accent,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(.spring(response: 0.55, dampingFraction: 0.85), value: progress)

            VStack(spacing: 1) {
                Text(verbatim: centerTop)
                    .font(.system(size: size * 0.24, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(centerBottom)
                    .font(.system(size: size * 0.14, weight: .regular))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - System Oxford Dictionary Lookup Wrapper

struct SystemDictionarySheet: UIViewControllerRepresentable {
    let term: String

    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController {
        UIReferenceLibraryViewController(term: term)
    }

    func updateUIViewController(_ uiViewController: UIReferenceLibraryViewController, context: Context) {}
}
