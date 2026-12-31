import SwiftUI

// Keep the same four task levels on every scale. A day with three tasks
// retains its shade when the user switches month, subject or status.
private struct HeatColors {
    let theme: DeskTheme
    let dark: Bool

    func fill(_ level: Int, urgent: Bool = false) -> Color {
        guard level > 0 else { return Color.primary.opacity(dark ? 0.10 : 0.063) }
        if urgent {
            let red = dark ? Color(red: 1, green: 0.41, blue: 0.37) : Color(red: 0.86, green: 0.17, blue: 0.21)
            return red.opacity([0, 0.42, 0.57, 0.79, 1][level])
        }
        let base: Color
        switch theme {
        case .otter: base = Color(red: 0.01, green: 0.51, blue: 0.53)
        case .paleo: base = Color(red: 0.31, green: 0.48, blue: 0.29)
        case .ocean: base = Color(red: 0.01, green: 0.58, blue: 0.40)
        case .classic: base = dark ? Color(red: 0.49, green: 0.88, blue: 0.74) : theme.primary
        }
        return base.opacity([0, 0.24, 0.45, 0.72, 1][level])
    }

    func ink(_ cell: SemesterTimeline.Cell) -> Color {
        if cell.level == 0 { return .secondary }
        if dark { return cell.level > 2 ? .black : .white }
        if cell.level == 4 || (theme == .classic && cell.level == 3 && cell.urgent == 0) { return .white }
        return .black
    }
}

struct HeatmapLegend: View {
    let zh: Bool
    @Environment(\.deskTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let colors = HeatColors(theme: theme, dark: scheme == .dark)
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                Text(zh ? "少" : "Less")
                ForEach(0..<5) { level in
                    RoundedRectangle(cornerRadius: 3).fill(colors.fill(level)).frame(width: 12, height: 12)
                }
                Text(zh ? "多" : "More")
            }
            .help(zh ? "每天 0、1、2、3、4 项及以上" : "0, 1, 2, 3 or 4+ tasks per day")
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 3).fill(colors.fill(3, urgent: true)).frame(width: 12, height: 12)
                Text(zh ? "72 小时内或已逾期" : "Due in 72h or overdue")
            }
        }
        .font(.callout).foregroundStyle(.secondary).fixedSize()
    }
}

