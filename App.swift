import SwiftUI
import RoomPlan   // alles Apple-Frameworks, keine Pakete nötig
import ARKit
import SceneKit
import simd
import Combine

@main struct WohnscanApp: App {
    var body: some Scene { WindowGroup { HomeView().preferredColorScheme(.light) } }
}

// MARK: Stil
let ink = Color(red: 0.07, green: 0.19, blue: 0.21)
let sand = Color(red: 0.96, green: 0.94, blue: 0.90)
let copper = Color(red: 0.76, green: 0.42, blue: 0.22)

struct Primary: ButtonStyle {
    var fill = copper
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).foregroundStyle(.white)
            .frame(maxWidth: .infinity).padding(.vertical, 16)
            .background(fill, in: RoundedRectangle(cornerRadius: 14))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
func de(_ v: Float, _ digits: Int = 2) -> String {
    String(format: "%.\(digits)f", locale: Locale(identifier: "de_DE"), Double(v))
}

// MARK: Daten
struct Room: Codable, Identifiable { var id = UUID(); var name: String; var area: Float; var height: Float; var x: Float? = nil; var z: Float? = nil; var scanID: UUID? = nil }
struct Project: Codable, Identifiable {
    var id = UUID(); var title: String; var date = Date()
    var rooms: [Room]; var structure: CapturedStructure
    var total: Float { rooms.reduce(0) { $0 + $1.area } }
    func url(_ ext: String) -> URL { URL.documentsDirectory.appending(path: "\(id).\(ext)") }
}
func loadProjects() -> [Project] {
    let files = (try? FileManager.default.contentsOfDirectory(at: .documentsDirectory, includingPropertiesForKeys: nil)) ?? []
    return files.filter { $0.pathExtension == "json" }
        .compactMap { try? JSONDecoder().decode(Project.self, from: Data(contentsOf: $0)) }
        .sorted { $0.date > $1.date }
}
// Fläche eines beliebigen Polygons, unabhängig von seiner Ebene
func floorArea(_ room: CapturedRoom) -> Float {
    room.floors.reduce(0) { total, f in
        let p = f.polygonCorners
        if p.count < 3 { return total + f.dimensions.x * f.dimensions.y }
        var n = SIMD3<Float>(repeating: 0)
        for i in p.indices { n += simd_cross(p[i], p[(i + 1) % p.count]) }
        return total + simd_length(n) / 2
    }
}

