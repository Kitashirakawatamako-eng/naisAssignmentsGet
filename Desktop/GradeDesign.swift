import SwiftUI

/// The same navigation works for semester calculations and the selected course.
struct GradeTabs<Key: Hashable>: View {
    let options: [(Key, String)]
    @Binding var selection: Key
    var compact = false
    var separatorBefore: Key?
    @Namespace private var namespace
    @Environment(\.deskTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        HStack(spacing: compact ? 16 : 23) {
            ForEach(options, id: \.0) { key, title in
                if key == separatorBefore { Divider().frame(height: 16) }
                Button {
                    selection = key
                } label: {
                    Text(title)
                        .font(.system(size: compact ? 13 : 14, weight: key == selection ? .semibold : .medium))
                        .foregroundStyle(key == selection ? theme.primary : Color.primary.opacity(0.72))
                        .frame(height: compact ? 38 : 46)
                        .contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            if key == selection {
                                Capsule().fill(theme.primary).frame(height: 3)
                                    .matchedGeometryEffect(id: "tab", in: namespace)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(key == selection ? .isSelected : [])
                .gradeHover()
            }
        }
        .fixedSize()
        .animation(reduced ? nil : .easeOut(duration: 0.18), value: selection)
    }
}

private struct GradeHover: ViewModifier {
    @Environment(\.deskTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var over = false
    func body(content: Content) -> some View {
        content.background {
            RoundedRectangle(cornerRadius: 5)
                .fill(theme.primary.opacity(over ? 0.065 : 0))
                .animation(reduced ? nil : .easeOut(duration: 0.12), value: over)
        }.onHover { over = $0 }
    }
}

extension View {
    func gradeHover() -> some View { modifier(GradeHover()) }

    func gradeSheet(width: CGFloat, height: CGFloat? = nil) -> some View {
        modifier(GradeSheet(width: width, height: height))
    }

    func gradeHeading() -> some View {
        font(.system(size: 16, weight: .semibold))
    }

    func gradeCaption() -> some View {
        font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
    }

    func gradeInset() -> some View {
        padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.033), in: RoundedRectangle(cornerRadius: 7))
    }
}

private struct GradeSheet: ViewModifier {
    let width: CGFloat
    let height: CGFloat?
    @Environment(\.deskTheme) private var theme

    func body(content: Content) -> some View {
        content
            .padding(24).frame(width: width, height: height, alignment: .topLeading)
            .background(theme.surface)
            .textFieldStyle(.roundedBorder)
            .tint(theme.primary)
    }
}

struct GradeNumber: View {
    let text: String
    var size: CGFloat = 24
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        Text(verbatim: text)
            .font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.75)
            .contentTransition(reduced ? .identity : .numericText())
            .animation(reduced ? nil : .easeOut(duration: 0.17), value: text)
    }
}