/// One row of the existing heatmap. No extra timeline, preview panel or
/// pointer tracking over the full semester when the calendar is collapsed.
struct PlannerWeekStrip: View {
    let timeline: SemesterTimeline
    let now: Date
    @Binding var selection: SemesterSelection
    let zh: Bool
    @Environment(\.deskTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @State private var hovered: Date?

    var body: some View {
        let today = Beijing.calendar.startOfDay(for: now)
        let week = timeline.previewWeek(around: selection.anchor ?? today)
        GeometryReader { geometry in
            let width = geometry.size.width / 7
            HStack(spacing: 0) {
                ForEach(0..<7) { column in
                    Group {
                        if let cell = timeline.cell(week: week, weekday: column) {
                            day(cell, today: today, width: width)
                        } else {
                            // Keep partial weeks Monday-aligned without adding dates
                            // outside the selected month or semester.
                            Color.clear.accessibilityHidden(true)
                        }
                    }
                    .frame(width: width)
                }
            }
        }
        .frame(height: 30)
    }

    private func day(_ cell: SemesterTimeline.Cell, today: Date, width: CGFloat) -> some View {
        let month = Beijing.calendar.component(.month, from: cell.date)
        let day = Beijing.calendar.component(.day, from: cell.date)
        let current = cell.date == today
        let selected = cell.date == selection.focus
        let colors = HeatColors(theme: theme, dark: scheme == .dark)
        let marker = RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(colors.fill(cell.level, urgent: cell.urgent > 0))
        let date = Text(verbatim: "\(month)/\(day)")
            .monospacedDigit().fontWeight(current || selected ? .bold : .medium)
            .foregroundStyle(current || selected ? theme.primary : .primary)
        let summary = zh ? "\(cell.count) 项任务，\(cell.pending) 待办，\(cell.urgent) 临期或逾期"
                         : "\(cell.count) tasks, \(cell.pending) to do, \(cell.urgent) urgent"
        let action = selected ? (zh ? "清除日期筛选" : "Clear day filter") : (zh ? "只看当天" : "Show only this day")
        return Button {
            selection.toggleDay(cell.date)
        } label: {
            Group {
                if width < 55 {
                    VStack(spacing: 3) {
                        date.font(.system(size: 11))
                        marker.frame(width: 13, height: 5)
                    }
                } else {
                    HStack(spacing: width >= 86 ? 6 : 4) {
                        marker.frame(width: 10, height: 10)
                        if width >= 86 {
                            Text(Beijing.weekday(cell.date))
                                .foregroundStyle(current || selected ? theme.primary : .secondary)
                        }
                        date
                    }
                }
            }
            .font(.callout).lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 30)
            .background {
                let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
                if selected || current || hovered == cell.date {
                    shape.fill(theme.primary.opacity(selected ? 0.15 : current ? 0.09 : 0.055))
                }
                if selected { shape.strokeBorder(theme.primary, lineWidth: 1.5) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 1)
        .onHover { inside in
            if inside { hovered = cell.date } else if hovered == cell.date { hovered = nil }
        }
        .help("\(Beijing.dayLabel(cell.date)) · \(summary)\n\(action)")
        .accessibilityLabel(Beijing.dayLabel(cell.date))
        .accessibilityValue(summary)
        .accessibilityHint(action)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct PlannerHeatmap: View {
    let timeline: SemesterTimeline
    let now: Date
    private var today: Date { Beijing.calendar.startOfDay(for: now) }
    @Binding var selection: SemesterSelection
    let zh: Bool
    @State private var hovered: Date?
    @Environment(\.deskTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    private var colors: HeatColors { HeatColors(theme: theme, dark: scheme == .dark) }
    private var weekdays: [String] {
        zh ? ["周一","周二","周三","周四","周五","周六","周日"] : ["Mon","Tue","Wed","Thu","Fri","Sat","Sun"]
    }

    var body: some View {
        GeometryReader { geo in
            let gap: CGFloat = geo.size.width < 900 ? 18 : 26
            let width = max(1, geo.size.width - min(360, max(235, geo.size.width * 0.29)) - 2 * gap - 1)
            let size = CGSize(width: width, height: geo.size.height)
            HStack(spacing: gap) {
                Group {
                    switch selection.scale {
                    case .semester: semester(size)
                    case .month: month(size)
                    case .week: week(size)
                    }
                }
                .frame(width: width, height: geo.size.height)
                .onHover { inside in if !inside { hovered = nil } }
                Divider().padding(.vertical, 4)
                HeatmapPreview(timeline: timeline, hovered: $hovered, today: today, now: now, zh: zh,
                               anchor: selection.anchor ?? today, height: geo.size.height)
            }
        }
        .onChange(of: selection) { _, _ in hovered = nil }
    }

    private func monthName(_ date: Date) -> String {
        let m = Beijing.calendar.component(.month, from: date)
        return zh ? "\(m)月" : ["Jan","Feb","Mar","Apr","May","Jun","Jul","Aug","Sep","Oct","Nov","Dec"][m - 1]
    }

    private func semester(_ size: CGSize) -> some View {
        let pitch = max(15, min((size.width - 34) / CGFloat(timeline.weeks), (size.height - 22) / 7))
        let edge = pitch - max(3, (pitch * 0.17).rounded())
        let width = pitch * CGFloat(timeline.weeks)
        return HStack(spacing: 6) {
            VStack(spacing: 0) {
                ForEach(0..<7) { row in
                    Text(row.isMultiple(of: 2) ? weekdays[row] : "")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(width: 28, height: pitch, alignment: .leading)
                }
            }.padding(.top, 22)
            if width > size.width - 33 {
                ScrollView(.horizontal) {
                    columns(pitch: pitch, edge: edge)
                }
                .defaultScrollAnchor(.trailing)
            } else {
                columns(pitch: pitch, edge: edge)
            }
        }
    }

    @ViewBuilder private func columns(pitch: CGFloat, edge: CGFloat) -> some View {
        if NSApp.isFullKeyboardAccessEnabled || NSWorkspace.shared.isVoiceOverEnabled {
            dayButtons(pitch: pitch, edge: edge)
        } else {
            // One drawing surface and one tracking region for a whole term.
            // The labels are still real buttons and use the same week origins.
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .topLeading) {
                    Color.clear
                    ForEach(0..<timeline.weeks, id: \.self) { column in
                        monthLabel(column: column).offset(x: CGFloat(column) * pitch)
                    }
                }.frame(height: 22)
                SemesterGrid(timeline: timeline, pitch: pitch, edge: edge, today: today,
                             colors: colors, selection: $selection, hovered: $hovered)
                    .frame(height: pitch * 7)
                    .accessibilityRepresentation { dayButtons(pitch: pitch, edge: edge, labels: false) }
            }.frame(width: CGFloat(timeline.weeks) * pitch)
        }
    }

    private func dayButtons(pitch: CGFloat, edge: CGFloat, labels: Bool = true) -> some View {
        LazyHStack(spacing: 0) {
            ForEach(0..<timeline.weeks, id: \.self) { column in
                VStack(spacing: 0) {
                    ForEach(0..<7) { row in
                        Group {
                            if let cell = timeline.cell(week: column, weekday: row) {
                                tile(cell, width: edge, height: edge) { EmptyView() }
                            } else {
                                Color.clear
                            }
                        }.frame(width: pitch, height: pitch)
                    }
                }
                .padding(.top, labels ? 22 : 0)
                .overlay(alignment: .topLeading) { if labels { monthLabel(column: column) } }
            }
        }
    }

    @ViewBuilder private func monthLabel(column: Int) -> some View {
        let date = column == 0 ? timeline.start : timeline.cell(week: column, weekday: 0)?.date
        if let date {
            let calendar = Beijing.calendar
            let firstMonth = calendar.isDate(date, equalTo: timeline.start, toGranularity: .month)
            let shortFirstMonth = timeline.cell(week: 1, weekday: 0).map {
                !calendar.isDate($0.date, equalTo: timeline.start, toGranularity: .month)
            } ?? false
            if firstMonth ? column == 0 && !shortFirstMonth : calendar.component(.day, from: date) <= 7 {
                Button {
                    selection.show(.month)
                    selection.anchor = date
                } label: {
                    Text(monthName(date)).font(.callout.weight(.medium)).fixedSize()
                        .padding(.leading, 2).frame(height: 17)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help(zh ? "查看这个月" : "View this month")
            }
        }
    }

    private func month(_ size: CGSize) -> some View {
        let w = size.width / 7, h = (size.height - 22) / CGFloat(timeline.weeks)
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(0..<7) { i in
                    Text(weekdays[i]).foregroundStyle(.secondary).font(.callout)
                        .frame(width: w, height: 22)
                }
            }
            ForEach(0..<timeline.weeks, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<7) { col in
                        Group {
                            if let cell = timeline.cell(week: row, weekday: col) {
                                tile(cell, width: w - 6, height: h - 5) {
                                    Text(verbatim: String(Beijing.calendar.component(.day, from: cell.date)))
                                        .font(.system(size: 13, weight: cell.count > 0 ? .semibold : .regular))
                                }
                            } else { Color.clear }
                        }.frame(width: w, height: h)
                    }
                }
            }
        }
    }