// MARK: Grundriss (ein Zeichencode für Bildschirm und PDF)
func drawPlan(_ s: CapturedStructure, rooms: [Room], in rect: CGRect) {
    func ends(_ w: CapturedRoom.Surface) -> (SIMD2<Float>, SIMD2<Float>) {
        let h = w.dimensions.x / 2
        let a = w.transform * SIMD4<Float>(-h, 0, 0, 1), b = w.transform * SIMD4<Float>(h, 0, 0, 1)
        return (SIMD2(a.x, a.z), SIMD2(b.x, b.z))
    }
    guard let longest = s.walls.max(by: { $0.dimensions.x < $1.dimensions.x }),
          let c = UIGraphicsGetCurrentContext() else { return }
    let (p, q) = ends(longest), angle = -atan2(q.y - p.y, q.x - p.x)
    func rot(_ v: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2(v.x * cos(angle) - v.y * sin(angle), v.x * sin(angle) + v.y * cos(angle))
    }
    let pts = s.walls.flatMap { [rot(ends($0).0), rot(ends($0).1)] }
    let lo = pts.reduce(pts[0], simd_min), hi = pts.reduce(pts[0], simd_max)
    let size = hi - lo
    let k = min((rect.width - 60) / CGFloat(max(size.x, 0.1)), (rect.height - 60) / CGFloat(max(size.y, 0.1)))
    func map(_ v: SIMD2<Float>) -> CGPoint {
        let d = rot(v) - (lo + hi) / 2
        return CGPoint(x: rect.midX + CGFloat(d.x) * k, y: rect.midY + CGFloat(d.y) * k)
    }
    func stroke(_ list: [CapturedRoom.Surface], _ color: UIColor, _ width: CGFloat) {
        c.setStrokeColor(color.cgColor); c.setLineWidth(width)
        for w in list { c.move(to: map(ends(w).0)); c.addLine(to: map(ends(w).1)); c.strokePath() }
    }
    stroke(s.walls, .black, 5)
    stroke(s.doors + s.openings, .white, 7)
    stroke(s.doors, .brown, 1.5)
    stroke(s.windows, .white, 5)
    stroke(s.windows, .systemBlue, 2)
    let font: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 8, weight: .semibold),
        .foregroundColor: UIColor.darkGray, .backgroundColor: UIColor.white]
    var used: [CGRect] = []
    func label(_ text: String, _ at: CGPoint, _ attr: [NSAttributedString.Key: Any]) {
        let t = (text as NSString).size(withAttributes: attr)
        let box = CGRect(x: at.x - t.width / 2, y: at.y - t.height / 2, width: t.width, height: t.height)
        if used.contains(where: { $0.intersects(box.insetBy(dx: -2, dy: -1)) }) { return }
        used.append(box)
        (text as NSString).draw(in: box, withAttributes: attr)
    }
    for r in rooms {
        if let x = r.x, let z = r.z {
            let p = map(SIMD2(x, z))
            label(r.name, p, [.font: UIFont.boldSystemFont(ofSize: 10), .foregroundColor: UIColor.black])
            label("\(de(r.area, 1)) m²", CGPoint(x: p.x, y: p.y + 12), [.font: UIFont.systemFont(ofSize: 8), .foregroundColor: UIColor.darkGray])
        }
    }
    for w in s.walls.sorted(by: { $0.dimensions.x > $1.dimensions.x }) where w.dimensions.x > 0.4 {
        let a = map(ends(w).0), b = map(ends(w).1)
        label(de(w.dimensions.x), CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2),
              [.font: UIFont.systemFont(ofSize: 7, weight: .semibold), .foregroundColor: UIColor.darkGray, .backgroundColor: UIColor.white])
    }
}
func planImage(_ p: Project) -> UIImage {
    let r = CGRect(x: 0, y: 0, width: 360, height: 360)
    let format = UIGraphicsImageRendererFormat(); format.scale = 5
    return UIGraphicsImageRenderer(size: r.size, format: format).image { _ in
        UIColor.white.setFill(); UIRectFill(r); drawPlan(p.structure, rooms: p.rooms, in: r)
    }
}
func makeScene(_ s: CapturedStructure) -> SCNScene {
    let scene = SCNScene()
    func add(_ list: [CapturedRoom.Surface], _ color: UIColor, _ depth: CGFloat, label: Bool = false) {
        for item in list {
            let box = SCNBox(width: CGFloat(item.dimensions.x), height: CGFloat(item.dimensions.y), length: depth, chamferRadius: 0)
            box.firstMaterial?.diffuse.contents = color
            let node = SCNNode(geometry: box)
            node.simdTransform = item.transform
            scene.rootNode.addChildNode(node)
            if !label || item.dimensions.x < 0.4 { continue }
            let text = SCNText(string: "\(de(item.dimensions.x)) m", extrusionDepth: 0)
            text.font = .boldSystemFont(ofSize: 16)
            text.firstMaterial?.diffuse.contents = UIColor.black
            let t = SCNNode(geometry: text)
            t.scale = SCNVector3(0.01, 0.01, 0.01)
            let (lo, hi) = text.boundingBox
            t.pivot = SCNMatrix4MakeTranslation((lo.x + hi.x) / 2, lo.y, 0)
            let c = item.transform.columns.3
            t.position = SCNVector3(c.x, c.y + item.dimensions.y / 2 + 0.05, c.z)
            t.constraints = [SCNBillboardConstraint()]
            scene.rootNode.addChildNode(t)
        }
    }
    add(s.walls, UIColor(white: 0.8, alpha: 0.7), 0.05, label: true)
    add(s.doors, .brown, 0.08)
    add(s.windows, .systemBlue, 0.08)
    return scene
}
func writePDF(_ p: Project) throws {
    let page = CGRect(x: 0, y: 0, width: 595, height: 842)
    try UIGraphicsPDFRenderer(bounds: page).writePDF(to: p.url("pdf")) { ctx in
        func text(_ s: String, _ y: CGFloat, _ size: CGFloat = 11, x: CGFloat = 40) {
            (s as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: UIFont.systemFont(ofSize: size)])
        }
        ctx.beginPage()
        text(p.title, 36, 22)
        text("Grundriss · Stand \(p.date.formatted(date: .numeric, time: .omitted))", 66)
        drawPlan(p.structure, rooms: p.rooms, in: CGRect(x: 40, y: 90, width: 515, height: 460))
        var y: CGFloat = 570
        for r in p.rooms {
            if y > 760 { ctx.beginPage(); y = 40 }
            text(r.name, y); text("\(de(r.area, 1)) m²", y, x: 300); text("Höhe \(de(r.height)) m", y, x: 420)
            y += 18
        }
        text("Gesamte Bodenfläche: \(de(p.total, 1)) m²", y + 8, 14)
        text("Circa-Angaben aus LiDAR-Scan. Keine Wohnflächenberechnung nach WoFlV.", 800, 9)
    }
}

