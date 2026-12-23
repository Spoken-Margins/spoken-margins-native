import SessionKit
import SwiftUI

/// The Link sheet (#6059 Design, screen 4): a moving picture of an invite landing on the Library as a meeting card, one
/// line, and Link my calendar, the only control that asks iOS for the calendar. Then step two offers the reminder, for
/// when the app is closed; refused access shows the way to iOS Settings.
struct CalendarLinkSheet: View {
    @ObservedObject private var calendar = CalendarLink.shared
    @Environment(\.dismiss) private var dismiss
    @State private var step: Step = .link

    enum Step { case link, reminder }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch (step, calendar.access) {
                    case (.reminder, _): reminderStep
                    case (.link, .denied): CalendarDeniedContent()
                    case (.link, _): CalendarLinkContent { linked in if linked { step = .reminder } }
                    }
                }
                .padding(20)
            }
            .background(AppColors.bone)
            .miniPlayerKeepOut() // a sheet, which the pill never covers; the scan reads every stack root
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark").font(.body.weight(.semibold)).minimumTapTarget() }
                        .tint(AppColors.evergreen)
                        .accessibilityLabel("Close")
                }
            }
        }
        .presentationDetents([.large])
    }

    private var reminderStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            CalendarReminderPicture()
            Text("Linked. Want a nudge too?")
                .font(.system(.title2, design: .serif).weight(.bold))
                .foregroundStyle(AppColors.text)
                .padding(.top, 18)
                .accessibilityAddTraits(.isHeader)
            Text("For when Spoken Margins is closed.")
                .font(.callout)
                .foregroundStyle(AppColors.secondaryText)
                .padding(.top, 8)
            Button {
                Task {
                    await calendar.setReminders(true)
                    dismiss()
                }
            } label: {
                Text("Remind me a minute before").frame(maxWidth: .infinity, minHeight: 44)
            }
            .filledActionButton()
            .padding(.top, 20)
            .accessibilityIdentifier("calendar.reminders.on")
            Button { dismiss() } label: {
                Text("Not now").font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
            }
            .tint(AppColors.evergreen)
            .padding(.top, 8)
                .accessibilityIdentifier("calendar.reminders.notNow")
        }
    }
}

/// Step one of linking, shared by the sheet and Settings › Calendar before the link.
struct CalendarLinkContent: View {
    @ObservedObject private var calendar = CalendarLink.shared
    @State private var asking = false
    let onDone: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CalendarLinkPicture()
            Text("Start meetings with one tap")
                .font(.system(.title2, design: .serif).weight(.bold))
                .foregroundStyle(AppColors.text)
                .padding(.top, 18)
                .accessibilityAddTraits(.isHeader)
            Text("Your next meeting waits at the top of your Library, named and ready.")
                .font(.callout)
                .foregroundStyle(AppColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            Button {
                asking = true
                Task {
                    let linked = await calendar.link()
                    asking = false
                    onDone(linked)
                }
            } label: {
                Text("Link my calendar").frame(maxWidth: .infinity, minHeight: 44)
            }
            .filledActionButton()
            .disabled(asking)
            .padding(.top, 20)
            .accessibilityIdentifier("calendar.link")
            Label("Read on this phone.", systemImage: "lock.fill")
                .font(.footnote)
                .foregroundStyle(AppColors.secondaryText)
                .frame(maxWidth: .infinity)
                .padding(.top, 10)
        }
    }
}

/// Calendar access refused or turned off in iOS Settings.
struct CalendarDeniedContent: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CalendarDeniedPicture()
            Text("Calendar access is off")
                .font(.system(.title2, design: .serif).weight(.bold))
                .foregroundStyle(AppColors.text)
                .padding(.top, 18)
                .accessibilityAddTraits(.isHeader)
            Text("Turn on Full Access for Spoken Margins under Calendars.")
                .font(.callout)
                .foregroundStyle(AppColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            } label: {
                Text("Open iOS Settings").frame(maxWidth: .infinity, minHeight: 44)
            }
            .filledActionButton()
            .padding(.top, 20)
            .accessibilityIdentifier("calendar.openSettings")
        }
    }
}