    private func week(_ size: CGSize) -> some View {
        let pitch = size.width / 7
        let side = min(82, pitch - 9, size.height - 32)
        return HStack(spacing: 0) {
            ForEach(Array(timeline.cells.enumerated()), id: \.element.id) { index, cell in
                VStack(spacing: 9) {
                    let m = Beijing.calendar.component(.month, from: cell.date)
                    let d = Beijing.calendar.component(.day, from: cell.date)
                    Text(weekdays[index] + "  \(m)/\(d)")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(today == cell.date ? theme.primary : .secondary)
                    tile(cell, width: side, height: side) {
                        VStack(spacing: 1) {
                            Text(verbatim: String(cell.count)).font(.system(size: min(26, side * 0.36), weight: .semibold))
                                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                            Text(zh ? "项任务" : cell.count == 1 ? "task" : "tasks").font(.caption)
                        }
                    }
                }.frame(width: pitch)
            }
        }
    }

    private func tile<Label: View>(_ cell: SemesterTimeline.Cell, width: CGFloat, height: CGFloat,
                                   @ViewBuilder label: () -> Label) -> some View {
        let selected = selection.focus == cell.date
        let current = today == cell.date
        let shape = RoundedRectangle(cornerRadius: min(11, max(1, height * 0.23)), style: .continuous)
        return Button {
            selection.toggleDay(cell.date)
        } label: {
            shape.fill(colors.fill(cell.level, urgent: cell.urgent > 0))
                .overlay { label().foregroundStyle(colors.ink(cell)) }
                .overlay {
                    if current || selected {
                        shape.inset(by: -1.5).stroke(theme.surface, lineWidth: 2)
                        shape.inset(by: -1.5).stroke(selected ? Color.primary : theme.primary, lineWidth: selected ? 2 : 1.5)
                    }
                }
                .frame(width: max(1, width), height: max(1, height))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(DayHover(hovered: $hovered, date: cell.date, shape: shape))
        .accessibilityLabel(Beijing.dayLabel(cell.date))
        .accessibilityValue(zh ? "\(cell.count) 项，\(cell.urgent) 项临期或逾期" : "\(cell.count) tasks, \(cell.urgent) urgent")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// Changing the preview need only redraw the hovered tiles and the summary.
private struct DayHover: ViewModifier {
    @Binding var hovered: Date?
    let date: Date
    let shape: RoundedRectangle
    @State private var inside = false

    func body(content: Content) -> some View {
        content.overlay {
            if inside { shape.strokeBorder(.primary.opacity(0.65), lineWidth: 1.5).allowsHitTesting(false) }
        }.onHover { value in
            inside = value
            if value { hovered = date }
        }
    }
}

private struct SemesterGrid: View {
    let timeline: SemesterTimeline
    let pitch, edge: CGFloat
    let today: Date
    let colors: HeatColors
    @Binding var selection: SemesterSelection
    @Binding var hovered: Date?

    var body: some View {
        let focus = selection.focus
        let hover = hovered
        let inset = (pitch - edge) / 2
        let radius = max(1, edge * 0.23)
        Canvas { context, _ in
            for (index, cell) in timeline.cells.enumerated() {
                let offset = timeline.leadingDays + index
                let rect = CGRect(x: CGFloat(offset / 7) * pitch + inset,
                                  y: CGFloat(offset % 7) * pitch + inset, width: edge, height: edge)
                let shape = Path(roundedRect: rect, cornerRadius: radius, style: .continuous)
                context.fill(shape, with: .color(colors.fill(cell.level, urgent: cell.urgent > 0)))
                if cell.date == today || cell.date == focus {
                    let border = Path(roundedRect: rect.insetBy(dx: -1.5, dy: -1.5),
                                      cornerRadius: radius + 1.5, style: .continuous)
                    context.stroke(border, with: .color(colors.theme.surface), lineWidth: 2)
                    let selected = cell.date == focus
                    context.stroke(border, with: .color(selected ? .primary : colors.theme.primary),
                                   lineWidth: selected ? 2 : 1.5)
                }
                if cell.date == hover {
                    context.stroke(shape, with: .color(.primary.opacity(0.65)), lineWidth: 1.5)
                }
            }
        }
        .overlay {
            GridPointer { point in
                let date = point.flatMap(day)
                if hovered != date { hovered = date }
            } select: { point in
                guard let date = day(at: point) else { return }
                selection.toggleDay(date)
            }
        }
    }

    private func day(at point: CGPoint) -> Date? {
        guard point.x >= 0, point.y >= 0 else { return nil }
        return timeline.cell(week: Int(point.x / pitch), weekday: Int(point.y / pitch))?.date
    }
}

/// Route mouse events once for the whole grid, using the same top-left
/// coordinate space as the canvas (also inside the horizontal scroll view).
private struct GridPointer: NSViewRepresentable {
    let hover: (CGPoint?) -> Void
    let select: (CGPoint) -> Void

    final class Surface: NSView {
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        var pointer: GridPointer?
        private var region: NSTrackingArea?
        private var down: CGPoint?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let region { removeTrackingArea(region) }
            let area = NSTrackingArea(rect: .zero, options: [.activeInActiveApp, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            region = area
        }

        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
        override func mouseMoved(with event: NSEvent) { pointer?.hover(convert(event.locationInWindow, from: nil)) }
        override func mouseExited(with event: NSEvent) { pointer?.hover(nil) }
        override func mouseDown(with event: NSEvent) { down = convert(event.locationInWindow, from: nil) }
        override func mouseUp(with event: NSEvent) {
            defer { down = nil }
            let p = convert(event.locationInWindow, from: nil)
            if let down, bounds.contains(p), hypot(p.x - down.x, p.y - down.y) < 5 { pointer?.select(p) }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Surface, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.pointer = self }
}

private struct HeatmapPreview: View {
    let timeline: SemesterTimeline
    @Binding var hovered: Date?
    let today: Date
    let now: Date
    let zh: Bool
    let anchor: Date
    let height: CGFloat
    @Environment(\.deskTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    private var preview: SemesterTimeline.Cell? {
        if let hovered, let match = timeline.cells.first(where: { $0.date == hovered }) { return match }
        return timeline.selected ?? timeline.cells.first { $0.date >= anchor && $0.count > 0 }
            ?? timeline.cells.last { $0.count > 0 } ?? timeline.cells.first { $0.date == today } ?? timeline.cells.first
    }

    var body: some View {
        if let cell = preview {
            let rows = height < 155 ? 2 : height < 195 ? 3 : 4
            let tasks = cell.entries.filter(\.pending) + cell.entries.filter { !$0.pending }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 7) {
                    Text(Beijing.shortDay(cell.date, chinese: zh)).font(.system(size: 18, weight: .semibold))
                    Text(Beijing.weekday(cell.date)).font(.callout).foregroundStyle(.secondary)
                    if cell.date == today {
                        Text("Today").font(.caption.bold()).foregroundStyle(theme.primary)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(theme.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
                    }
                }
                HStack(spacing: 7) {
                    Text(zh ? "\(cell.count) 项任务" : cell.count == 1 ? "1 task" : "\(cell.count) tasks")
                    Text("·")
                    Text(zh ? "\(cell.pending) 待办" : "\(cell.pending) to do")
                    if cell.urgent > 0 {
                        Text("·")
                        Text(zh ? "\(cell.urgent) 临期或逾期" : "\(cell.urgent) urgent")
                            .foregroundStyle(Color.plannerWarning(scheme))
                    }
                }
                .font(.callout).foregroundStyle(.secondary).padding(.top, 6)
                .lineLimit(1).minimumScaleFactor(0.85)
                if tasks.isEmpty {
                    Text(zh ? "这一天没有符合条件的任务" : "No matching tasks on this day")
                        .foregroundStyle(.secondary).font(.callout).padding(.top, 19)
                } else {
                    VStack(alignment: .leading, spacing: height > 182 ? 13 : 9) {
                        ForEach(tasks.prefix(rows)) { item in
                            let urgent = item.urgent(at: now)
                            HStack(spacing: 10) {
                                Text(item.due.map(Beijing.clock) ?? "—")
                                    .monospacedDigit().font(.callout.weight(.medium))
                                    .foregroundStyle(urgent ? Color.plannerWarning(scheme) : theme.primary)
                                    .frame(width: 40, alignment: .leading)
                                Text(verbatim: item.task.title.isEmpty ? item.task.brief : item.task.title)
                                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }.id(cell.date).padding(.top, 15)
                    if tasks.count > rows {
                        Text(zh ? "另有 \(tasks.count - rows) 项" : "+\(tasks.count - rows) more")
                            .font(.caption).foregroundStyle(.secondary).padding(.top, 7)
                    }
                }
            }
            .padding(.top, max(4, (height - 168) / 2))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}
