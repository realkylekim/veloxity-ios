import SwiftUI

/// The colored spaces filter the same meal log as the journal.
struct MealSpacesView: View {
    var entries: [MealEntry]
    var open: (MealEntry) -> Void
    var add: (MealType?) -> Void
    @State private var space: MealType?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Namespace private var selection

    private var windows: [MealWindow] { MealWindow.all.filter { space == nil || $0.type == space } }
    private var meals: [MealEntry] { entries.filter { space == nil || $0.mealType == space } }
    private var nextWindow: MealWindow? {
        let pending = windows.filter { window in !entries.contains { $0.mealType == window.type } }
        let now = Calendar.current.dateComponents([.hour, .minute], from: .now)
        let minute = (now.hour ?? 0) * 60 + (now.minute ?? 0)
        return pending.first { $0.hour * 60 + $0.minute >= minute } ?? pending.first
    }

    var body: some View {
        JournalScroll {
            VStack(alignment: .leading, spacing: 24) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: typeSize.isAccessibilitySize ? 2 : 5), spacing: 12) {
                    spaceButton(nil)
                    ForEach(MealType.allCases) { spaceButton($0) }
                }
                VStack(alignment: .leading, spacing: 9) {
                    Text(space?.displayName ?? "My day").font(JournalInk.title)
                        .contentTransition(.interpolate)
                    if !windows.isEmpty {
                        let done = windows.filter { window in entries.contains { $0.mealType == window.type } }.count
                        HStack(spacing: 4) {
                            ForEach(windows) { window in
                                Capsule().fill(entries.contains { $0.mealType == window.type } ? window.type.orbColor : OxygenColor.fieldSecondary.opacity(0.23))
                                    .frame(height: 5)
                            }
                        }
                        Text("\(done) of \(windows.count) scheduled meals logged").font(.caption)
                    }
                }
                if let next = nextWindow {
                    Button { add(next.type) } label: {
                        HStack(spacing: 14) {
                            CategoryOrb(symbol: next.type.systemImage, color: next.type.orbColor)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Next · \(next.clock)").font(.caption).foregroundStyle(.secondary)
                                Text(next.title).font(.headline)
                            }
                            Spacer()
                            Image(icon: "plus.circle.fill").font(.title).foregroundStyle(OxygenColor.accent)
                        }.padding(.vertical, 12).contentShape(Rectangle())
                    }.buttonStyle(OxygenPressStyle())
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("Schedule").font(.face(.title3,.semibold))
                    ForEach(windows) { window in
                        let logged = entries.first { $0.mealType == window.type }
                        Button {
                            if let logged { open(logged) } else { add(window.type) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(icon: logged == nil ? "circle" : "checkmark.circle.fill")
                                    .foregroundStyle(logged == nil ? OxygenColor.fieldSecondary : window.type.orbColor)
                                Text(window.title).strikethrough(logged != nil)
                                Spacer()
                                Text(window.clock).font(.footnote.monospacedDigit()).foregroundStyle(OxygenColor.fieldSecondary)
                            }
                            .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(OxygenPressStyle())
                    }
                    if !meals.isEmpty {
                        Text("Meal entries").font(.face(.title3,.semibold)).padding(.top, 10)
                    }
                    if meals.isEmpty && windows.isEmpty {
                        Button { add(space) } label: { Label("Log a meal", icon: "square.and.pencil").padding(6) }
                            .oxygenGlassButton()
                    } else {
                        ForEach(meals) { meal in
                            Button { open(meal) } label: { MealRowView(meal: meal) }.buttonStyle(OxygenPressStyle())
                        }
                    }
                }
                .id(space).transition(.opacity)
            }
            .padding(20).frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .foregroundStyle(OxygenColor.fieldInk)
        .oxygenCanvas()
        .navigationTitle("Spaces")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar { Button("Log meal", icon: "plus") { add(space) } }
        .onChange(of: space) { TouchFeedback.shared.play(.detent) }
    }

    private func spaceButton(_ type: MealType?) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.12)) { space = type }
        } label: {
            VStack(spacing: 6) {
                Image(icon: type?.systemImage ?? "square.grid.2x2")
                    .font(.face(.title3,.medium))
                    .foregroundStyle(space == type ? OxygenColor.canvas : OxygenColor.fieldInk)
                    .frame(width: 44, height: 44)
                    .background(space == type ? OxygenColor.fieldInk : OxygenColor.fieldInk.opacity(0.06), in: Circle())
                    .accessibilityHidden(true)
                Text(type?.displayName ?? "All").font(.face(.caption,.semibold)).minimumScaleFactor(0.86)
                ZStack {
                    Color.clear
                    if space == type { Capsule().fill(OxygenColor.fieldInk).matchedGeometryEffect(id: "space", in: selection) }
                }.frame(width: 14, height: 3)
            }.frame(maxWidth: .infinity)
        }
        .buttonStyle(OxygenPressStyle())
        .accessibilityAddTraits(space == type ? .isSelected : [])
    }
}