/// All bars have a zero baseline. The optional marker denotes the previous score.
struct GradeBar: View {
    let fraction: Double
    var previous: Double?
    @Environment(\.deskTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let progress = max(0, min(1, fraction))
            ZStack(alignment: .leading) {
                Rectangle().fill(theme.primary.opacity(0.13))
                Rectangle().fill(theme.primary).frame(width: width * progress)
            }
            .clipShape(Capsule())
            .overlay(alignment: .leading) {
                if let previous {
                    Rectangle().fill(.primary).frame(width: 1.5, height: geo.size.height + 4)
                        .offset(x: max(0, width - 1.5) * max(0, min(previous, 1)))
                }
            }
            .animation(reduced ? nil : .easeOut(duration: 0.18), value: progress)
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

/// A magnified scale for GPA values, with a solid dot for the estimate and a tick for the goal.
private struct GradeScaleLine: View {
    let forecast: Double
    let target: Double
    let current: Double?
    let limit: Double?
    @Environment(\.deskTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let values = [forecast, target, current, limit].compactMap { $0 }
        let bounds = gradeAxis(values, step: 0.25)
        let span = bounds.upperBound - bounds.lowerBound
        HStack(spacing: 9) {
            Text(planGPA(bounds.lowerBound))
            GeometryReader { proxy in
                let width = max(0, proxy.size.width - 12)
                let x = width * (forecast - bounds.lowerBound) / span
                let mark = width * (target - bounds.lowerBound) / span
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.primary.opacity(0.15)).frame(height: 6)
                    Capsule().fill(theme.primary).frame(width: x, height: 6)
                    Rectangle().fill(.primary).frame(width: 2, height: 18).offset(x: mark - 1)
                    Circle().fill(theme.primary).frame(width: 12, height: 12)
                        .overlay(Circle().stroke(theme.surface, lineWidth: 2)).offset(x: x - 6)
                }
                .padding(.horizontal, 6)
                .animation(reduced ? nil : .easeOut(duration: 0.19), value: x)
            }.frame(height: 18)
            Text(planGPA(bounds.upperBound))
        }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}

/// Provide context on both sides of nearly identical scores. Use the same units as the labels.
func gradeAxis(_ values: [Double], step: Double) -> ClosedRange<Double> {
    let numbers = values.filter(\.isFinite)
    guard let minValue = numbers.min(), let maxValue = numbers.max(), step > 0 else { return 0...1 }
    let low = floor(minValue / step - 0.25) * step
    let high = ceil(maxValue / step + 0.25) * step
    return (minValue >= 0 ? max(0, low) : low)...high
}

struct GradeActionStyle: ButtonStyle {
    @Environment(\.deskTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(theme.selectionText(in: scheme))
            .padding(.horizontal, 13).padding(.vertical, 7)
            .background(theme.primary, in: RoundedRectangle(cornerRadius: 7))
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.48)
    }
}

/// Compare like-for-like GPA estimates. A published school GPA is kept separate in the toolbar.
struct GradeForecast: View {
    let current: Double?
    let forecast: Double?
    let target: Double?
    let limit: Double?
    var recommended: Double?
    var solving = false
    var theoretical = false
    @Environment(\.deskTheme) private var theme
    @Environment(\.locale) private var locale
    private var zh: Bool { locale.identifier.hasPrefix("zh") }

    private func number(_ label: String, _ value: Double?, primary: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).gradeCaption()
            GradeNumber(text: value.map(planGPA) ?? "—", size: primary ? 40 : 23)
                .foregroundStyle(primary ? theme.primary : Color.primary)
        }.accessibilityElement(children: .combine)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 25) {
            number(solving ? (zh ? "方案 GPA" : "Plan GPA") : (zh ? "预计 GPA" : "Forecast GPA"), forecast, primary: true)
                .frame(minWidth: 150, alignment: .leading)
            if let target, let forecast, target > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        HStack(spacing: 6) {
                            Rectangle().frame(width: 2, height: 11).accessibilityHidden(true)
                            Text((zh ? "目标 " : "Goal ") + planGPA(target)).fontWeight(.medium)
                        }
                        Spacer()
                        let gap = target - forecast
                        if gap > 1e-10 {
                            Text((zh ? "还差 " : "Gap ") + planGPA(gap))
                                .foregroundStyle((limit ?? target) + 1e-10 < target ? Color.orange : theme.primary)
                        } else {
                            Label(zh ? "预计达标" : "On target", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(theme.primary)
                        }
                    }
                    GradeScaleLine(forecast: forecast, target: target, current: current, limit: limit)
                }
                .accessibilityElement(children: .combine)
            } else {
                Spacer(minLength: 0)
            }
            Divider().frame(height: 43)
            number(zh ? "当前估算" : "Current estimate", current)
            if let recommended {
                number(zh ? "采用建议后" : "With changes", recommended)
            }
            number(theoretical ? (zh ? "理论上限" : "Theoretical max") : (zh ? "可达上限" : "Reachable GPA"), limit)
        }
        .monospacedDigit()
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
