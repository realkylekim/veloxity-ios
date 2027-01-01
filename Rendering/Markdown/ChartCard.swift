import Charts
import SwiftUI
import UIKit

/// Numbers from a reply. One colour for one series, a fixed order for several, and the same numbers as a table.
final class ChartCard: UIView {
    static func height(_ plan: ChartPlan) -> CGFloat {
        let plot: CGFloat = plan.kind == .row ? CGFloat(plan.labels.count * (plan.series.count > 1 ? 14 * plan.series.count + 14 : 34)) + 26 : 210
        return plot + 28 + 12 + (plan.title.isEmpty ? 12 : 34) + (plan.series.count > 1 || plan.kind == .pie ? 30 : 0) + (plan.source.isEmpty ? 0 : 22)
    }
    @MainActor static func draw(_ plan: ChartPlan, _ size: CGSize) {
        let picture = ImageRenderer(content: ChartFace(plan: plan, still: true).frame(width: size.width, height: size.height).environment(\.colorScheme, UITraitCollection.current.userInterfaceStyle == .dark ? .dark : .light))
        picture.scale = UITraitCollection.current.displayScale
        picture.uiImage?.draw(in: CGRect(origin: .zero, size: size))
    }
    init(_ plan: ChartPlan) {
        super.init(frame: .zero)
        backgroundColor = .clear
        let face = UIHostingConfiguration { ChartFace(plan: plan, still: false) }.margins(.all, 0).makeContentView()
        face.backgroundColor = .clear
        install(face)
        face.pinEdges(to: self)
        accessibilityIdentifier = "markdown-chart"
    }
    required init?(coder: NSCoder) { fatalError() }
}

struct ChartFace: View {
    let plan: ChartPlan
    let still: Bool
    @State private var picked: String?
    @State private var asTable = false

