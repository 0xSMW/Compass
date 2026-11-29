import SwiftUI
import CompassCore

/// What the user sees when the saved data couldn't be read at launch (item 19). The file was copied aside
/// before anything else happened (`JSONFileStore.loadRecovering`), so nothing is lost.
/// CompassCore `StoreProblemPresentation` decides how:
/// - unreadable file: this alert, once per launch; Compass then starts empty and iCloud brings data back;
/// - data from a newer Compass: `StoreUpdateRequiredView` instead of every screen (`RootView`), with no way
///   into onboarding or Today while saving is blocked.
struct StoreProblemAlert: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        let problem = model.storeProblem
        content.alert(
            Self.title(problem),
            isPresented: Binding(get: { StoreProblemPresentation.of(model.storeProblem) == .alertOnce }, set: { shown in
                // Only the unreadable-file message goes away; a newer store keeps blocking (and showing).
                if !shown, StoreProblemPresentation.of(model.storeProblem) == .alertOnce { model.storeProblem = nil }
            }),
            actions: { Button("OK", role: .cancel) {} },
            message: { Text(Self.message(problem)) }
        )
    }

    static func title(_ problem: StoreProblem?) -> String {
        switch problem?.kind {
        case .newerSchema?: return "Update Compass"
        default: return "Compass couldn’t read its data"
        }
    }

    @MainActor
    static func message(_ problem: StoreProblem?) -> String {
        switch problem?.kind {
        case .newerSchema?:
            return "Your data was saved by a newer version of Compass. Update Compass to open it. Nothing has been changed or deleted."
        default:
            return "A copy of the file was kept on this \(SyncDevice.model). If you use iCloud, your history comes back as it syncs."
        }
    }
}

extension View {
    /// Shows `StoreProblemAlert` when the store couldn't be read at launch.
    func storeProblemAlert() -> some View { modifier(StoreProblemAlert()) }
}

/// The store was written by a newer Compass: the only screen this version shows. Saving is blocked so the
/// newer file is never overwritten; onboarding, Today and sync stay closed, because nothing made there
/// could be kept. The file and its quarantined copy stay as they are for the updated app.
/// No board draws it; it takes the title slot and type of R3 ("No history found.").
struct StoreUpdateRequiredView: View {
    var body: some View {
        FlowScreen {
            VStack(alignment: .leading, spacing: 0) {
                CompassText(StoreProblemAlert.title(StoreProblem(kind: .newerSchema(0), quarantinedCopy: nil)), style: .title)
                    .accessibilityAddTraits(.isHeader)
                CompassText("Your data was saved by a newer version of Compass. Update Compass from the App Store to open it.",
                            color: .ink2)
                    .padding(.top, Space.s)
                CompassText("Nothing has been changed or deleted, and a copy is kept on this \(SyncDevice.model).",
                            color: .ink2)
                    .padding(.top, Space.s)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("store-update-required")
            .scrollingRegion(.custom(top: 128, bottom: 728))
        }
    }
}