// MARK: Scanner
@objc(Scanner) final class Scanner: NSObject, ObservableObject, RoomCaptureViewDelegate {
    let ar = ARSession()
    lazy var view: RoomCaptureView = {
        let v = RoomCaptureView(frame: .zero, arSession: ar); v.delegate = self; return v
    }()
    var captured: [CapturedRoom] = []
    var discard = false
    @Published var rooms: [Room] = []
    @Published var scanning = false
    @Published var busy = false
    @Published var pending: CapturedRoom?
    @Published var error: String?

    override init() { super.init() }
    required init?(coder: NSCoder) { super.init() }
    func encode(with coder: NSCoder) {}

    func start() { error = nil; scanning = true; view.captureSession.run(configuration: .init()) }
    func finishRoom() { busy = true; view.captureSession.stop(pauseARSession: false) }
    func cancel() { discard = true; if scanning { view.captureSession.stop() }; ar.pause() }
    func captureView(shouldPresent data: CapturedRoomData, error: Error?) -> Bool {
        if let error, !discard { fail(error); return false }
        return !discard
    }
    func fail(_ e: Error) {
        busy = false; scanning = false
        error = "Scan abgebrochen: Das iPhone hat die Orientierung verloren. Mach Licht an, halte die Kamera auf Möbel oder Kanten und scanne den Raum neu. (\(e.localizedDescription))"
    }
    func captureView(didPresent room: CapturedRoom, error: Error?) {
        if let error { fail(error); return }
        busy = false; scanning = false; pending = room
    }
    func add(_ name: String) {
        guard let room = pending else { return }
        captured.append(room)
        rooms.append(Room(name: name, area: floorArea(room), height: room.walls.map(\.dimensions.y).max() ?? 0, scanID: room.identifier))
        pending = nil
    }
    // Vorschläge: erst aus den erkannten Möbeln, dann gängige Räume
    func suggestions(_ typed: String) -> [String] {
        var found: [String] = []
        for object in pending?.objects ?? [] {
            switch object.category {
            case .bed: found.append("Schlafzimmer")
            case .toilet, .bathtub: found.append("Bad")
            case .stove, .oven, .refrigerator, .dishwasher: found.append("Küche")
            case .sofa, .television: found.append("Wohnzimmer")
            default: break
            }
        }
        var result: [String] = []
        for base in found + ["Wohnzimmer", "Schlafzimmer", "Küche", "Bad", "Flur", "Kinderzimmer", "Büro", "Gäste-WC", "Abstellraum", "Balkon"] {
            var name = base, n = 2
            while rooms.contains(where: { $0.name == name }) { name = "\(base) \(n)"; n += 1 }
            if !result.contains(name) && (typed.isEmpty || name.localizedCaseInsensitiveContains(typed)) { result.append(name) }
        }
        return result
    }
    @MainActor func save(title: String) async -> Project? {
        busy = true; defer { busy = false }
        do {
            let s = try await StructureBuilder(options: [.beautifyObjects]).capturedStructure(from: captured)
            var named = rooms
            for i in named.indices {
                let room = s.rooms.first { $0.identifier == named[i].scanID } ?? captured[i]
                let c = room.floors.map { $0.transform.columns.3 }
                if !c.isEmpty {
                    named[i].x = c.map(\.x).reduce(0, +) / Float(c.count)
                    named[i].z = c.map(\.z).reduce(0, +) / Float(c.count)
                }
            }
            let p = Project(title: title, rooms: named, structure: s)
            try s.export(to: p.url("usdz"))
            try writePDF(p)
            try JSONEncoder().encode(p).write(to: p.url("json"))
            ar.pause(); return p
        } catch { self.error = "Speichern fehlgeschlagen: \(error.localizedDescription)"; return nil }
    }
}
struct CaptureView: UIViewRepresentable {
    let scanner: Scanner
    func makeUIView(context: Context) -> RoomCaptureView { scanner.view }
    func updateUIView(_ v: RoomCaptureView, context: Context) {}
}