    /// Checked for every kind of colour vision, next to each other and against both canvases.
    private static let hues = [TideTheme.Pigment("C6623F", "D9714C"), .init("2E78B7", "3F8FD0"), .init("B98300", "B98A1E"), .init("C94A86", "D2588F"), .init("7A5BC9", "8F72DE"), .init("1E9B78", "22A07D")]
    private static func hue(_ index: Int) -> Color { Color(uiColor: hues[index % hues.count].color) }
    private struct Point: Identifiable { let id: Int, label: String, name: String, value: Double, order: Int }
    private var points: [Point] {
        plan.series.enumerated().flatMap { order, set in
            set.values.enumerated().compactMap { index, value in value.map { Point(id: order * 1000 + index, label: plan.labels[index], name: name(order), value: $0, order: order) } }
        }
    }
    private func name(_ order: Int) -> String { let name = plan.series[order].name; return name.isEmpty ? "\(order + 1)" : name }
    private func words(_ value: Double) -> String {
        let number = abs(value) >= 100_000 ? value.formatted(.number.notation(.compactName).precision(.significantDigits(1...3))) : value.formatted(.number.precision(.fractionLength(0...2)))
        return ["$", "€", "£", "¥", "₩", "NT$"].contains(plan.unit) ? plan.unit + number : number + (plan.unit.count > 2 ? " " : "") + plan.unit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(plan.title).font(Font(UIFont.face(ofSize: 15, weight: .semibold))).foregroundStyle(TideTheme.ink.color.swiftUI).lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: 8)
                if !still {
                    Button { withAnimation(.easeOut(duration: 0.2)) { asTable.toggle() } } label: {
                        Image(icon: asTable ? "chart.bar" : "tablecells").font(.system(size: 14, weight: .medium)).foregroundStyle(TideTheme.secondary.color.swiftUI).frame(width: 36, height: 28).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(L10n.string(asTable ? "chat.chart.show_chart" : "chat.chart.show_table", table: .chat))
                }
            }.frame(height: 28)
            if asTable { table } else {
                if plan.series.count > 1 || plan.kind == .pie { legend.frame(height: 30) }
                plot.padding(.top, 6)
            }
            if !plan.source.isEmpty { Text(plan.source).font(Font(UIFont.face(ofSize: 12, weight: .regular))).foregroundStyle(TideTheme.secondary.color.swiftUI).lineLimit(1).frame(height: 22, alignment: .bottom) }
        }
        .padding(EdgeInsets(top: 10, leading: 16, bottom: 14, trailing: still ? 16 : 10))
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(TideTheme.ink.color.withAlphaComponent(0.045).swiftUI))
        .padding(.vertical, 6)
    }
    private var legend: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 14) {
                let names = plan.kind == .pie ? plan.labels : plan.series.indices.map(name)
                ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 3).fill(Self.hue(index)).frame(width: 10, height: 10)
                        Text(plan.kind == .pie ? name + " " + words(plan.series[0].values[index] ?? 0) : name).font(Font(UIFont.face(ofSize: 13, weight: .regular))).foregroundStyle(TideTheme.reply.color.swiftUI)
                    }
                }
            }
        }.scrollIndicators(.hidden)
    }
    private var table: some View {
        ScrollView([.vertical, .horizontal]) {
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                if plan.series.count > 1 { GridRow { Text(""); ForEach(plan.series.indices, id: \.self) { Text(name($0)).fontWeight(.medium) } } }
                ForEach(Array(plan.labels.enumerated()), id: \.offset) { index, label in
                    GridRow {
                        Text(label)
                        ForEach(plan.series.indices, id: \.self) { order in
                            Text(index < plan.series[order].values.count ? plan.series[order].values[index].map(words) ?? "–" : "–").monospacedDigit().gridColumnAlignment(.trailing)
                        }
                    }
                }
            }.font(Font(UIFont.face(ofSize: 14, weight: .regular))).foregroundStyle(TideTheme.ink.color.swiftUI).padding(.vertical, 8)
        }.scrollBounceBehavior(.basedOnSize).frame(maxHeight: .infinity)
    }
    /// Labels that would run into each other are left out evenly.
    private var ticks: [String] {
        let longest = plan.labels.map(\.count).max() ?? 1, room = max(2, 38 / max(1, longest)), step = max(1, Int(ceil(Double(plan.labels.count) / Double(room))))
        return plan.labels.enumerated().filter { $0.offset % step == 0 }.map(\.element)
    }
    @ViewBuilder private var plot: some View {
        switch plan.kind {
        case .pie:
            Chart(points) { point in
                SectorMark(angle: .value("", point.value), innerRadius: .ratio(0.62), angularInset: 1.5).cornerRadius(4)
                    .foregroundStyle(Self.hue(plan.labels.firstIndex(of: point.label) ?? 0))
                    .accessibilityLabel(point.label).accessibilityValue(words(point.value))
            }
        case .row:
            Chart(points) { point in
                BarMark(x: .value("", point.value), y: .value("", point.label), height: .fixed(plan.series.count > 1 ? 12 : 16)).cornerRadius(4)
                    .position(by: .value("", point.name)).foregroundStyle(Self.hue(point.order))
                    .annotation(position: point.value < 0 ? .leading : .trailing, spacing: 6) { Text(words(point.value)).font(Font(UIFont.face(ofSize: 12, weight: .medium))).foregroundStyle(TideTheme.reply.color.swiftUI) }
                    .accessibilityLabel(point.label).accessibilityValue(words(point.value))
            }
            .chartXAxis(.hidden)
            .chartYScale(domain: plan.labels)
            .chartYAxis { AxisMarks(preset: .aligned, position: .leading) { _ in AxisValueLabel().font(Font(UIFont.face(ofSize: 13, weight: .regular))).foregroundStyle(TideTheme.ink.color.swiftUI) } }
            .chartXScale(range: .plotDimension(endPadding: 52))
        default:
            let top = points.map(\.value).max()
            let chart = Chart {
                ForEach(points) { point in
                    switch plan.kind {
                    case .line, .area:
                        if plan.kind == .area, plan.series.count == 1 { AreaMark(x: .value("", point.label), y: .value("", point.value)).foregroundStyle(LinearGradient(colors: [Self.hue(0).opacity(0.2), Self.hue(0).opacity(0.02)], startPoint: .top, endPoint: .bottom)).interpolationMethod(.monotone) }
                        LineMark(x: .value("", point.label), y: .value("", point.value), series: .value("", point.name)).foregroundStyle(Self.hue(point.order)).lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)).interpolationMethod(.monotone)
                            .accessibilityLabel(point.label).accessibilityValue(words(point.value))
                    case .scatter: PointMark(x: .value("", point.label), y: .value("", point.value)).foregroundStyle(Self.hue(point.order)).symbolSize(70)
                    default:
                        BarMark(x: .value("", point.label), y: .value("", point.value), width: .ratio(0.62)).cornerRadius(4).position(by: .value("", point.name)).foregroundStyle(Self.hue(point.order))
                            .annotation(position: .top, spacing: 4) { if plan.series.count == 1, point.value == top, picked == nil { Text(words(point.value)).font(Font(UIFont.face(ofSize: 12, weight: .medium))).foregroundStyle(TideTheme.reply.color.swiftUI) } }
                            .accessibilityLabel(point.label).accessibilityValue(words(point.value))
                    }
                }
                if let picked, let at = plan.labels.firstIndex(of: picked) {
                    RuleMark(x: .value("", picked)).foregroundStyle(TideTheme.secondary.color.withAlphaComponent(0.5).swiftUI).lineStyle(StrokeStyle(lineWidth: 1))
                        .annotation(position: .top, spacing: 4, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(picked).foregroundStyle(TideTheme.secondary.color.swiftUI)
                                ForEach(plan.series.indices, id: \.self) { order in
                                    if at < plan.series[order].values.count, let value = plan.series[order].values[at] {
                                        HStack(spacing: 5) { if plan.series.count > 1 { Circle().fill(Self.hue(order)).frame(width: 7, height: 7) }; Text(words(value)).fontWeight(.semibold).foregroundStyle(TideTheme.ink.color.swiftUI) }
                                    }
                                }
                            }.font(Font(UIFont.face(ofSize: 12, weight: .regular))).padding(8).background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(TideTheme.button.color.swiftUI))
                        }
                }
            }
            .chartXAxis { AxisMarks(values: ticks) { _ in AxisValueLabel().font(Font(UIFont.face(ofSize: 12, weight: .regular))).foregroundStyle(TideTheme.secondary.color.swiftUI) } }
            .chartXScale(domain: plan.labels)
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(TideTheme.line.color.swiftUI)
                AxisValueLabel { if let number = value.as(Double.self) { Text(words(number)).font(Font(UIFont.face(ofSize: 12, weight: .regular))).foregroundStyle(TideTheme.secondary.color.swiftUI) } }
            } }
            if still { chart } else { chart.chartXSelection(value: $picked) }
        }
    }
}
private extension UIColor { var swiftUI: Color { Color(uiColor: self) } }
