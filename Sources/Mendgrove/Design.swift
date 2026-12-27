import SwiftUI
import MendgroveCore

extension Color {
    init(hex: Int) {
        self.init(.sRGB, red: Double((hex >> 16) & 255)/255, green: Double((hex >> 8) & 255)/255, blue: Double(hex & 255)/255, opacity: 1)
    }
    static func pair(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let x = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((x >> 16) & 255)/255, green: CGFloat((x >> 8) & 255)/255, blue: CGFloat(x & 255)/255, alpha: 1)
        })
    }
}

enum Palette {
    static let canvas = Color.pair(0xf5f7f9, 0x151719)
    static let panel = Color.pair(0xffffff, 0x242629)
    static let recessed = Color.pair(0xf1f4f6, 0x303338)
    static let ink = Color.pair(0x172231, 0xf4f6fa)
    static let text = Color.pair(0x53606f, 0xb5bfcd)
    static let mint = Color.pair(0x007869, 0x53d6c1)
    static let green = Color.pair(0x197747, 0x61d69c)
    static let blue = Color.pair(0x1768c5, 0x68b4ff)
    static let indigo = Color.pair(0x4d55c7, 0x909aff)
    static let violet = Color.pair(0x7943ba, 0xba94ff)
    static let coral = Color.pair(0xc93354, 0xff7b90)
    static let orange = Color.pair(0xa5510d, 0xffaa55)
    static let line = Color.primary.opacity(0.085)
    static let colors: [Color] = [mint, coral, blue, orange, violet, indigo, green]
    static let action = Color(hex: 0x00796e)
    static let radius: CGFloat = 18
}

extension Kind {
    var tint: Color {
        switch self {
        case .measurement, .symptom, .appointment: Palette.coral
        case .medication, .procedure, .familyHistory: Palette.violet
        case .allergy, .reminder, .expense: Palette.orange
        case .document, .insurance, .vision, .device: Palette.blue
        case .provider, .note: Palette.indigo
        default: Palette.mint
        }
    }
}
extension Person { var tint: Color { Palette.colors[abs(color % Palette.colors.count)] } }

extension RangeStatus {
    var tint: Color {
        switch self {
        case .above, .below: Palette.orange
        case .inside: Palette.green
        default: Palette.text
        }
    }
}

struct MetricStyle {
    let icon: String
    let color: Color
    init(_ title: String) {
        let name = title.lowercased()
        if name.contains("duration") || name.contains("elapsed") || name.contains("exercise time") {
            icon = "timer"; color = Palette.blue
        } else if name.contains("energy") || name.contains("calories") {
            icon = "flame.fill"; color = Palette.orange
        } else if name.contains("ascent") || name.contains("floors climbed") {
            icon = "mountain.2.fill"; color = Palette.green
        } else if name.contains("respirat") || name.contains("breath") || name.contains("oxygen") {
            icon = "lungs.fill"; color = Palette.blue
        } else if name.contains("hrv") || name.contains("variability") {
            icon = "waveform.path.ecg"; color = Palette.indigo
        } else if name.contains("stress") || name.contains("readiness") {
            icon = "leaf.fill"; color = Palette.mint
        } else if name.contains("power") {
            icon = "bolt.fill"; color = Palette.orange
        } else if name.contains("heart") || name.contains("pulse") || name.contains("cardiac") {
            icon = "heart.fill"; color = Palette.coral
        } else if name.contains("sleep") || name.contains("night") {
            icon = "moon.stars.fill"; color = Palette.indigo
        } else if name.contains("weight") || name.contains("body mass") {
            icon = "scalemass.fill"; color = Palette.mint
        } else if name.contains("height") || name.contains("length") {
            icon = "ruler.fill"; color = Palette.violet
        } else if name.contains("pressure") {
            icon = "waveform.path.ecg"; color = Palette.coral
        } else if name.contains("step") || name.contains("walk") || name.contains("distance") {
            icon = "figure.walk"; color = Palette.green
        } else if name.contains("glucose") || name.contains("a1c") {
            icon = "drop.fill"; color = Palette.blue
        } else if name.contains("temp") {
            icon = "thermometer.medium"; color = Palette.orange
        } else {
            icon = "testtube.2"; color = Palette.colors[title.utf8.reduce(0) { ($0 + Int($1)) % Palette.colors.count }]
        }
    }
}

