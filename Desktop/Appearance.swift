import AppKit
import Combine
import SwiftUI

private struct DeskThemeKey: EnvironmentKey {
    static let defaultValue = DeskTheme.otter
}

private struct SystemSchemeKey: EnvironmentKey {
    static let defaultValue = ColorScheme.light
}

extension EnvironmentValues {
    var deskTheme: DeskTheme {
        get { self[DeskThemeKey.self] }
        set { self[DeskThemeKey.self] = newValue }
    }

    fileprivate var deskSystemScheme: ColorScheme {
        get { self[SystemSchemeKey.self] }
        set { self[SystemSchemeKey.self] = newValue }
    }
}

struct AppearanceSurface: ViewModifier {
    @AppStorage("appearanceTheme") private var theme: DeskTheme = .otter

    func body(content: Content) -> some View {
        content.modifier(ThemeSurface(theme: theme))
    }
}

// The settings sheet passes the same selection to both its palette and its
// theme buttons. Keep its view identity (including drafts and scroll position).
struct ThemeSurface: ViewModifier {
    let theme: DeskTheme
    @State private var systemScheme: ColorScheme?

    private static func scheme(_ appearance: NSAppearance) -> ColorScheme {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }
    private static let schemeUpdates = NSApplication.shared.publisher(for: \.effectiveAppearance)
        .map(scheme).removeDuplicates()

    func body(content: Content) -> some View {
        // After leaving a forced-light theme the window can already be dark while
        // SwiftUI's inherited scheme is still light. Track the app independently.
        let system = systemScheme ?? Self.scheme(NSApplication.shared.effectiveAppearance)
        return content.environment(\.deskTheme, theme)
            .environment(\.deskSystemScheme, system)
            .environment(\.colorScheme, theme == .classic ? system : .light)
            .preferredColorScheme(theme == .classic ? system : .light)
            .tint(theme.primary)
            .onReceive(Self.schemeUpdates) { value in
                if systemScheme != value { systemScheme = value }
            }
    }
}

extension DeskTheme {
    var icon: AppIconChoice {
        switch self {
        case .otter: .otter
        case .paleo, .ocean: .creature
        case .classic: .classic
        }
    }
}

struct ThemeMascot: View {
    @Environment(\.deskTheme) private var theme
    let fallback: String

    var body: some View {
        if (theme == .otter || theme == .paleo), let image = theme.icon.image(background: false) {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                .frame(width: 54, height: 54).accessibilityHidden(true)
        } else {
            Image(systemName: fallback).font(.system(size: 21, weight: .medium))
                .foregroundStyle(theme.accent).frame(width: 43, height: 43)
                .background(theme.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12)).accessibilityHidden(true)
        }
    }
}

enum AppIconChoice: String, CaseIterable {
    case bookOtter, otter, creature, classic

    var supportsBackground: Bool { self == .otter || self == .creature }
    var title: LocalizedStringKey {
        switch self {
        case .bookOtter: "Notebook Otter"
        case .otter: "Pixel Otter"
        case .creature: "Pixel Anomalocaris"
        case .classic: "Original Icon"
        }
    }

    // Preserve an explicit Dock choice, including choices made before themes were added.
    static func prepare(_ defaults: UserDefaults) {
        let savedTheme = defaults.string(forKey: "appearanceTheme")
        let theme = savedTheme.flatMap(DeskTheme.init(rawValue:)) ?? .otter
        if savedTheme != theme.rawValue { defaults.set(theme.rawValue, forKey: "appearanceTheme") }
        let savedIcon = defaults.string(forKey: "appearanceIcon")
        if savedIcon.flatMap(Self.init(rawValue:)) == nil {
            let preferred = savedTheme == nil && savedIcon == nil ? Self.bookOtter : theme.icon
            defaults.set(preferred.rawValue, forKey: "appearanceIcon")
        }
        if defaults.object(forKey: "iconBackgroundEnabled") as? Bool == nil {
            defaults.set(true, forKey: "iconBackgroundEnabled")
        }
        for key in ["widgetColor1", "widgetColor2"] {
            if defaults.object(forKey: key) != nil,
               defaults.string(forKey: key).flatMap(WidgetColor.init(rawValue:)) == nil {
                defaults.set(WidgetColor.theme.rawValue, forKey: key)
            }
        }
    }

    @MainActor private static var images: [String: NSImage] = [:]

    @MainActor func image(background: Bool, bundle: Bundle = .main) -> NSImage? {
        let tile = supportsBackground && background
        let key = "\(bundle.bundlePath):\(rawValue):\(tile)"
        if let cached = Self.images[key] { return cached }
        func load(_ name: String, _ ext: String) -> NSImage? {
            guard let url = bundle.url(forResource: name, withExtension: ext),
                  let image = NSImage(contentsOf: url), image.isValid,
                  image.size.width > 0, image.size.height > 0 else { return nil }
            return image
        }
        let result: NSImage?
        switch self {
        case .bookOtter:
            if let source = load("BookOtter", "png") {
                result = render(source, tile: false)
            } else {
                result = load("AppIcon", "icns")
            }
        case .classic:
            guard let source = load("ClassicIcon", "icns") else { return nil }
            result = render(source, tile: false)
        case .otter, .creature:
            let base = (self == .otter ? "Otter" : "Creature") + "TransparentIcon"
            guard let mascot = load(base + "Source", "png") ?? load(base, "icns") else { return nil }
            result = render(mascot, tile: tile)
        }
        result?.isTemplate = false
        Self.images[key] = result
        return result
    }

