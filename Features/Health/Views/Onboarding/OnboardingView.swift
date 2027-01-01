import Accessibility
import Foundation
import SwiftData
import SwiftUI

struct OnboardingView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.journalWidth) private var journalWidth
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query private var profiles: [HealthProfile]
    @State private var viewModel = ProfileViewModel()
    @State private var editingProfile: HealthProfile?
    @State private var scrollPosition = ScrollPosition(edge: .top)
    @Namespace private var detailsTransition

    private var feedback: String? { viewModel.errorMessage ?? viewModel.statusMessage }

    var body: some View {
        GeometryReader { viewport in
            let width = journalWidth ?? viewport.size.width
            let wide = !typeSize.isAccessibilitySize && (width >= 700 || (width >= 560 && viewport.size.height < 700))
            if wide {
                let pageWidth = min(width, 1080)
                let margin: CGFloat = pageWidth < 700 ? 20 : 36
                HStack(spacing: margin) {
                    breakfast
                        .frame(width: pageWidth * 0.40, height: min(pageWidth * 0.50, viewport.size.height * 0.92))
                        .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
                    journalColumn(coverHeight: nil)
                }
                .padding(.horizontal, margin)
                .frame(width: pageWidth)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                journalColumn(coverHeight: min(width * 0.78, 420))
                    .ignoresSafeArea(.container, edges: .top)
            }
        }
        .foregroundStyle(OxygenColor.fieldInk)
        .background(OxygenColor.canvas.ignoresSafeArea())
        .sheet(item: $editingProfile) { profile in
            let editor = ProfileEditor(profile: profile, viewModel: viewModel)
                .environment(\.journalWidth, nil)
                .presentationDragIndicator(.visible)
            if reduceMotion {
                editor
            } else {
                editor.navigationTransition(.zoom(sourceID: "details", in: detailsTransition))
            }
        }
    }

    private var breakfast: some View {
        Color.clear.overlay {
            Image("JournalBreakfast")
                .resizable()
                .scaledToFill()
        }
        .accessibilityHidden(true)
    }

    // Keep the journal accessible even when setup extends beyond a short window.
    private func journalColumn(coverHeight: CGFloat?) -> some View {
        let margin: CGFloat = coverHeight == nil ? 0 : 24
        return VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    if let coverHeight {
                        breakfast
                            .frame(height: coverHeight)
                            .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 28, bottomTrailingRadius: 28))
                    }
                    VStack(alignment: .leading, spacing: 22) {
                        introduction
                        Divider()
                        setup
                    }
                    .frame(maxWidth: 500, alignment: .leading)
                    .padding(.horizontal, margin)
                    .padding(.top, coverHeight == nil ? 8 : 26)
                    .padding(.bottom, 12)
                }
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(coverHeight == nil ? .center : .top, for: .alignment)
            .scrollPosition($scrollPosition)
            .onChange(of: feedback) { _, message in
                guard let message else { return }
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) {
                    scrollPosition.scrollTo(edge: .bottom)
                }
                AccessibilityNotification.Announcement(message).post()
            }

            openJournal
                .frame(maxWidth: 500)
                .padding(.horizontal, margin)
                .padding(.vertical, 12)
                .layoutPriority(1)
        }
        .frame(maxHeight: coverHeight == nil ? 500 : .infinity)
        .disabled(viewModel.isSyncingHealth)
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.string("health.onboarding.title", table: .health))
                .font(.face(.largeTitle, design: .serif, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text(L10n.string("health.onboarding.intro", table: .health))
                .font(.body)
                .lineSpacing(2)
                .foregroundStyle(OxygenColor.fieldSecondary)
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.string("health.onboarding.goals", table: .health))
                .font(.face(.title2, design: .serif, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 8)
            goals.padding(.bottom, 12)
            Button {
                TouchFeedback.shared.play(.expand)
                editingProfile = viewModel.ensureProfile(context: modelContext, profiles: profiles)
            } label: {
                HStack(spacing: 14) {
                    Image(icon: "pencil.line")
                        .foregroundStyle(OxygenColor.accent)
                        .frame(width: 24)
                        .accessibilityHidden(true)
                    Text(profiles.first?.dailyCalorieGoal == nil
                         ? L10n.string("health.onboarding.details", table: .health)
                         : L10n.string("Edit", table: .common))
                    Spacer(minLength: 0)
                    Image(icon: "chevron.forward")
                        .font(.face(.footnote,.semibold))
                        .foregroundStyle(OxygenColor.fieldSecondary)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .matchedTransitionSource(id: "details", in: detailsTransition)
            if HealthKitService.shared.isAvailable {
                Divider().padding(.leading, 38)
                importHealth
            }
            if let message = feedback {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(viewModel.errorMessage == nil ? OxygenColor.accent : OxygenColor.warm)
                    .padding(.top, 8)
            }
        }
        .font(.face(.body,.medium))
        .multilineTextAlignment(.leading)
        .buttonStyle(OxygenPressStyle())
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: feedback)
    }

    @ViewBuilder private var goals: some View {
        if let calories = profiles.first?.dailyCalorieGoal, let protein = profiles.first?.proteinGoalGrams {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
            layout {
                goal(healthText("energy"), Measurement(value: calories, unit: UnitEnergy.kilocalories))
                goal(healthText("protein"), Measurement(value: protein, unit: UnitMass.grams))
                goal(healthText("water"), Measurement(value: Double(DietLibrary.shared.waterGoalMilliliters), unit: UnitVolume.milliliters))
            }
        } else {
            Text(L10n.string("health.onboarding.hint", table: .health))
                .font(.subheadline)
                .lineSpacing(2)
                .foregroundStyle(OxygenColor.fieldSecondary)
        }
    }

    private func goal<UnitType: Dimension>(_ label: String, _ amount: Measurement<UnitType>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.footnote).foregroundStyle(OxygenColor.fieldSecondary)
            Text(amount.formatted(.measurement(width: .abbreviated, usage: .asProvided)))
                .font(.headline.monospacedDigit())
                .foregroundStyle(OxygenColor.accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var importHealth: some View {
        Button {
            TouchFeedback.shared.play(.expand)
            let profile = viewModel.ensureProfile(context: modelContext, profiles: profiles)
            Task { await viewModel.requestHealthAccess(for: profile) }
        } label: {
            HStack(spacing: 14) {
                Image(icon: "heart.fill")
                    .foregroundStyle(OxygenColor.fruit)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.string("health.onboarding.import", table: .health))
                    Text(L10n.string("health.onboarding.privacy", table: .health))
                        .font(.footnote)
                        .foregroundStyle(OxygenColor.fieldSecondary)
                }
                Spacer(minLength: 0)
                if viewModel.isSyncingHealth {
                    ProgressView()
                } else {
                    Image(icon: "arrow.down")
                        .font(.face(.subheadline,.semibold))
                        .foregroundStyle(OxygenColor.fieldSecondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
    }

    private var openJournal: some View {
        Button {
            let profile = viewModel.ensureProfile(context: modelContext, profiles: profiles)
            viewModel.completeOnboarding(profile, context: modelContext)
            TouchFeedback.shared.play(profile.hasCompletedOnboarding ? .success : .warning)
        } label: {
            HStack(spacing: 10) {
                Text(L10n.string("health.onboarding.open", table: .health))
                Image(icon: "arrow.forward").accessibilityHidden(true)
            }
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 32)
        }
        .controlSize(.large)
        .oxygenGlassButton(prominent: true)
    }
}
