import SwiftUI
import SwiftData
import UIKit

// MARK: - Press

struct OxygenPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.72 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
            .animation(reduceMotion ? nil : JournalInk.snap, value: configuration.isPressed)
    }
}

struct JournalHeading<Title: View, Destination: View>: View {
    let icon: String
    let openLabel: String
    let shareLabel: String
    let share: () -> Void
    @ViewBuilder let title: () -> Title
    @ViewBuilder let destination: () -> Destination
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        return layout {
            title()
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    NavigationLink(destination: destination) { symbol(icon) }
                        .accessibilityLabel(openLabel)
                    Button(action: share) { symbol("square.and.arrow.up") }
                        .accessibilityLabel(shareLabel)
                }
                .buttonStyle(OxygenPressStyle())
            }
            .padding(.top, 8)
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(icon: name)
            .font(.face(size: 18, weight: .medium))
            .foregroundStyle(OxygenColor.fieldInk)
            .frame(width: 44, height: 44)
            .oxygenGlassCircle()
    }
}

// MARK: - Pills and field type

struct OxygenHeroNumber: View {
    var text: String
    var color: Color = OxygenColor.fieldInk
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 64

    var body: some View {
        Text(text)
            .font(.face(size: size, weight: .black, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.35)
    }
}

extension View {
    /// Full-bleed canvas. A max-width column must not shrink this, or iPad and
    /// iPhone Duo show the system white on both sides.
    func oxygenCanvas() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                OxygenAtmosphereBackground()
            }
    }
}

// MARK: - Meal logging shared by Today and Meals

struct MealLogHandlers {
    var takePhoto: () -> Void
    var choosePhoto: () -> Void
    var manual: () -> Void
    var openMeal: (MealEntry) -> Void

    static let noop = MealLogHandlers(
        takePhoto: {},
        choosePhoto: {},
        manual: {},
        openMeal: { _ in }
    )
}

private enum MealLogHostMode: Int, Identifiable, Equatable {
    case camera, photos
    var id: Int { rawValue }
    var panelMode: MediaPanel.Mode {
        self == .camera ? .camera : .photos
    }
}

struct MealLogHost<Content: View>: View {
    @Bindable var viewModel: CalendarViewModel
    @ViewBuilder var content: (MealLogHandlers) -> Content

    @Environment(\.modelContext) private var modelContext
    @Query private var profiles: [HealthProfile]
    @State private var activeMediaMode: MealLogHostMode?
    @State private var selectedMeal: MealEntry?
    @State private var deleteFailed = false
    @State private var photoFailed = false

    var body: some View {
        content(handlers)
            .sheet(isPresented: $viewModel.isLogging, onDismiss: viewModel.resetDraft) {
                MealLogSheet(
                    viewModel: viewModel,
                    profile: profiles.first,
                    onDismiss: { viewModel.isLogging = false }
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationContentInteraction(.scrolls)
            }
            .sheet(item: $selectedMeal) { meal in
                MealDetailView(meal: meal) {
                    do {
                        try viewModel.delete(meal, context: modelContext)
                        TouchFeedback.shared.play(.delete)
                        selectedMeal = nil
                    } catch { TouchFeedback.shared.play(.warning); deleteFailed = true }
                }
                .alert("Couldn’t delete this meal", isPresented: $deleteFailed) {
                    Button("OK", role: .cancel) {}
                } message: { Text("Your journal couldn’t be updated. Please try again.") }
                .oxygenFloatingSheet()
            }
            .background(
                ChatMediaPanelPresenter(
                    activeMode: $activeMediaMode,
                    onPick: { files in
                        guard let raw = files.first?.bytes else { return }
                        Task { @MainActor in
                            guard let photo = await VisionFoodService.shared.journalPhoto(raw) else {
                                photoFailed = true
                                return
                            }
                            guard !viewModel.isLogging else { return }
                            viewModel.beginLog(with: photo)
                            if let profile = profiles.first {
                                await viewModel.analyzePhoto(profile: profile)
                            }
                        }
                    }
                )
                .frame(width: 0, height: 0)
            )
            .alert("Couldn’t open the photo", isPresented: $photoFailed) {
                Button("OK", role: .cancel) {}
            } message: { Text("Try another image or enter the meal manually.") }
    }

    private var handlers: MealLogHandlers {
        MealLogHandlers(
            takePhoto: { TouchFeedback.shared.play(.expand); activeMediaMode = .camera },
            choosePhoto: { TouchFeedback.shared.play(.expand); activeMediaMode = .photos },
            manual: { TouchFeedback.shared.play(.expand); viewModel.beginLog(with: nil) },
            openMeal: { TouchFeedback.shared.play(.expand); selectedMeal = $0 }
        )
    }
}

struct AddMealMenu: View {
    var log: MealLogHandlers
    var title: String = "Add"

    var body: some View {
        Menu {
            Button("Take Photo", icon: "camera.fill", action: log.takePhoto)
            Button("Choose Photo", icon: "photo", action: log.choosePhoto)
            Button("Manual Entry", icon: "square.and.pencil", action: log.manual)
        } label: {
            Label(title, icon: "plus")
                .font(.face(.body,.semibold))
                .labelStyle(.titleAndIcon)
                .foregroundStyle(OxygenColor.fieldInk)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .oxygenGlass(cornerRadius: 22, interactive: true)
        }
        .accessibilityLabel("Add meal")
    }
}

// MARK: - Chat MediaPanel Presenter (Matches Chat's Transparent .overFullScreen Presentation)

private struct ChatMediaPanelPresenter: UIViewControllerRepresentable {
    @Binding var activeMode: MealLogHostMode?
    let onPick: ([DraftFile]) -> Void

    func makeUIViewController(context: Context) -> PresenterController {
        PresenterController()
    }

    func updateUIViewController(_ controller: PresenterController, context: Context) {
        guard let mode = activeMode else { return }
        DispatchQueue.main.async {
            guard activeMode == mode else { return }
            activeMode = nil
            controller.presentPanel(mode.panelMode, onPick: onPick)
        }
    }

    final class PresenterController: UIViewController {
        func presentPanel(_ mode: MediaPanel.Mode, onPick: @escaping ([DraftFile]) -> Void) {
            var host: UIViewController = self
            while let presented = host.presentedViewController { host = presented }
            let panel = MediaPanel(mode, limit: 1, back: nil, receive: onPick)
            panel.rise(over: host)
        }
    }
}