/// The link picture: a small Library on soft green, an invite drops onto it and becomes the meeting card, on a 3.2 s
/// loop. Under Reduce Motion it is the finished card, still. Worked out from the clock, so no SwiftUI animation runs.
struct CalendarLinkPicture: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static let loopSeconds = 3.2
    static let height: CGFloat = 200

    var body: some View {
        Group {
            if reduceMotion {
                scene(phase: nil)
            } else {
                TimelineView(AnimationTimelineSchedule(minimumInterval: 1.0 / 30.0)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    scene(phase: t.truncatingRemainder(dividingBy: Self.loopSeconds) / Self.loopSeconds)
                }
            }
        }
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .background(AppColors.softGreen, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("A meeting invite becomes a card at the top of your Library, with Start live session.")
        .accessibilityAddTraits(.isImage)
    }

    /// `phase` 0..<1; nil is the still picture (the card shown, no invite).
    private func scene(phase: Double?) -> some View {
        // The invite falls in over the first half and fades; the card rises in from 40% and stays.
        let invite = phase.map { Self.ramp($0, 0, 0.15) * (1 - Self.ramp($0, 0.3, 0.5)) } ?? 0
        let inviteDrop = phase.map { CGFloat(Self.ramp($0, 0, 0.5)) * 70 } ?? 70
        let card = phase.map { Self.ramp($0, 0.4, 0.55) } ?? 1
        return ZStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Library").font(.system(.headline, design: .serif).weight(.bold)).foregroundStyle(AppColors.text)
                miniCard.opacity(card).offset(y: CGFloat(1 - card) * 8)
                RoundedRectangle(cornerRadius: 8).fill(AppColors.panel).frame(height: 26)
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(AppColors.bone, in: UnevenRoundedRectangle(topLeadingRadius: 16, topTrailingRadius: 16))
            .padding(.horizontal, 28)
            .padding(.top, 16)
            invitation
                .padding(.horizontal, 40)
                .offset(y: inviteDrop - 30)
                .opacity(invite)
        }
    }

    private var miniCard: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("IN 2 MIN").font(.system(size: 10, weight: .bold)).tracking(1).foregroundStyle(AppColors.listeningAccent)
            Text("Budget review, Q1").font(.system(.subheadline, design: .serif).weight(.bold)).foregroundStyle(.white)
            Label("Start live session", systemImage: "record.circle")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppColors.interjectText)
                .frame(maxWidth: .infinity, minHeight: 26)
                .background(AppColors.listeningAccent, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(10)
        .background(AppColors.listeningBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var invitation: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(AppColors.evergreen).frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text("Budget review, Q1").font(.footnote.weight(.semibold)).foregroundStyle(AppColors.text)
                Text("Invite · 2:00–2:30 PM").font(.caption2).foregroundStyle(AppColors.secondaryText)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(height: 44)
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(AppColors.border, lineWidth: 0.75) }
    }

    /// 0 before `from`, 1 after `to`, linear between.
    static func ramp(_ t: Double, _ from: Double, _ to: Double) -> Double {
        min(1, max(0, (t - from) / (to - from)))
    }
}

