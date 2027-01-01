import SwiftUI

/// Headline type of the hub: the same serif as the greeting, one step smaller.
extension Font {
    static func hubSerif(_ size: CGFloat, _ style: UIFont.TextStyle = .title3) -> Font {
        Font(TideTheme.serif(size, .regular, style))
    }
}

/// The contour spacing and phase are stable across launches and catalog
/// reordering. This is decorative artwork, separate from measured memory bars.
private struct ModelContours: View {
    let repository: String
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let variant = repository.utf8.reduce(0) { ($0 * 31 + Int($1)) % 997 }
        let phase = Double(variant % 69) / 11
        let copper = SheetKit.tint
        Canvas { context, size in
            let mid = size.height * 0.5
            let colors = Gradient(colors: [copper.opacity(0), copper.opacity(0.45),
                                           copper, scheme == .dark ? .white.opacity(0.85) : copper.opacity(0.6)])
            let tint = GraphicsContext.Shading.linearGradient(colors, startPoint: .zero,
                                                              endPoint: CGPoint(x:size.width, y:0))
            for line in 0..<28 {
                var path = Path()
                let t = Double(line) / 27
                for sample in 0...76 {
                    let x = Double(sample) / 76
                    let ridge = sin(6.0*x + phase + t*2.2) * 0.42 + cos(x*10 - t*2.1) * 0.26
                    let a = sin(x * .pi) * (0.70 + 0.30*cos(t * .pi))
                    let y = mid + mid * (a * ridge + (t - 0.5) * (0.78 + 0.28*cos(x*9 + phase)))
                    let point = CGPoint(x:size.width * x,y:y)
                    if sample == 0 { path.move(to:point) } else { path.addLine(to:point) }
                }
                context.stroke(path,with:tint,lineWidth:line.isMultiple(of:7) ? 1.15 : 0.62)
            }
        }
        .accessibilityHidden(true).allowsHitTesting(false)
    }
}

struct HubFeatureCard: View {
    let item: HubRanking.Item
    let store: HubStore
    let width: CGFloat
    let onOpenDetail: (String, Bool) -> Void
    let onOpenStudio: (LocalModel) -> Void

    var body: some View {
        let pres = HubModelPresentation.present(item)
        VStack(alignment: .leading, spacing: 0) {
            Button {
                onOpenDetail(item.repo.id, false)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing:8) {
                        HubBrandIcon(family:pres.family,size:38)
                        ModelContours(repository:item.repo.id).frame(height:76).padding(.trailing,-20)
                    }
                    .padding(.top,-14)
                    Text(pres.displayName)
                        .font(.hubSerif(width > 400 ? 30 : 25, .title2))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text(pres.purposeSummary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2, reservesSpace: true)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 150, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(pres.developer)
                    if let size = pres.downloadSizeLabel { Text(size).monospacedDigit() }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                Spacer(minLength: 8)
                if let model = item.model, item.runnable {
                    HubMorphDownloadButton(model: model, store: store) { onOpenStudio(model) }
                } else {
                    Button {
                        onOpenDetail(item.repo.id, true)
                    } label: {
                        Text(L10n.string("hub.action.view_details", table: .settings))
                            .font(.face(size: 13, weight: .medium))
                            .foregroundStyle(Color.primary)
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .hubGlassCapsule(interactive: true)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 18)
        }
        .padding(20)
        .frame(width: width)
        .background(SheetKit.plate, in:RoundedRectangle(cornerRadius:26,style:.continuous))
        .clipShape(RoundedRectangle(cornerRadius:26,style:.continuous))
    }
}

/// What a model is good at, as a list you read rather than tiles you decode.
struct HubCapabilityList: View {
    let wide: Bool
    let onOpen: (HubCapability) -> Void

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 32), count: wide ? 2 : 1)
        LazyVGrid(columns: columns, spacing: 0) {
            ForEach(HubCapability.allCases) { cap in
                Button {
                    HubHaptics.filterDetent()
                    onOpen(cap)
                } label: {
                    HStack(spacing: 14) {
                        Image(icon: cap.symbol)
                            .font(.face(size: 17, weight: .regular))
                            .frame(width: 26)
                        Text(cap.shortLabel).font(.body)
                        Spacer(minLength: 0)
                        Image(icon: "chevron.forward")
                            .font(.face(size: 12, weight: .medium))
                            .foregroundStyle(.tertiary)
                    }
                    .foregroundStyle(.primary)
                    .frame(minHeight: 50)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(Color(uiColor: TideTheme.columnLine.color)).frame(height: 0.5).padding(.leading, 40)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}