extension Date {
    var compactDate: String {
        if Calendar.current.isDateInToday(self) { return "Today" }
        if Calendar.current.isDateInYesterday(self) { return "Yesterday" }
        if Calendar.current.isDateInTomorrow(self) { return "Tomorrow" }
        let sameYear = Calendar.current.isDate(self, equalTo: .now, toGranularity: .year)
        return sameYear ? formatted(.dateTime.month(.abbreviated).day()) : formatted(.dateTime.month(.abbreviated).day().year())
    }
    var fullDay: String { formatted(.dateTime.month(.abbreviated).day().year()) }
    var shortTime: String { formatted(date: .omitted, time: .shortened) }
}

extension Font {
    static func rounded(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

struct LeafMark: Shape {
    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.midX + (x - 0.5) * side, y: rect.midY + (y - 0.5) * side) }
        var p = Path()
        p.move(to: point(0.5, 0.94))
        p.addCurve(to: point(0.04, 0.39), control1: point(0.38, 0.79), control2: point(0.04, 0.74))
        p.addCurve(to: point(0.49, 0.17), control1: point(0.04, 0.13), control2: point(0.28, 0.06))
        p.addCurve(to: point(0.93, 0.03), control1: point(0.65, 0.06), control2: point(0.83, 0.08))
        p.addCurve(to: point(0.62, 0.81), control1: point(1.02, 0.52), control2: point(0.85, 0.67))
        p.addCurve(to: point(0.79, 0.24), control1: point(0.59, 0.59), control2: point(0.65, 0.4))
        p.addCurve(to: point(0.5, 0.58), control1: point(0.68, 0.31), control2: point(0.58, 0.43))
        p.addCurve(to: point(0.2, 0.34), control1: point(0.44, 0.46), control2: point(0.3, 0.36))
        p.addCurve(to: point(0.5, 0.94), control1: point(0.43, 0.53), control2: point(0.49, 0.67))
        p.closeSubpath()
        return p
    }
}
struct MendgroveLogo: View {
    var side: CGFloat = 30
    var body: some View {
        LeafMark().fill(.linearGradient(colors: [Color(hex: 0x6ace8b), Palette.mint, Color(hex: 0x007480)], startPoint: .topTrailing, endPoint: .bottomLeading))
            .frame(width: side, height: side).accessibilityHidden(true)
    }
}

struct Avatar: View {
    let person: Person
    var size: CGFloat = 36
    var body: some View {
        ZStack {
            if let data = person.photo, let photo = NSImage(data: data) {
                Image(nsImage: photo).resizable().scaledToFill()
            } else {
                Circle().fill(person.tint)
                    .overlay(Circle().fill(.linearGradient(colors: [.clear, Color.pair(0x000000,0xffffff).opacity(0.2)], startPoint: .topLeading, endPoint: .bottomTrailing)))
                Text(person.initials).font(.rounded(size * 0.372, .bold)).foregroundStyle(Color.pair(0xffffff,0x111923))
                    .lineLimit(1).minimumScaleFactor(0.65).padding(.horizontal, size * 0.1)
            }
        }.frame(width: size, height: size).clipShape(Circle())
            .overlay(Circle().strokeBorder(.black.opacity(0.045), lineWidth: 0.7)).accessibilityHidden(true)
    }
}

struct SymbolTile: View {
    let name: String
    let tint: Color
    var size: CGFloat = 36
    var body: some View {
        Image(systemName: name).symbolRenderingMode(.hierarchical)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(tint).frame(width: size, height: size)
            .background(tint.opacity(0.105), in: RoundedRectangle(cornerRadius: size * 0.30, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct Badge: View {
    let text: String
    var tint: Color = Palette.text
    var symbol: String?
    init(_ text: String, tint: Color = Palette.text, symbol: String? = nil) {
        self.text = text; self.tint = tint; self.symbol = symbol
    }
    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .bold)) }
            Text(text).lineLimit(1)
        }.font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
            .padding(.horizontal, 9).padding(.vertical, 4).background(tint.opacity(0.1), in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
    }
}

