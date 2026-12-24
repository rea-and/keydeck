import KeydeckCore
import SwiftUI

struct ScreensPage: View {
    let model: AppModel
    let main: MainController

    var body: some View {
        Form {
            AccessibilityNotice(model: model)
            Section {
                LayoutCanvas(main: main, ownID: model.settings.deviceID)
                    .frame(height: 280)
            } footer: {
                Text(main.arrangement.macs.count > 1
                     ? "Drag the screens to match your desk. The pointer crosses wherever two screens face each other."
                     : "Pair another Mac below, and its screen appears here.")
                    .foregroundStyle(.secondary)
            }
            if !main.macs.isEmpty {
                Section("Your Macs") {
                    ForEach(main.macs) { MacRow(model: model, main: main, mac: $0) }
                }
            }
            Section("Nearby") {
                ForEach(main.nearby) { mac in
                    LabeledContent {
                        Button("Pair…") { main.pair(with: mac) }
                    } label: {
                        Label(mac.name, systemImage: "display")
                    }
                }
                if main.nearby.isEmpty {
                    LabeledContent {
                        ProgressView().controlSize(.small)
                    } label: {
                        Text("Looking for Macs to pair")
                        Text("Open Keydeck on the other Mac and choose Receiver.")
                    }
                }
                if let problem = main.networkProblem {
                    Label("Can’t search the network. Check that Keydeck is allowed in System Settings > Privacy & Security > Local Network. (\(problem))",
                          systemImage: "exclamationmark.triangle.fill")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Screens")
    }
}

private struct MacRow: View {
    let model: AppModel
    let main: MainController
    let mac: KnownMac
    @State private var confirmsUnpairing = false

    var body: some View {
        let state = main.links[mac.id] ?? .away
        LabeledContent {
            HStack(spacing: 12) {
                if let shortcut = model.settings.shortcuts.macs[mac.id] {
                    Text(shortcut.displayText).foregroundStyle(.secondary)
                }
                Menu {
                    Button("Switch to This Mac") { main.jump(to: mac.id) }.disabled(!state.isUsable)
                    Button("Wake") { main.wake(mac.id) }
                    Menu("Place") {
                        Button("Left of Everything") { main.move(mac.id, to: .left) }
                        Button("Right of Everything") { main.move(mac.id, to: .right) }
                        Button("Above Everything") { main.move(mac.id, to: .above) }
                        Button("Below Everything") { main.move(mac.id, to: .below) }
                    }
                    .disabled(mac.desktop.isEmpty)
                    Divider()
                    Button("Unpair…", role: .destructive) { confirmsUnpairing = true }
                } label: {
                    Image(systemName: "ellipsis.circle").accessibilityLabel("Actions for \(mac.name)")
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        } label: {
            StatusLabel(title: mac.name, detail: detail(for: state), color: state.color)
        }
        .confirmationDialog("Unpair \(mac.name)?", isPresented: $confirmsUnpairing) {
            Button("Unpair", role: .destructive) { main.unpair(mac.id) }
        } message: {
            Text("To control it again, you’ll need to pair it from the start.")
        }
    }

    private func detail(for state: MainController.LinkState) -> String {
        switch state {
        case .away: "Not found. It may be asleep, on another network, or not running Keydeck."
        case .connecting: "Connecting…"
        case .failed(let reason): "Can’t connect: \(reason)"
        case .needsAccessibility: "Allow Accessibility for Keydeck on that Mac."
        case .ready(let isLocked):
            [isLocked ? "Connected, locked" : "Connected",
             main.roundTrips[mac.id].map { "\($0.formatted(.number.precision(.fractionLength($0 < 10 ? 1 : 0)))) ms" }]
                .compactMap { $0 }.joined(separator: " · ")
        }
    }
}

/// A name with a coloured status dot, and what the status means below it.
struct StatusLabel: View {
    let title: String
    let detail: String
    let color: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Circle().fill(color).frame(width: 9, height: 9).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

/// The physical desk seen from the front, with every Mac's screens to scale.
struct LayoutCanvas: View {
    let main: MainController
    let ownID: MacID
    @State private var drag: (id: MacID, translation: CGSize)?

    var body: some View {
        GeometryReader { geometry in
            // The arrangement only changes when a drag ends, so the view does not rescale under the pointer.
            let view = Transform(fitting: main.arrangement, in: geometry.size)
            ZStack(alignment: .topLeading) {
                if let drag, let placement = main.arrangement[drag.id] {
                    let target = main.arrangement.snappedOrigin(for: drag.id, near: view.dropOrigin(placement, drag.translation))
                    outline(Placement(desktop: placement.desktop, origin: target), view)
                }
                ForEach(main.arrangement.macs.sorted { $0.key == ownID || $0.key.uuidString < $1.key.uuidString }, id: \.key) { id, placement in
                    screens(id, placement, view)
                        .offset(drag?.id == id ? drag!.translation : .zero)
                        .zIndex(drag?.id == id ? 1 : 0)
                        .gesture(id == ownID ? nil : dragGesture(id, placement, view))
                }
            }
        }
        .animation(.snappy(duration: 0.2), value: main.arrangement)
    }

    private func dragGesture(_ id: MacID, _ placement: Placement, _ view: Transform) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { drag = (id, $0.translation) }
            .onEnded {
                main.move(id, to: view.dropOrigin(placement, $0.translation))
                drag = nil
            }
    }

    private func screens(_ id: MacID, _ placement: Placement, _ view: Transform) -> some View {
        let rects = placement.rects.map(view.toView)
        let largest = rects.indices.max { rects[$0].width * rects[$0].height < rects[$1].width * rects[$1].height }
        let state = main.links[id]
        let isOwn = id == ownID
        return ZStack(alignment: .topLeading) {
            ForEach(rects.indices, id: \.self) { index in
                let rect = rects[index].insetBy(dx: 1.5, dy: 1.5)
                RoundedRectangle(cornerRadius: 6)
                    .fill(isOwn ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary.opacity(0.14)))
                    .strokeBorder(main.active == id ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator), lineWidth: main.active == id ? 2 : 1)
                    .overlay {
                        if index == largest {
                            VStack(spacing: 3) {
                                Text(main.name(of: id)).font(.callout.weight(.medium)).lineLimit(2).multilineTextAlignment(.center)
                                Text(isOwn ? "This Mac" : state?.label ?? "").font(.caption).opacity(0.75).lineLimit(1)
                            }
                            .minimumScaleFactor(0.6)
                            .padding(4)
                            .foregroundStyle(isOwn ? .white : .primary)
                        }
                    }
                    .frame(width: max(rect.width, 1), height: max(rect.height, 1))
                    .offset(x: rect.minX, y: rect.minY)
            }
        }
        .opacity(isOwn || state?.isUsable == true ? 1 : 0.55)
        .contentShape(ScreensShape(rects: rects))
        .accessibilityElement(children: .combine)
        .accessibilityHint(isOwn ? "" : "Use Place in this Mac’s actions menu to move it.")
    }

    private func outline(_ placement: Placement, _ view: Transform) -> some View {
        ScreensShape(rects: placement.rects.map { view.toView($0).insetBy(dx: 1.5, dy: 1.5) })
            .stroke(.tint, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
    }

    private struct ScreensShape: Shape {
        let rects: [CGRect]
        func path(in _: CGRect) -> Path {
            Path { path in rects.forEach { path.addRoundedRect(in: $0, cornerSize: CGSize(width: 6, height: 6)) } }
        }
    }

    /// Between millimetres on the desk and points in this view.
    private struct Transform {
        let scale: CGFloat
        let offset: CGPoint

        init(fitting arrangement: Arrangement, in size: CGSize) {
            let bounds = arrangement.macs.values.flatMap(\.rects).reduce(CGRect.null) { $0.union($1) }
            guard !bounds.isNull, size.width > 0 else {
                scale = 1
                offset = .zero
                return
            }
            // Leaves room around the edges to drag a screen to another side.
            scale = min(size.width / bounds.width, size.height / bounds.height, 0.45) * 0.72
            offset = CGPoint(x: size.width / 2 - bounds.midX * scale, y: size.height / 2 - bounds.midY * scale)
        }

        func toView(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX * scale + offset.x, y: rect.minY * scale + offset.y,
                   width: rect.width * scale, height: rect.height * scale)
        }

        func dropOrigin(_ placement: Placement, _ translation: CGSize) -> CGPoint {
            CGPoint(x: placement.origin.x + translation.width / scale, y: placement.origin.y + translation.height / scale)
        }
    }
}