// MARK: Oberflächen
struct Card: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(16).background(.white, in: RoundedRectangle(cornerRadius: 18))
            .shadow(color: ink.opacity(0.08), radius: 10, y: 4)
    }
}
struct HomeView: View {
    @State var projects = loadProjects()
    @State var title = ""
    @State var scanning = false
    @State var path: [UUID] = []
    @State var saved: UUID?
    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Meine Objekte").font(.system(size: 36, weight: .bold, design: .serif)).foregroundStyle(.white)
                        TextField("Adresse des neuen Objekts", text: $title)
                            .padding(14).background(.white, in: RoundedRectangle(cornerRadius: 12))
                        Button("Wohnung scannen") { scanning = true }.buttonStyle(Primary())
                            .disabled(title.isEmpty || !RoomCaptureSession.isSupported)
                            .opacity(title.isEmpty ? 0.6 : 1)
                        Text(!RoomCaptureSession.isSupported ? "Dieses Gerät hat keinen LiDAR-Scanner." : title.isEmpty ? "Gib zuerst eine Adresse ein." : "Licht an, Türen auf, dann los.")
                            .font(.footnote).foregroundStyle(.white.opacity(0.8))
                    }.padding(20).background(ink, in: RoundedRectangle(cornerRadius: 24))
                    if projects.isEmpty {
                        Text("Noch keine Objekte. Dein erster Scan erscheint hier mit Grundriss und Fläche.")
                            .foregroundStyle(ink.opacity(0.7)).padding(.top, 20)
                    }
                    ForEach(projects) { p in
                        NavigationLink(value: p.id) {
                            HStack(spacing: 14) {
                                Image(uiImage: planImage(p)).resizable().frame(width: 72, height: 72)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(p.title).font(.headline)
                                    Text("\(p.rooms.count) Räume · \(p.date.formatted(date: .numeric, time: .omitted))").font(.caption)
                                    Text("\(de(p.total, 1)) m²").font(.title3.bold()).foregroundStyle(copper)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                            }.foregroundStyle(ink).modifier(Card())
                        }
                    }
                }.padding(16)
            }
            .background(sand)
            .navigationDestination(for: UUID.self) { id in
                if let p = loadProjects().first(where: { $0.id == id }) { DetailView(project: p) }
            }
            .onAppear { projects = loadProjects() }
        }
        .tint(ink)
        .fullScreenCover(isPresented: $scanning, onDismiss: {
            projects = loadProjects()
            if let id = saved { path = [id]; saved = nil; title = "" }
        }) { ScanView(title: title) { saved = $0 } }
    }
}
struct ScanView: View {
    let title: String
    let onSaved: (UUID) -> Void
    @Environment(\.dismiss) var dismiss
    @StateObject var scanner = Scanner()
    @State var confirmCancel = false
    @State var name = ""
    @State var dark = false
    let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    var body: some View {
        ZStack {
            CaptureView(scanner: scanner).ignoresSafeArea()
            VStack(spacing: 10) {
                HStack {
                    Button("Abbrechen") { confirmCancel = true }.foregroundStyle(.white)
                        .padding(10).background(ink, in: Capsule())
                    Spacer()
                    Text("\(scanner.rooms.count) gespeichert").foregroundStyle(.white).padding(10).background(ink, in: Capsule())
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(scanner.rooms) { r in
                            Text("✓ \(r.name) · \(de(r.area, 1)) m²").font(.footnote.bold()).foregroundStyle(ink)
                                .padding(8).background(sand, in: Capsule())
                        }
                    }
                }
                Spacer()
                VStack(spacing: 10) {
                    if let e = scanner.error { Text(e).foregroundStyle(.red) }
                    if scanner.busy { ProgressView("Wird berechnet …") }
                    else if scanner.pending != nil {
                        TextField("Wie heißt dieser Raum?", text: $name)
                            .padding(14).background(.white, in: RoundedRectangle(cornerRadius: 12))
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(scanner.suggestions(name), id: \.self) { n in
                                    Button(n) { name = n }
                                        .padding(.horizontal, 12).padding(.vertical, 8)
                                        .foregroundStyle(ink).background(.white, in: Capsule())
                                }
                            }
                        }
                        Button("Raum speichern") { scanner.add(name.trimmingCharacters(in: .whitespaces)); name = "" }
                            .buttonStyle(Primary())
                            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                        Button("Scan verwerfen") { scanner.pending = nil; name = "" }.foregroundStyle(ink)
                    }
                    else if scanner.scanning {
                        if dark { Text("Zu dunkel: bitte Licht einschalten").bold().foregroundStyle(.red) }
                        Button("Raum fertig") { scanner.finishRoom() }.buttonStyle(Primary())
                    } else {
                        Button(scanner.rooms.isEmpty ? "Ersten Raum scannen" : "Nächsten Raum scannen") { scanner.start() }
                            .buttonStyle(Primary())
                        if !scanner.rooms.isEmpty {
                            Button("Wohnung abschließen") { Task { if let p = await scanner.save(title: title) { onSaved(p.id); dismiss() } } }
                                .buttonStyle(Primary(fill: ink))
                        }
                    }
                }.padding(14).background(sand, in: RoundedRectangle(cornerRadius: 20))
            }.padding()
        }
        .onReceive(tick) { _ in
            dark = (scanner.ar.currentFrame?.lightEstimate?.ambientIntensity ?? 1000) < 250
        }
        .confirmationDialog("Scan verwerfen?", isPresented: $confirmCancel) {
            Button("Verwerfen", role: .destructive) { scanner.cancel(); dismiss() }
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }
}
struct ZoomImage: UIViewRepresentable {
    let image: UIImage
    final class Zoom: NSObject, UIScrollViewDelegate {
        let view = UIImageView()
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { view }
    }
    func makeCoordinator() -> Zoom { Zoom() }
    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView(), v = context.coordinator.view
        scroll.maximumZoomScale = 5; scroll.delegate = context.coordinator
        v.contentMode = .scaleAspectFit; v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scroll.addSubview(v)
        return scroll
    }
    func updateUIView(_ scroll: UIScrollView, context: Context) { context.coordinator.view.image = image }
}
struct DetailView: View {
    @State var project: Project
    @Environment(\.dismiss) var dismiss
    @State var threeD = false
    @State var editing = false
    @State var deleting = false
    @State var plan: UIImage?
    @State var scene: SCNScene?
    func store() {
        try? JSONEncoder().encode(project).write(to: project.url("json"))
        try? writePDF(project)
        plan = planImage(project)
    }
    func tab(_ text: String, _ value: Bool) -> some View {
        Button(text) { threeD = value }.font(.headline).frame(maxWidth: .infinity).padding(.vertical, 10)
            .foregroundStyle(threeD == value ? .white : ink)
            .background(threeD == value ? ink : .clear, in: Capsule())
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(project.title).font(.system(size: 28, weight: .bold, design: .serif))
                Text("\(de(project.total, 1)) m² Bodenfläche · \(project.rooms.count) Räume").foregroundStyle(copper).bold()
                HStack { tab("Grundriss", false); tab("3D mit Maßen", true) }.padding(4).background(.white, in: Capsule())
                Group {
                    if threeD { SceneView(scene: scene, options: [.allowsCameraControl, .autoenablesDefaultLighting]) }
                    else if let plan { ZoomImage(image: plan) }
                }.frame(maxWidth: .infinity).frame(height: 360).modifier(Card())
                VStack(spacing: 12) {
                    ForEach($project.rooms) { $r in
                        HStack {
                            if editing {
                                TextField("Raumname", text: $r.name).textFieldStyle(.roundedBorder)
                            } else { Text(r.name).bold() }
                            Spacer()
                            Text("\(de(r.area, 1)) m² · \(de(r.height)) m hoch").font(.subheadline)
                        }
                    }
                    if editing { TextField("Adresse", text: $project.title).textFieldStyle(.roundedBorder) }
                    Button(editing ? "Änderungen speichern" : "Namen bearbeiten") {
                        if editing { store() }
                        editing.toggle()
                    }.bold()
                }.modifier(Card())
                ShareLink(item: project.url("pdf")) { Text("Exposé-PDF teilen") }.buttonStyle(Primary())
                ShareLink(item: project.url("usdz")) { Text("3D-Modell teilen") }.buttonStyle(Primary(fill: ink))
                Button("Objekt löschen", role: .destructive) { deleting = true }.frame(maxWidth: .infinity)
            }.padding(16).foregroundStyle(ink)
        }
        .background(sand).navigationBarTitleDisplayMode(.inline)
        .onAppear { plan = planImage(project); scene = makeScene(project.structure) }
        .confirmationDialog("Objekt endgültig löschen?", isPresented: $deleting) {
            Button("Löschen", role: .destructive) {
                for e in ["json", "pdf", "usdz"] { try? FileManager.default.removeItem(at: project.url(e)) }
                dismiss()
            }
        }
    }
}