struct Surface: ViewModifier {
    var padding: CGFloat
    var radius: CGFloat
    func body(content: Content) -> some View {
        content.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.panel, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.primary.opacity(0.065), lineWidth: 0.8))
            .shadow(color: .black.opacity(0.027), radius: 5, y: 2)
    }
}
extension View {
    func surface(_ padding: CGFloat = 20, radius: CGFloat = Palette.radius) -> some View { modifier(Surface(padding: padding, radius: radius)) }
    func fieldStyle() -> some View { textFieldStyle(.roundedBorder).controlSize(.large) }
    func smallLabel() -> some View { font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.text) }
    func wrapText() -> some View { fixedSize(horizontal: false, vertical: true) }
    func clickable() -> some View { buttonStyle(QuietButton()) }
}

struct QuietButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        BodyView(content: configuration.label, pressed: configuration.isPressed)
    }
    struct BodyView<Content: View>: View {
        let content: Content
        let pressed: Bool
        @State var hover = false
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            content.contentShape(Rectangle())
                .background(Color.primary.opacity(enabled && pressed ? 0.095 : enabled && hover ? 0.055 : 0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .onHover { hover = $0 }
        }
    }
}
struct ActionButtonStyle: ButtonStyle {
    var filled = true
    var compact = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .semibold))
            .padding(.horizontal, compact ? 12 : 16).frame(minHeight: compact ? 29 : 35)
            .foregroundStyle(filled ? .white : Palette.ink)
            .background(filled ? Palette.action : Color.primary.opacity(0.064), in: Capsule())
            .modifier(CapsuleFeedback(filled:filled,enabled:enabled))
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.76 : 1)
            .contentShape(Capsule())
    }
}

private struct CapsuleFeedback:ViewModifier {
    let filled:Bool
    let enabled:Bool
    @State private var hovering = false
    func body(content:Content) -> some View {
        content.overlay {
            if enabled && hovering {
                Capsule().fill(filled ? Color.white.opacity(0.095) : Palette.mint.opacity(0.07))
                    .overlay(Capsule().strokeBorder(filled ? Color.white.opacity(0.16) : Palette.mint.opacity(0.24)))
                    .allowsHitTesting(false)
            }
        }.onHover { hovering = $0 }
    }
}

struct TextAction: View {
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false
    var label: String
    var symbol: String? = nil
    let action: () -> Void
    init(_ label: String, symbol: String? = nil, action: @escaping () -> Void) {
        self.label = label; self.symbol = symbol; self.action = action
    }
    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(label).underline(hovering && enabled)
                if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .bold)) }
            }.font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.mint)
        }.buttonStyle(.plain).onHover { hovering = $0 }
    }
}

struct GroupTitle<Trailing: View>: View {
    var title: String
    @ViewBuilder var trailing: Trailing
    init(_ title: String, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title; self.trailing = trailing()
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).font(.rounded(18, .bold)).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            trailing
        }
    }
}

struct ScreenHeading<Actions: View>: View {
    var title: String
    var subtitle: String
    @ViewBuilder var actions: Actions
    init(_ title: String, _ subtitle: String, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.title = title; self.subtitle = subtitle; self.actions = actions()
    }
    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.rounded(30, .bold)).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.system(size: 13.5)).foregroundStyle(Palette.text).wrapText()
            }
            Spacer(minLength: 4)
            actions
        }.padding(.bottom, 2)
    }
}

struct PageFrame<Content: View>: View {
    let content: Content
    var spacing: CGFloat
    init(spacing: CGFloat = 22, @ViewBuilder content: () -> Content) { self.content = content(); self.spacing = spacing }
    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(alignment: .leading, spacing: spacing) { content }
                    .frame(maxWidth: 1250, alignment: .leading)
                    .padding(.horizontal, geo.size.width >= 950 ? 32 : 23)
                    .padding(.top, 18).padding(.bottom, 38).frame(maxWidth: .infinity)
            }
        }
    }
}

