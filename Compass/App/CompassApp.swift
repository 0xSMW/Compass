import SwiftUI
import UIKit
import CompassCore

@main
struct CompassApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .systemServices()
                .storeProblemAlert()
                .environment(model)
                .preferredColorScheme(.dark)
        }
        .backgroundTask(.appRefresh(ReminderRefresh.taskID)) {
            await ReminderRefresh.run()
        }
    }
}

/// Renders the current ScreenID. Turn-taking cross-fades in place (200 ms; cut with Reduce Motion).
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let reduced = reduceMotion || model.launch.uiTest
        ZStack {
            Color.ground.ignoresSafeArea()
            Group {
                // Data from a newer Compass: only "Update Compass" (StoreProblemAlert.swift), never onboarding.
                if StoreProblemPresentation.of(model.storeProblem) == .blockingUpdateScreen {
                    StoreUpdateRequiredView()
                } else {
                    ScreenRegistry.view(for: model.current)
                }
            }
                .id(model.current)
                .transition(.opacity)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("screen-\(model.current.rawValue)")
            #if DEBUG
            if model.launch.tapThrough { TapThroughClockControl() } // DebugHarness.swift
            if model.launch.variant?.simulatesKeyboard == true { SimulatedKeyboard() } // DebugHarness.swift
            #endif
        }
        .animation(Motion.animation(Motion.turnTaking, reduced: reduced), value: model.current)
        .voiceSession() // idle timer, background end, take-ended notice (Services/Voice/VoiceSession.swift)
        .environment(\.motionReduced, reduced)
        .environment(\.timeLocale, model.calendar.locale ?? .autoupdatingCurrent)
        .transformEnvironment(\.dynamicTypeSize) { size in
            if model.launch.forceAX5 { size = .accessibility5 }
        }
        .onAppear {
            if model.launch.uiTest { UIView.setAnimationsEnabled(false) }
        }
    }
}
