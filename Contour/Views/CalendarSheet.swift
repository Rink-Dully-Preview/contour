import SwiftData
import SwiftUI

/// The month grid behind the header's date (issue #6): a dot under every day with recorded items (stronger for
/// busier days), plain days for nothing recorded, future days disabled, and a one-tap "Today".
/// One ranged fetch per month shown (`ModelContext.items(from:to:)`), never one per cell.
struct CalendarSheet: View {
    @Bindable var ui: TimelineUIState
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var month: Date
    @State private var activity: [Date: DayActivity] = [:]
    @State private var samePick = 0
    @ScaledMetric(relativeTo: .body) private var dayFont: CGFloat = 16
    @ScaledMetric(relativeTo: .body) private var cellHeight: CGFloat = 46

    init(ui: TimelineUIState) {
        self.ui = ui
        _month = State(initialValue: CalendarActivity.monthStart(containing: ui.day, calendar: .current))
    }

    private var calendar: Calendar { Calendar.current }
    private var today: Date { calendar.startOfDay(for: Date()) }
    private var canGoForward: Bool { month < CalendarActivity.monthStart(containing: Date(), calendar: calendar) }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                header
                weekdays
                grid
            }
            .padding(.horizontal, 18)
            .padding(.top, 22)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .task(id: month) { load() }
        .sensoryFeedback(.selection, trigger: month)
        .sensoryFeedback(.selection, trigger: samePick)
        .preferredColorScheme(.dark)
    }

    // MARK: Parts

    private var header: some View {
        HStack(spacing: 6) {
            Text(month.formatted(.dateTime.month(.wide).year()))
                .font(Theme.sans(20, .semibold))
                .foregroundStyle(Theme.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.numericText())
            Spacer(minLength: 8)
            TodayPill { goToToday() }
            monthButton(symbol: "chevron.left", label: "Previous month", step: -1)
            monthButton(symbol: "chevron.right", label: "Next month", step: 1)
                .disabled(!canGoForward)
                .opacity(canGoForward ? 1 : 0.25)
        }
    }

    private func monthButton(symbol: String, label: String, step: Int) -> some View {
        Button {
            guard let next = calendar.date(byAdding: .month, value: step, to: month) else { return }
            withAnimation(Theme.spring) { month = CalendarActivity.monthStart(containing: next, calendar: calendar) }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.primary)
                .frame(width: 36, height: 36)
                .background(Circle().fill(Theme.surface))
                .frame(width: Theme.minTap, height: Theme.minTap)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .accessibilityLabel(label)
    }

    private var weekdays: some View {
        HStack(spacing: 0) {
            ForEach(Array(CalendarActivity.weekdaySymbols(calendar: calendar).enumerated()), id: \.offset) { _, symbol in
                Text(symbol)
                    .font(Theme.sans(12, .semibold))
                    .foregroundStyle(Theme.tertiary)
                    .frame(maxWidth: .infinity)
            }
        }
        .accessibilityHidden(true)
    }

    private var grid: some View {
        let weeks = CalendarActivity.monthGrid(containing: month, calendar: calendar)
        return VStack(spacing: 2) {
            ForEach(weeks.indices, id: \.self) { w in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { d in
                        if let date = weeks[w][d] {
                            dayCell(date)
                        } else {
                            Color.clear.frame(maxWidth: .infinity, minHeight: cellHeight)
                        }
                    }
                }
            }
        }
        .id(month)
        .transition(.opacity)
    }

    private func dayCell(_ date: Date) -> some View {
        let isSelected = calendar.isDate(date, inSameDayAs: ui.day)
        let isToday = calendar.isDate(date, inSameDayAs: today)
        let isFuture = date > today
        let day = activity[date]
        let strength = CalendarActivity.intensity(day)
        return Button { pick(date) } label: {
            VStack(spacing: 4) {
                Text("\(calendar.component(.day, from: date))")
                    .font(Theme.num(dayFont, isSelected || isToday ? .semibold : .regular))
                    .foregroundStyle(isFuture ? Color.white.opacity(0.2)
                                     : (day != nil || isSelected || isToday ? Theme.primary : Theme.secondary))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                // Fixed slot, so days with and without a dot line up.
                Circle()
                    .fill(Color.white)
                    .frame(width: CGFloat(3 + 3 * strength), height: CGFloat(3 + 3 * strength))
                    .opacity(strength)
                    .frame(width: 6, height: 6)
            }
            .frame(maxWidth: .infinity, minHeight: cellHeight)
            .background {
                if isSelected {
                    Circle().fill(Theme.selection).frame(width: cellHeight - 2, height: cellHeight - 2)
                } else if isToday {
                    Circle().fill(Theme.fill).frame(width: cellHeight - 2, height: cellHeight - 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .disabled(isFuture)
        .accessibilityLabel(spokenLabel(date, day, isToday: isToday))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func spokenLabel(_ date: Date, _ day: DayActivity?, isToday: Bool) -> String {
        let name = date.formatted(.dateTime.day().month(.wide))
        let count = day?.items ?? 0
        let items = count == 0 ? "nothing recorded" : count == 1 ? "1 item" : "\(count) items"
        return isToday ? "Today, \(name), \(items)" : "\(name), \(items)"
    }

    // MARK: Actions

    private func pick(_ date: Date) {
        let start = calendar.startOfDay(for: date)
        guard start <= today else { return }
        // The header plays the selection haptic when the day changes; picking the same day plays it here.
        if start == calendar.startOfDay(for: ui.day) { samePick += 1 }
        withAnimation(Theme.spring) { ui.day = start }
        dismiss()
    }

    private func goToToday() {
        if today == calendar.startOfDay(for: ui.day) { samePick += 1 }
        withAnimation(Theme.spring) { ui.day = today }
        dismiss()
    }

    /// One ranged fetch for the month on screen.
    private func load() {
        let interval = CalendarActivity.monthInterval(containing: month, calendar: calendar)
        let entries: [CalendarActivity.Entry] = model.context.items(from: interval.start, to: interval.end).map {
            (start: $0.startDate, end: $0.endDate, distance: $0.isTrip ? $0.distance : 0, isTrip: $0.isTrip)
        }
        activity = CalendarActivity.days(for: entries, calendar: calendar, within: interval)
    }
}

/// A small "Today" pill: in the calendar sheet and in the sheet header when another day is shown.
struct TodayPill: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Today")
                .font(Theme.sans(13, .semibold))
                .foregroundStyle(Theme.primary)
                .padding(.horizontal, 12)
                .frame(minHeight: 32)
                .background(Capsule().fill(Theme.surface))
                .frame(minHeight: Theme.minTap)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .accessibilityLabel("Go to today")
    }
}