struct EmptyMessage<Actions: View>: View {
    let symbol: String
    let title: String
    let description: String
    var actions: Actions
    init(_ symbol: String, _ title: String, _ description: String, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.symbol = symbol; self.title = title; self.description = description; self.actions = actions()
    }
    var body: some View {
        VStack(spacing: 10) {
            SymbolTile(name: symbol, tint: Palette.mint, size: 50).padding(.bottom, 4)
            Text(title).font(.rounded(17, .semibold)).foregroundStyle(Palette.ink).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
            Text(description).font(.system(size: 13)).foregroundStyle(Palette.text).multilineTextAlignment(.center).wrapText().frame(maxWidth: 415)
            if Actions.self != EmptyView.self {
                ViewThatFits(in:.horizontal) {
                    HStack(spacing: 8) { actions }.fixedSize(horizontal:true,vertical:false)
                    VStack(spacing: 8) { actions }
                }.padding(.top, 4)
            }
        }.frame(maxWidth: .infinity).padding(20)
    }
}

struct SearchBox: View {
    let label: String
    @Binding var query: String
    @FocusState private var focus: Bool
    var autoFocus = false
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(label, text: $query).textFieldStyle(.plain).focused($focus)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain).controlHelp("Clear search")
            }
        }.padding(.horizontal, 11).frame(height: 33)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(focus ? Palette.mint : .clear, lineWidth: 1.8))
            .onAppear { if autoFocus { focus = true } }
    }
}

struct PanelHeader: View {
    @Environment(\.cancelEditor) private var cancelEditor
    @Environment(Session.self) private var app
    let title: String
    var context: String? = nil
    var person: Person? = nil
    var body: some View {
        HStack(spacing: 12) {
            if let person { Avatar(person: person, size: 40) }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.rounded(21, .bold)).foregroundStyle(Palette.ink).lineLimit(2).accessibilityAddTraits(.isHeader)
                if let context { Text(context).font(.system(size: 12.5)).foregroundStyle(Palette.text).lineLimit(2) }
            }
            Spacer()
            if app.isSample && person != nil { Badge("Sample", tint: Palette.orange) }
            Button { if let cancelEditor { cancelEditor() } else { app.back() } } label: {
                Image(systemName: app.panels.count > 1 ? "chevron.left" : "xmark").font(.system(size: 12, weight: .semibold)).frame(width: 27, height: 27)
                    .background(.quaternary, in: Circle())
            }.buttonStyle(.plain).help(app.panels.count > 1 ? "Back" : "Close").accessibilityLabel(app.panels.count > 1 ? "Back" : "Close")
        }.padding(.horizontal, 23).padding(.vertical, 18)
        Divider()
    }
}

struct PanelFooter<Content: View>: View {
    @Environment(\.cancelEditor) private var cancelEditor
    @Environment(Session.self) private var app
    let content: Content
    var cancel: String
    init(cancel: String = "Cancel", @ViewBuilder content: () -> Content) { self.cancel = cancel; self.content = content() }
    var body: some View {
        Divider()
        HStack(spacing: 10) {
            if app.saving { ProgressView().controlSize(.small) }
            if !cancel.isEmpty { Button(cancel) { if let cancelEditor { cancelEditor() } else { app.back() } }.keyboardShortcut(.cancelAction) }
            Spacer()
            content
        }.controlSize(.large).padding(.horizontal, 22).padding(.vertical, 15)
    }
}

struct LabeledField<Content: View>: View {
    var label: String
    @ViewBuilder var content: Content
    init(_ label: String, @ViewBuilder content: () -> Content) { self.label = label; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).smallLabel()
            content
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MultiLine: View {
    let placeholder: String
    @Binding var text: String
    var height: CGFloat = 85
    var body: some View {
        TextEditor(text: $text).font(.body).scrollContentBackground(.hidden).padding(6)
            .frame(minHeight: height, maxHeight: height * 2)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
            .overlay(alignment: .topLeading) {
                if text.isEmpty { Text(placeholder).foregroundStyle(.tertiary).padding(.horizontal, 11).padding(.vertical, 7).allowsHitTesting(false) }
            }
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.line))
            .accessibilityLabel(placeholder)
    }
}
