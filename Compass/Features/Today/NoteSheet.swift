import SwiftUI
import CompassCore

/// A note, opened from Today's notes row, Today's notes list or a past day (E2): a Compass sheet built
/// like C6's step options. The words, the recording in the design-system `Player` (paused until its play
/// button is tapped: a private note never plays aloud just because its row was tapped), then Edit note ·
/// Delete note, and Close. Editing happens in the same sheet (Save on 712, Cancel under it), so Today and
/// History share one path; the sheet rides on the keyboard while the field is focused (`CompassSheet`).
/// "Delete note" asks first, as a level of the same sheet (E4's pattern, `ConfirmSheetContent`): it removes
/// the recording too, on every device. A voice note with no words yet opens straight into "Add words".
/// Present it as an overlay; it draws its own scrim.
struct NoteDetailSheet: View {
    let note: Note
    var startsEditing: Bool = false
    /// Open on "Delete this note?" (screenshot variant).
    var startsConfirmingDelete: Bool = false
    let onSave: (String) -> Void
    let onDelete: () -> Void
    let onClose: () -> Void

    @State private var editing = false
    @State private var confirmingDelete = false
    @State private var draft = ""
    @State private var focused = false
    private var playback: VoicePlayback { .shared }

    private var audioFile: String? {
        guard let file = MemoAudio.fileName(for: note), VoiceStorage.shared.exists(file) else { return nil }
        return file
    }

    private var needsWords: Bool { NoteRules.needsWords(note) }

    /// 24 above, the words (up to 120), the player (80 + 16) when there is audio, two rows, Close.
    static func height(for note: Note) -> CGFloat {
        let hasAudio = MemoAudio.fileName(for: note).map { VoiceStorage.shared.exists($0) } ?? false
        return 24 + 120 + Space.s + (hasAudio ? ControlSize.player + Space.s : 0) + 2 * 56 + Space.s + 104
    }

    var body: some View {
        CompassSheet(height: confirmingDelete ? 312 : editing ? 392 : Self.height(for: note),
                     label: confirmingDelete ? "Delete this note?" : "Note",
                     dismissTitle: editing || confirmingDelete ? "Cancel" : "Close",
                     contentTop: confirmingDelete ? Space.l : Space.m, onDismiss: dismiss) {
            if confirmingDelete {
                ConfirmSheetContent(title: "Delete this note?", message: deleteMessage)
            } else if editing {
                editor
            } else {
                reading
            }
        } actions: {
            if confirmingDelete {
                PrimaryButton("Delete note", role: .destructive) {
                    playback.stop()
                    onDelete()
                }
            } else if editing {
                PrimaryButton("Save") {
                    focused = false
                    onSave(draft)
                }
                .disabled(!note.isSpoken && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onAppear {
            if startsEditing || (needsWords && audioFile == nil) {
                startEditing()
            } else if startsConfirmingDelete {
                confirmingDelete = true
            }
        }
        .onDisappear { playback.stop() }
    }

    @ViewBuilder
    private var reading: some View {
        ScrollView {
            CompassText(needsWords ? "Voice note. No words yet." : note.text, color: needsWords ? .ink3 : .ink)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: 120, alignment: .top)

        if let audioFile, let duration = note.duration {
            Player(duration: duration, isPlaying: playback.isPlaying(audioFile),
                   levels: playback.waveform(for: audioFile) ?? Array(FakeAudioRecorder.designLevels.prefix(20)),
                   showsRedo: false) {
                playback.toggle(audioFile)
            }
            .padding(.top, Space.s)
        }

        VStack(spacing: 0) {
            ListRow(icon: .pen, title: needsWords ? "Add words" : "Edit note", action: { startEditing() })
            ListRow(icon: .trash, title: "Delete note", action: {
                playback.stop()
                confirmingDelete = true
            })
            .accessibilityHint(note.isSpoken ? "Asks before deleting the note and its recording" : "Asks before deleting the note")
        }
        .padding(.top, Space.s)
    }

    @ViewBuilder
    private var editor: some View {
        CompassText(needsWords ? "Add words" : "Edit note", style: .heading).accessibilityAddTraits(.isHeader)
        BoxedField(prompt: needsWords ? "Add words to this voice note" : "Note", text: $draft, lines: 3...5,
                   label: needsWords ? "Words for this voice note" : "Note", focused: $focused)
            .padding(.top, Space.m)
    }

    private var deleteMessage: String {
        note.isSpoken
            ? "The note and its recording go from every device. This can’t be undone."
            : "The note goes from every device. This can’t be undone."
    }

    /// Close, or Cancel one level back: out of "Delete this note?" or editing, to the note (a note opened
    /// to add words closes).
    private func dismiss() {
        focused = false
        if confirmingDelete {
            confirmingDelete = false
            if startsConfirmingDelete { onClose() }
        } else if editing && !startsEditing {
            editing = false
        } else {
            onClose()
        }
    }

    private func startEditing() {
        playback.stop()
        draft = note.text
        editing = true
        DispatchQueue.main.async { focused = true }
    }
}

// MARK: - Note actions (Today and History)

extension AppModel {
    /// A finished note recording (C5). The note keeps the recording's id, so its audio stays at
    /// `<note id>.m4a` and plays back. Returns the saved note; nil when nothing was recorded or said.
    @discardableResult
    func saveVoiceNote(transcript: String, recording: Recording?) -> Note? {
        guard let note = NoteRules.note(transcript: transcript, recording: recording, now: now, device: SyncDevice.label) else {
            return nil
        }
        updateToday { $0.notes.append(note) }
        return note
    }

    /// Edit a note's words on any day. A typed note emptied out is removed (with nothing to delete).
    func editNote(_ id: UUID, on key: DayKey, text: String) {
        updateDay(key) { $0.editNote(id, text: text) }
    }

    /// Delete a note and its recording.
    func deleteNote(_ id: UUID, on key: DayKey) {
        guard let note = snapshot.day(key)?.notes.first(where: { $0.id == id }) else { return }
        let file = MemoAudio.fileName(for: note)
        if VoicePlayback.shared.isPlaying(file) { VoicePlayback.shared.stop() }
        updateDay(key) { $0.removeNote(id) }
        VoiceStorage.shared.delete(file)
    }
}