    // Rasterize once into cleared RGBA. The Dock and thumbnails can then downsample
    // the same antialiased edge without drawing against a window's background.
    private func render(_ source: NSImage, tile: Bool) -> NSImage? {
        guard let pixels = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: pixels) else { return nil }
        let canvas = NSRect(x: 0, y: 0, width: 512, height: 512)
        let rounded = canvas.insetBy(dx: 42, dy: 42)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: 2, y: 2)
        context.cgContext.clear(canvas)
        context.imageInterpolation = .high
        var destination = canvas
        if self == .bookOtter {
            NSBezierPath(ovalIn: canvas.insetBy(dx: 24, dy: 24)).addClip()
        } else if self == .classic || tile {
            NSBezierPath(roundedRect: rounded, xRadius: 97, yRadius: 97).addClip()
            let inset: CGFloat = self == .classic ? 0 : self == .otter ? -34 : 14
            destination = rounded.insetBy(dx: inset, dy: inset)
        }
        if self == .bookOtter || tile {
            NSColor.white.setFill()
            canvas.fill()
        }
        source.draw(in: destination, from: .zero, operation: .sourceOver, fraction: 1)
        pixels.size = canvas.size
        let image = NSImage(size: canvas.size)
        image.addRepresentation(pixels)
        return image
    }

    // Changing Finder metadata on the signed bundle can break widget registration.
    @MainActor func apply(background: Bool, bundle: Bundle = .main) -> Bool {
        guard let app = NSApp, let image = image(background: background, bundle: bundle) else { return false }
        app.applicationIconImage = image
        return true
    }

    @MainActor static func restore(_ defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        let selected = defaults.string(forKey: "appearanceIcon").flatMap(Self.init(rawValue:)) ?? .bookOtter
        let background = defaults.object(forKey: "iconBackgroundEnabled") as? Bool ?? true
        if selected.apply(background: background, bundle: bundle) { return }
        for fallback in Self.allCases where fallback != selected {
            if fallback.apply(background: background, bundle: bundle) {
                defaults.set(fallback.rawValue, forKey: "appearanceIcon")
                return
            }
        }
    }
}

struct AppearanceSettings: View {
    @Environment(\.deskSystemScheme) private var systemScheme
    @Binding var theme: DeskTheme
    @AppStorage("appearanceIcon") private var icon: AppIconChoice = .bookOtter
    @AppStorage("iconBackgroundEnabled") private var backgroundEnabled = true
    @State private var iconFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Appearance", systemImage: "paintpalette").font(.headline)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(DeskTheme.allCases) { style in themeButton(style) }
            }
            Text(theme.subtitle).font(.caption).foregroundStyle(.secondary)
            Text("Choosing a theme also selects its matching icon. You can choose another icon below.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Dock icon").font(.subheadline.weight(.medium))
            HStack(spacing: 8) {
                ForEach(AppIconChoice.allCases, id: \.self) { choice in iconButton(choice) }
            }
            if icon.supportsBackground {
                Toggle("Icon background", isOn: Binding(get: { backgroundEnabled }, set: { value in
                    chooseIcon(icon, background: value)
                }))
                Text("Turn off for a transparent mascot icon.").font(.caption).foregroundStyle(.secondary)
            }
            Text("Finder always uses the bundled icon.").font(.caption).foregroundStyle(.secondary)
            if iconFailed {
                Label("Could not apply the Dock icon.", systemImage: "exclamationmark.triangle").font(.caption)
            }
        }
    }

    private func themeButton(_ style: DeskTheme) -> some View {
        let selected = theme == style
        return Button {
            theme = style
            chooseIcon(style.icon, background: backgroundEnabled)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    preview(style.icon, size: 42)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(style.primary)
                }
                Text(style.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                HStack(spacing: 4) {
                    ForEach(0..<3) { index in
                        Rectangle().fill(index == 0 ? style.surface : index == 1 ? style.primary : style.accent)
                            .frame(width: 20, height: 8).border(.secondary.opacity(0.15))
                    }
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(style.background, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? style.primary : .secondary.opacity(0.2), lineWidth: selected ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .environment(\.colorScheme, style == .classic ? systemScheme : .light)
        .accessibilityLabel(style.title).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func chooseIcon(_ choice: AppIconChoice, background: Bool) {
        guard choice.apply(background: background) else { iconFailed = true; return }
        iconFailed = false
        icon = choice
        backgroundEnabled = background
    }

    @ViewBuilder private func preview(_ choice: AppIconChoice, size: CGFloat) -> some View {
        if let image = choice.image(background: backgroundEnabled) {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit().frame(width: size, height: size)
        } else {
            Image(systemName: "exclamationmark.triangle").frame(width: size, height: size)
        }
    }

    private func iconButton(_ choice: AppIconChoice) -> some View {
        let selected = icon == choice
        return Button { chooseIcon(choice, background: backgroundEnabled) } label: {
            VStack(spacing: 7) {
                preview(choice, size: 54)
                Text(choice.title).font(.caption).lineLimit(2, reservesSpace: true).multilineTextAlignment(.center)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.caption)
                    .foregroundStyle(selected ? theme.primary : Color.secondary)
            }
            .frame(maxWidth: .infinity).padding(8)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? theme.primary : .secondary.opacity(0.2), lineWidth: selected ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(choice.title).accessibilityAddTraits(selected ? .isSelected : [])
    }
}
