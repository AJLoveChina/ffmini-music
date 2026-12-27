import SwiftUI

struct SleepTimerView: View {
    @Environment(SleepTimerManager.self) private var sleepTimer
    @Environment(\.dismiss) private var dismiss

    @AppStorage(SleepTimerManager.stopAfterTrackDefaultsKey)
    private var stopAfterCurrentTrack = false

    var showsDoneButton: Bool = false

    var body: some View {
        List {
            Section {
                ForEach(SleepTimerOption.allCases) { option in
                    SleepTimerOptionRow(
                        option: option,
                        sleepTimer: sleepTimer,
                        onSelect: {
                            sleepTimer.select(option)
                        }
                    )
                }
            }

            Section {
                Toggle("Stop after current track", isOn: $stopAfterCurrentTrack)
            } footer: {
                Text("When the timer ends, playback finishes the current song before pausing.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Sleep Timer")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsDoneButton {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            sleepTimer.stopAfterCurrentTrack = stopAfterCurrentTrack
            sleepTimer.refreshRemainingTime()
        }
        .onChange(of: stopAfterCurrentTrack) { _, newValue in
            sleepTimer.stopAfterCurrentTrack = newValue
        }
    }
}

struct SleepTimerSheet: View {
    var body: some View {
        NavigationStack {
            SleepTimerView(showsDoneButton: true)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct SleepTimerOptionRow: View {
    let option: SleepTimerOption
    let sleepTimer: SleepTimerManager
    let onSelect: () -> Void

    private var isSelected: Bool {
        sleepTimer.selectedOption == option
    }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                Text(option.title)
                    .foregroundStyle(.primary)

                Spacer(minLength: 8)

                if isSelected && option != .off {
                    SleepTimerRowStatusText(sleepTimer: sleepTimer)
                }

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Isolated subview so only the active countdown label re-renders on 1-second timer ticks.
private struct SleepTimerRowStatusText: View {
    let sleepTimer: SleepTimerManager

    var body: some View {
        if sleepTimer.pendingStopAfterCurrentTrack {
            Text("End of track")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else if sleepTimer.isFadingOut {
            Text("Fading out…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else if sleepTimer.endDate != nil {
            Text(sleepTimer.formattedRemainingTime)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

/// Compact summary label for navigation rows (for example, Settings).
struct SleepTimerStatusText: View {
    let sleepTimer: SleepTimerManager

    var body: some View {
        if sleepTimer.pendingStopAfterCurrentTrack {
            Text("End of track")
                .foregroundStyle(Color.accentColor)
        } else if sleepTimer.isFadingOut {
            Text("Fading out…")
                .foregroundStyle(Color.accentColor)
        } else if sleepTimer.endDate != nil {
            Text(sleepTimer.formattedRemainingTime)
                .monospacedDigit()
                .foregroundStyle(Color.accentColor)
        } else {
            Text("Off")
                .foregroundStyle(.secondary)
        }
    }
}