/// Step two's picture: the reminder as it shows on the Lock Screen.
struct CalendarReminderPicture: View {
    var body: some View {
        HStack(spacing: 10) {
            Text("M")
                .font(.system(.title3, design: .serif).weight(.bold))
                .foregroundStyle(AppColors.listeningAccent)
                .frame(width: 38, height: 38)
                .background(AppColors.listeningBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text("Budget review, Q1 at 2:00").font(.subheadline.weight(.semibold)).foregroundStyle(AppColors.text)
                Text("Tap to start a live session for it.").font(.subheadline).foregroundStyle(AppColors.text)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(AppColors.border, lineWidth: 0.75) }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, minHeight: CalendarLinkPicture.height)
        .background(AppColors.softGreen, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("A reminder a minute before a meeting: tap it to start a live session.")
        .accessibilityAddTraits(.isImage)
    }
}

/// The denied picture: a calendar page, crossed out.
struct CalendarDeniedPicture: View {
    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                Text(Date().formatted(.dateTime.month(.abbreviated)).uppercased())
                    .font(.footnote.weight(.bold)).foregroundStyle(AppColors.bone)
                    .frame(maxWidth: .infinity).padding(.vertical, 4)
                    .background(AppColors.secondaryText)
                Text(Date().formatted(.dateTime.day()))
                    .font(.system(size: 44, weight: .semibold)).foregroundStyle(AppColors.secondaryText)
                    .frame(maxHeight: .infinity)
            }
            .frame(width: 92, height: 100)
            .background(AppColors.panel)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            Rectangle().fill(AppColors.secondaryText).frame(width: 120, height: 4).rotationEffect(.degrees(-35))
        }
        .frame(maxWidth: .infinity, minHeight: CalendarLinkPicture.height)
        .background(AppColors.softGreen, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Calendar access is off.")
        .accessibilityAddTraits(.isImage)
    }
}

/// Settings › Connected Apps › Calendar (#6059 Design, screen 5): which calendars count, the reminder, and Unlink.
/// Before the link it shows the Link sheet's first step.
struct CalendarSettingsScreen: View {
    @ObservedObject private var calendar = CalendarLink.shared
    @Environment(\.openURL) private var openURL
    @State private var confirmsUnlink = false

    var body: some View {
        Group {
            if calendar.isLinked {
                linkedForm
            } else {
                ScrollView {
                    Group {
                        if calendar.access == .denied { CalendarDeniedContent() } else { CalendarLinkContent { _ in } }
                    }
                    .padding(20)
                }
                .background(AppColors.bone)
            }
        }
        .navigationTitle("Calendar")
        .task { calendar.refresh() }
        .confirmationDialog(
            "Unlink your calendar?", isPresented: $confirmsUnlink, titleVisibility: .visible
        ) {
            Button("Unlink Calendar", role: .destructive) { calendar.unlink() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Spoken Margins stops suggesting meetings and forgets which calendars you picked. Sessions you already started keep their names and notes.")
        }
    }

    private var linkedForm: some View {
        Form {
            Section {
                ForEach(calendar.calendars) { row in
                    Button { calendar.setCalendar(row.id, included: calendar.excludedCalendarIds.contains(row.id)) } label: {
                        HStack(spacing: 12) {
                            Circle()
                                .fill(row.cgColor.map { Color(cgColor: $0) } ?? AppColors.secondaryText)
                                .frame(width: 12, height: 12)
                                .accessibilityHidden(true)
                            Text(row.title).foregroundStyle(AppColors.text)
                            Spacer()
                            if !calendar.excludedCalendarIds.contains(row.id) {
                                Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(AppColors.evergreen)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(calendar.excludedCalendarIds.contains(row.id) ? [] : .isSelected)
                }
            } header: {
                Text("Suggest meetings from")
            } footer: {
                Label("Read on this phone. A meeting's name, people and notes go into its session. They leave the phone when you share that session, and the name also goes with its Margins if you send Margins to Readwise or a notes folder.", systemImage: "lock.fill")
            }
            Section {
                Toggle("Remind me a minute before", isOn: Binding(
                    get: { calendar.remindersOn },
                    set: { on in Task { await calendar.setReminders(on) } }
                ))
                .tint(AppColors.evergreen)
                .accessibilityIdentifier("settings.calendar.reminders")
                if calendar.notificationsRefused {
                    Text("Notifications are off for Spoken Margins in iOS Settings.")
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                    Button("Open iOS Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .tint(AppColors.evergreen)
                }
            }
            Section {
                Button("Unlink calendar", role: .destructive) { confirmsUnlink = true }
                    .accessibilityIdentifier("settings.calendar.unlink")
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppColors.bone)
    }
}
