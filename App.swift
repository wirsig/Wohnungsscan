import SwiftUI
import RoomPlan   // alles Apple-Frameworks, keine Pakete nötig
import ARKit
import SceneKit
import simd
import Combine
import AVFoundation
import UniformTypeIdentifiers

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
struct Note: Codable, Identifiable { var id = UUID(); var x: Float; var z: Float; var text: String; var photo: Data? }
struct Project: Codable, Identifiable {
    var id = UUID(); var title: String; var date = Date()
    var rooms: [Room]; var structure: CapturedStructure
    var notes: [Note]? = nil
    var seen: [UUID]? = nil; var hideDetected: Bool? = nil
    var shown: [Item] { (furniture ?? []).filter { !(hideDetected == true && $0.detected == true) } }
    var furniture: [Item]? = nil; var marks: [Mark]? = nil; var measures: [Measure]? = nil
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
@discardableResult
func drawPlan(_ walls: [CapturedRoom.Surface], _ doors: [CapturedRoom.Surface], _ windows: [CapturedRoom.Surface],
              rooms: [Room] = [], notes: [Note] = [], marks: [Mark] = [], items: [Item] = [], in rect: CGRect) -> ((CGPoint) -> SIMD2<Float>)? {
    func ends(_ w: CapturedRoom.Surface) -> (SIMD2<Float>, SIMD2<Float>) {
        let h = w.dimensions.x / 2
        let a = w.transform * SIMD4<Float>(-h, 0, 0, 1), b = w.transform * SIMD4<Float>(h, 0, 0, 1)
        return (SIMD2(a.x, a.z), SIMD2(b.x, b.z))
    }
    guard let longest = walls.max(by: { $0.dimensions.x < $1.dimensions.x }),
          let c = UIGraphicsGetCurrentContext() else { return nil }
    let (p, q) = ends(longest), angle = -atan2(q.y - p.y, q.x - p.x)
    func rot(_ v: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2(v.x * cos(angle) - v.y * sin(angle), v.x * sin(angle) + v.y * cos(angle))
    }
    let pts = walls.flatMap { [rot(ends($0).0), rot(ends($0).1)] }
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
    stroke(walls, .black, 5)
    stroke(doors, .white, 7)
    stroke(doors, .brown, 1.5)
    stroke(windows, .white, 5)
    stroke(windows, .systemBlue, 2)
    for f in items {
        let u = SIMD2<Float>(cos(f.angle), sin(f.angle)) * (f.w / 2), v = SIMD2<Float>(-sin(f.angle), cos(f.angle)) * (f.d / 2)
        let m = SIMD2<Float>(f.x, f.z)
        c.addLines(between: [map(m - u - v), map(m + u - v), map(m + u + v), map(m - u + v)]); c.closePath()
        let tint = f.detected == true ? UIColor.gray : copperUI
        c.setFillColor(tint.withAlphaComponent(0.35).cgColor); c.setStrokeColor(tint.cgColor); c.setLineWidth(1)
        c.drawPath(using: .fillStroke)
    }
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
    for w in walls.sorted(by: { $0.dimensions.x > $1.dimensions.x }) where w.dimensions.x > 0.4 {
        let a = map(ends(w).0), b = map(ends(w).1)
        label(de(w.dimensions.x), CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2),
              [.font: UIFont.systemFont(ofSize: 7, weight: .semibold), .foregroundColor: UIColor.darkGray, .backgroundColor: UIColor.white])
    }
    for (i, n) in notes.enumerated() {
        let p = map(SIMD2(n.x, n.z))
        copperUI.setFill(); c.fillEllipse(in: CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16))
        ("\(i + 1)" as NSString).draw(at: CGPoint(x: p.x - 3, y: p.y - 6), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 10), .foregroundColor: UIColor.white])
    }
    for m in marks {
        let p = map(SIMD2(m.x, m.z))
        label(String(m.kind.prefix(2)), p, [.font: UIFont.boldSystemFont(ofSize: 8), .foregroundColor: UIColor.white, .backgroundColor: UIColor.systemTeal])
    }
    return { pt in
        let d = SIMD2(Float((pt.x - rect.midX) / k), Float((pt.y - rect.midY) / k)) + (lo + hi) / 2
        return SIMD2(d.x * cos(angle) + d.y * sin(angle), -d.x * sin(angle) + d.y * cos(angle))
    }
}
let copperUI = UIColor(copper)
func planImage(_ p: Project, scale: CGFloat = 4) -> UIImage {
    let r = CGRect(x: 0, y: 0, width: 360, height: 360)
    let format = UIGraphicsImageRendererFormat(); format.scale = scale
    return UIGraphicsImageRenderer(size: r.size, format: format).image { _ in
        UIColor.white.setFill(); UIRectFill(r)
        let s = p.structure
        drawPlan(s.walls, s.doors + s.openings, s.windows, rooms: p.rooms, notes: p.notes ?? [], marks: p.marks ?? [], items: p.shown, in: r)
    }
}
// Tippposition im 360er-Plan zurück in Raumkoordinaten
func worldPoint(_ p: Project, _ at: CGPoint) -> SIMD2<Float>? {
    var result: SIMD2<Float>?
    let format = UIGraphicsImageRendererFormat(); format.scale = 1
    _ = UIGraphicsImageRenderer(size: CGSize(width: 360, height: 360), format: format).image { _ in
        let s = p.structure
        result = drawPlan(s.walls, [], [], in: CGRect(x: 0, y: 0, width: 360, height: 360))?(at)
    }
    return result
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
    add(s.floors, .darkGray, 0.01)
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
        drawPlan(p.structure.walls, p.structure.doors + p.structure.openings, p.structure.windows,
                 rooms: p.rooms, notes: p.notes ?? [], marks: p.marks ?? [], items: p.shown, in: CGRect(x: 40, y: 90, width: 515, height: 460))
        var y: CGFloat = 570
        for r in p.rooms {
            if y > 760 { ctx.beginPage(); y = 40 }
            text(r.name, y); text("\(de(r.area, 1)) m²", y, x: 300); text("Höhe \(de(r.height)) m", y, x: 420)
            y += 18
        }
        text("Gesamte Bodenfläche: \(de(p.total, 1)) m²", y + 8, 14)
        text("Circa-Angaben aus LiDAR-Scan, ohne Gewähr.", 800, 9)
        for (i, n) in (p.notes ?? []).enumerated() {
            ctx.beginPage(); text("Notiz \(i + 1)", 40, 18); text(n.text, 72)
            if let d = n.photo, let img = UIImage(data: d) {
                let k = min(515 / img.size.width, 650 / img.size.height)
                img.draw(in: CGRect(x: 40, y: 110, width: img.size.width * k, height: img.size.height * k))
            }
        }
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
    @Published var waiting = false

    override init() { super.init() }
    required init?(coder: NSCoder) { super.init() }
    func encode(with coder: NSCoder) {}

    func resume(_ old: Project) {
        captured = old.structure.rooms; rooms = old.rooms
        guard let data = try? Data(contentsOf: old.url("map")),
              let map = try? NSKeyedUnarchiver.unarchivedObject(ofClass: ARWorldMap.self, from: data) else {
            error = "Für dieses Objekt gibt es keine Raumkarte. Bitte abbrechen."; waiting = true; return
        }
        waiting = true
        let config = ARWorldTrackingConfiguration(); config.initialWorldMap = map
        ar.run(config, options: [.resetTracking, .removeExistingAnchors])
    }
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
    @MainActor func save(title: String, old: Project?) async -> Project? {
        busy = true; defer { busy = false }
        do {
            let s = try await StructureBuilder(options: [.beautifyObjects]).capturedStructure(from: captured)
            var named = rooms
            for i in named.indices {
                guard let room = s.rooms.first(where: { $0.identifier == named[i].scanID })
                        ?? captured.first(where: { $0.identifier == named[i].scanID }) else { continue }
                let c = room.floors.map { $0.transform.columns.3 }
                if !c.isEmpty {
                    named[i].x = c.map(\.x).reduce(0, +) / Float(c.count)
                    named[i].z = c.map(\.z).reduce(0, +) / Float(c.count)
                }
            }
            var p = old ?? Project(title: title, rooms: named, structure: s)
            p.rooms = named; p.structure = s
            let map: ARWorldMap? = await withCheckedContinuation { done in
                ar.getCurrentWorldMap { map, _ in done.resume(returning: map) }
            }
            if let map { try NSKeyedArchiver.archivedData(withRootObject: map, requiringSecureCoding: true).write(to: p.url("map")) }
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
    @State var furniture = false
    @State var backup = false
    @AppStorage("introSeen") var introSeen = false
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
                                Image(uiImage: planImage(p, scale: 0.6)).resizable().frame(width: 72, height: 72)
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
            .toolbar {
                Menu {
                    Button("Meine Möbel", systemImage: "sofa") { furniture = true }
                    Button("Datensicherung", systemImage: "externaldrive") { backup = true }
                    Button("Einführung ansehen", systemImage: "questionmark.circle") { introSeen = false }
                } label: { Image(systemName: "ellipsis.circle").font(.title3) }
            }
        }
        .tint(ink)
        .fullScreenCover(isPresented: $furniture) { MyFurnitureView() }
        .sheet(isPresented: $backup) { ScrollView { BackupView { projects = loadProjects() }.padding() }.background(sand).presentationDetents([.medium]) }
        .fullScreenCover(isPresented: Binding(get: { !introSeen }, set: { introSeen = !$0 })) { IntroView { introSeen = true } }
        .fullScreenCover(isPresented: $scanning, onDismiss: {
            projects = loadProjects()
            if let id = saved { path = [id]; saved = nil; title = "" }
        }) { ScanView(title: title) { saved = $0 } }
    }
}
struct ScanView: View {
    let title: String
    var old: Project? = nil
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
            if scanner.waiting { Relocalize(session: scanner.ar).ignoresSafeArea() }
            VStack(spacing: 10) {
                HStack {
                    Button("Abbrechen") { confirmCancel = true }.foregroundStyle(.white)
                        .padding(10).background(ink, in: Capsule())
                    Spacer()
                    if scanner.scanning && !scanner.busy {
                        Button("Raum fertig") { scanner.finishRoom() }.bold().foregroundStyle(.white)
                            .padding(10).background(copper, in: Capsule())
                    } else {
                        Text("\(scanner.rooms.count) gespeichert").foregroundStyle(.white).padding(10).background(ink, in: Capsule())
                    }
                }
                if scanner.scanning && dark { Text("Zu dunkel: Licht einschalten").bold().foregroundStyle(.white).padding(8).background(.red, in: Capsule()) }
                Spacer()
                if !scanner.scanning || scanner.busy {
                VStack(spacing: 10) {
                    if !scanner.captured.isEmpty && scanner.pending == nil {
                        Image(uiImage: UIGraphicsImageRenderer(size: CGSize(width: 320, height: 200)).image { _ in
                            let c = scanner.captured
                            drawPlan(c.flatMap(\.walls), c.flatMap(\.doors) + c.flatMap(\.openings), c.flatMap(\.windows),
                                     in: CGRect(x: 0, y: 0, width: 320, height: 200))
                        }).resizable().scaledToFit().frame(height: 160).background(.white)
                    }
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
                    else if scanner.waiting {
                        Text("Richte die Kamera auf einen bereits gescannten Raum, bis die App ihn wiedererkennt.")
                    } else {
                        Button(scanner.rooms.isEmpty ? "Ersten Raum scannen" : "Nächsten Raum scannen") { scanner.start() }
                            .buttonStyle(Primary())
                        if !scanner.rooms.isEmpty {
                            Button("Wohnung abschließen") { Task { if let p = await scanner.save(title: title, old: old) { onSaved(p.id); dismiss() } } }
                                .buttonStyle(Primary(fill: ink))
                        }
                    }
                }.padding(14).background(sand, in: RoundedRectangle(cornerRadius: 20))
                }
            }.padding()
        }
        .onReceive(tick) { _ in
            dark = (scanner.ar.currentFrame?.lightEstimate?.ambientIntensity ?? 1000) < 250
            if scanner.waiting, scanner.error == nil, case .normal? = scanner.ar.currentFrame?.camera.trackingState { scanner.waiting = false }
        }
        .modifier(CameraGuard())
        .confirmationDialog("Scan verwerfen?", isPresented: $confirmCancel) {
            Button("Verwerfen", role: .destructive) { scanner.cancel(); dismiss() }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            if let old { scanner.resume(old) }
        }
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
    @State var sheet: String?
    @State var failure: String?
    // Jedes erkannte Objekt wird genau einmal übernommen, Gelöschtes bleibt gelöscht
    func importObjects() {
        let floor = project.structure.floors.first?.transform.columns.3.y ?? -1.4
        let seen = Set(project.seen ?? [])
        let fresh = project.structure.objects.filter { !seen.contains($0.identifier) }
        if fresh.isEmpty { return }
        for o in fresh {
            let t = o.transform, size = o.dimensions
            var item = Item(name: germanName(o.category), w: size.x, d: size.z, h: size.y)
            item.id = o.identifier; item.detected = true
            item.x = t.columns.3.x; item.z = t.columns.3.z
            item.angle = atan2(t.columns.0.z, t.columns.0.x)
            item.lift = max(0, t.columns.3.y - size.y / 2 - floor)
            let double = (project.furniture ?? []).contains {
                $0.detected == true && $0.name == item.name && hypot($0.x - item.x, $0.z - item.z) < 0.3
            }
            if !double { project.furniture = (project.furniture ?? []) + [item] }
        }
        project.seen = Array(seen) + fresh.map(\.identifier)
        store()
    }
    func refresh() {
        plan = planImage(project)
        let sc = makeScene(project.structure)
        let y = project.structure.floors.first?.transform.columns.3.y ?? -1.4
        for f in project.shown { sc.rootNode.addChildNode(furnitureNode(f, floor: y)) }
        scene = sc
    }
    func store() {
        do {
            try JSONEncoder().encode(project).write(to: project.url("json"), options: .atomic)
            try writePDF(project)
        } catch { failure = error.localizedDescription }
        plan = planImage(project)
    }
    var hasMap: Bool { FileManager.default.fileExists(atPath: project.url("map").path) }
    func tile(_ text: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) { Image(systemName: icon).font(.title2).foregroundStyle(copper); Text(text).font(.subheadline.bold()) }
                .frame(maxWidth: .infinity).modifier(Card())
        }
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
                if threeD { Button("In 3D einrichten und begehen") { sheet = "studio" }.buttonStyle(Primary()) }
                HStack(spacing: 10) {
                    tile("Einrichten", "sofa") { sheet = "plan" }
                    tile("Messen", "ruler") { sheet = "measure" }
                    tile("Notizen", "camera") { sheet = "notes" }
                }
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
                    if editing { Button("Änderungen speichern") { store(); editing = false }.bold() }
                }.modifier(Card())
            }.padding(16).foregroundStyle(ink)
        }
        .background(sand).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu {
                Button("Räume ergänzen", systemImage: "plus.viewfinder") { sheet = "scan" }.disabled(!hasMap)
                ShareLink("Grundriss als PDF teilen", item: project.url("pdf"))
                ShareLink("3D-Modell teilen", item: project.url("usdz"))
                Button(project.hideDetected == true ? "Erkannte Möbel zeigen" : "Erkannte Möbel ausblenden", systemImage: "eye") {
                    project.hideDetected = !(project.hideDetected ?? false); store(); refresh()
                }
                Button("Namen bearbeiten", systemImage: "pencil") { editing = true }
                Button("Objekt löschen", systemImage: "trash", role: .destructive) { deleting = true }
            } label: { Image(systemName: "ellipsis.circle").font(.title3) }
        }
        .onAppear { importObjects(); refresh() }
        .fullScreenCover(isPresented: Binding(get: { sheet == "scan" }, set: { if !$0 { sheet = nil } }), onDismiss: {
            project = loadProjects().first { $0.id == project.id } ?? project; importObjects(); refresh()
        }) { ScanView(title: project.title, old: project) { _ in } }
        .fullScreenCover(isPresented: Binding(get: { sheet == "plan" }, set: { if !$0 { sheet = nil } }), onDismiss: { store(); refresh() }) { PlannerView(project: $project) }
        .fullScreenCover(isPresented: Binding(get: { sheet == "studio" || sheet == "measure" }, set: { if !$0 { sheet = nil } }), onDismiss: { store(); refresh() }) {
            StudioView(project: $project, startMeasuring: sheet == "measure")
        }
        .sheet(isPresented: Binding(get: { sheet == "notes" }, set: { if !$0 { sheet = nil } }), onDismiss: store) { NotesView(project: $project) }
        .alert("Hinweis", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: { Text(failure ?? "") }
        .confirmationDialog("Objekt endgültig löschen?", isPresented: $deleting) {
            Button("Löschen", role: .destructive) {
                for e in ["json", "pdf", "usdz", "map"] { try? FileManager.default.removeItem(at: project.url(e)) }
                dismiss()
            }
        }
    }
}

struct Relocalize: UIViewRepresentable {
    let session: ARSession
    func makeUIView(context: Context) -> ARSCNView { let v = ARSCNView(); v.session = session; return v }
    func updateUIView(_ v: ARSCNView, context: Context) {}
}
struct Camera: UIViewControllerRepresentable {
    @Binding var photo: Data?
    @Environment(\.dismiss) var dismiss
    final class Pick: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: Camera
        init(_ parent: Camera) { self.parent = parent }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let img = info[.originalImage] as? UIImage {
                let size = CGSize(width: 1000, height: 1000 * img.size.height / img.size.width)
                parent.photo = UIGraphicsImageRenderer(size: size).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }.jpegData(compressionQuality: 0.7)
            }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
    func makeCoordinator() -> Pick { Pick(self) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController(); p.sourceType = .camera; p.delegate = context.coordinator; return p
    }
    func updateUIViewController(_ c: UIImagePickerController, context: Context) {}
}
struct NotesView: View {
    @Binding var project: Project
    @State var spot: SIMD2<Float>?
    @State var text = ""
    @State var photo: Data?
    @State var camera = false
    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Text("Tippe im Grundriss auf die Stelle").font(.headline)
                Image(uiImage: planImage(project)).resizable().frame(width: 340, height: 340)
                    .onTapGesture { at in spot = worldPoint(project, CGPoint(x: at.x * 360 / 340, y: at.y * 360 / 340)) }
                if let p = spot {
                    TextField("Notiz", text: $text).textFieldStyle(.roundedBorder)
                    Button(photo == nil ? "Foto aufnehmen" : "Foto neu aufnehmen") { camera = true }.buttonStyle(Primary(fill: ink))
                    Button("Notiz speichern") {
                        project.notes = (project.notes ?? []) + [Note(x: p.x, z: p.y, text: text, photo: photo)]
                        spot = nil; text = ""; photo = nil
                    }.buttonStyle(Primary())
                }
                ForEach(Array((project.notes ?? []).enumerated()), id: \.element.id) { i, n in
                    HStack {
                        Text("\(i + 1). \(n.text)")
                        Spacer()
                        if let d = n.photo, let img = UIImage(data: d) { Image(uiImage: img).resizable().scaledToFit().frame(height: 60) }
                        Button("Löschen", role: .destructive) { project.notes?.removeAll { $0.id == n.id } }
                    }.modifier(Card())
                }
            }.padding(16)
        }.background(sand).foregroundStyle(ink)
        .fullScreenCover(isPresented: $camera) { Camera(photo: $photo).ignoresSafeArea() }
    }
}

// MARK: Möbel, Markierungen, Maße
struct Item: Codable, Identifiable { var id = UUID(); var name: String; var w: Float; var d: Float; var h: Float; var x: Float = 0; var z: Float = 0; var angle: Float = 0; var model: String? = nil; var lift: Float? = nil; var detected: Bool? = nil }
struct Mark: Codable, Identifiable { var id = UUID(); var kind: String; var x: Float; var y: Float; var z: Float }
struct Measure: Codable, Identifiable { var id = UUID(); var name: String; var length: Float; var a: [Float]? = nil; var b: [Float]? = nil }
func library() -> [Item] {
    if let d = UserDefaults.standard.data(forKey: "lib"), let l = try? JSONDecoder().decode([Item].self, from: d) { return l }
    return [Item(name: "Sofa", w: 2.2, d: 0.95, h: 0.85), Item(name: "Bett", w: 1.6, d: 2.0, h: 0.5), Item(name: "Schrank", w: 2.0, d: 0.6, h: 2.2),
            Item(name: "Waschmaschine", w: 0.6, d: 0.6, h: 0.85), Item(name: "Kühlschrank", w: 0.6, d: 0.65, h: 1.85),
            Item(name: "Spülmaschine", w: 0.6, d: 0.6, h: 0.82), Item(name: "Herd", w: 0.6, d: 0.6, h: 0.9)]
}
func flat(_ s: CapturedRoom.Surface) -> (SIMD2<Float>, SIMD2<Float>) {
    let h = s.dimensions.x / 2
    let a = s.transform * SIMD4<Float>(-h, 0, 0, 1), b = s.transform * SIMD4<Float>(h, 0, 0, 1)
    return (SIMD2(a.x, a.z), SIMD2(b.x, b.z))
}
func check(_ f: Item, _ p: Project) -> [String] {
    let s = p.structure
    let u = SIMD2<Float>(cos(f.angle), sin(f.angle)), v = SIMD2<Float>(-u.y, u.x), c = SIMD2(f.x, f.z)
    func gap(_ q: SIMD2<Float>) -> Float {
        let d = q - c
        return simd_length(SIMD2(max(abs(simd_dot(d, u)) - f.w / 2, 0), max(abs(simd_dot(d, v)) - f.d / 2, 0)))
    }
    func near(_ w: CapturedRoom.Surface, _ limit: Float) -> Bool {
        let (a, b) = flat(w)
        return (0...40).contains { gap(a + (b - a) * (Float($0) / 40)) < limit }
    }
    var out: [String] = []
    if (s.doors + s.openings).contains(where: { near($0, 0.6) }) { out.append("Steht vor einer Tür oder einem Durchgang") }
    let floor = s.floors.first?.transform.columns.3.y ?? -1.4
    if s.windows.contains(where: { near($0, 0.15) && $0.transform.columns.3.y - $0.dimensions.y / 2 < floor + (f.lift ?? 0) + f.h }) { out.append("Verdeckt ein Fenster") }
    for m in p.marks ?? [] where gap(SIMD2(m.x, m.z)) < 0.15 && m.y < floor + (f.lift ?? 0) + f.h { out.append("Verdeckt: \(m.kind)") }
    // Freiraum je Seite: Strahl bis zur nächsten Wand
    for (dir, half) in [(u, f.w / 2), (-u, f.w / 2), (v, f.d / 2), (-v, f.d / 2)] {
        let start = c + dir * half
        var best: Float = 9
        for wall in s.walls {
            let (a, b) = flat(wall), e = b - a, r = a - start
            let den = dir.x * e.y - dir.y * e.x
            if abs(den) < 0.001 { continue }
            let t = (r.x * e.y - r.y * e.x) / den, k = (r.x * dir.y - r.y * dir.x) / den
            if t > -0.05 && k >= 0 && k <= 1 { best = min(best, t) }
        }
        if best > 0.1 && best < 0.7 { out.append("Enger Durchgang: \(de(best)) m") }
    }
    let small = [f.w, f.d, f.h].sorted()
    func fits(_ door: CapturedRoom.Surface) -> Bool {
        let width: Float = door.dimensions.x - 0.02, height: Float = door.dimensions.y - 0.02
        if small[0] < width && small[1] < height { return true }
        return small[1] < width && small[0] < height
    }
    let blocked = s.doors.filter { !fits($0) }
    if !blocked.isEmpty { out.append("Transport: passt unzerlegt nicht durch \(blocked.count) Tür(en)") }
    let needs = ["Waschmaschine": ["Wasser", "Abfluss", "Steckdose"], "Spülmaschine": ["Wasser", "Abfluss", "Steckdose"], "Kühlschrank": ["Steckdose"], "Herd": ["Herdanschluss"]]
    for kind in needs[f.name] ?? [] where !(p.marks ?? []).contains(where: { $0.kind == kind && gap(SIMD2($0.x, $0.z)) < 1.5 }) {
        out.append("\(kind) fehlt im Umkreis von 1,5 m")
    }
    return out
}
struct PlannerView: View {
    @Binding var project: Project
    @Environment(\.dismiss) var dismiss
    @State var lib = library()
    @State var selected: UUID?
    @State var name = ""
    @State var size = ""
    @State var scanning = false
    func add(_ template: Item) {
        var f = template; f.id = UUID()
        if let q = worldPoint(project, CGPoint(x: 180, y: 180)) { f.x = q.x; f.z = q.y }
        project.furniture = (project.furniture ?? []) + [f]; selected = f.id
    }
    var body: some View {
        let o = worldPoint(project, .zero) ?? .zero
        let ux = (worldPoint(project, CGPoint(x: 1, y: 0)) ?? SIMD2(1, 0)) - o
        let uy = (worldPoint(project, CGPoint(x: 0, y: 1)) ?? SIMD2(0, 1)) - o
        let k = CGFloat(340.0 / 360.0)
        VStack(spacing: 8) {
            HStack { Text("Einrichten").font(.title2.bold()); Spacer(); Button("Fertig") { dismiss() }.bold() }
            ZStack {
                Image(uiImage: planImage(bare, scale: 2)).resizable()
                ForEach(project.shown) { f in
                    piece(f, o: o, ux: ux, uy: uy, k: k)
                }
            }.frame(width: 340, height: 340).coordinateSpace(name: "plan")
            ScrollView(.horizontal) {
                HStack { ForEach(lib) { t in Button("+ \(t.name)") { add(t) }.padding(8).background(.white, in: Capsule())
                    .contextMenu { Button("Aus Sammlung löschen", role: .destructive) {
                        lib.removeAll { $0.id == t.id }
                        UserDefaults.standard.set(try? JSONEncoder().encode(lib), forKey: "lib")
                    } } } }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let i = project.furniture?.firstIndex(where: { $0.id == selected }), let f = project.furniture?[i] {
                        HStack {
                            Text(f.name).bold(); Spacer()
                            Button("Drehen 15°") { project.furniture?[i].angle += .pi / 12 }
                            Button("Entfernen", role: .destructive) { selected = nil; project.furniture?.removeAll { $0.id == f.id } }
                        }
                        Text(dimensionText(f)).font(.footnote)
                        if f.detected == true { Button("Zu „Meine Möbel“ hinzufügen") { keep(f); lib = library() }.disabled(lib.contains { $0.id == f.id }) }
                        let warnings = check(f, project)
                        if warnings.isEmpty { Text("✓ Keine Konflikte erkannt").foregroundStyle(.green) }
                        ForEach(Array(warnings.enumerated()), id: \.offset) { _, w in Text("⚠️ \(w)") }
                    }
                    Button("Möbel mit der Kamera scannen") { scanning = true }.buttonStyle(Primary())
                    Text("Eigenes Möbel").bold()
                    TextField("Name", text: $name).textFieldStyle(.roundedBorder)
                    TextField("Breite x Tiefe x Höhe in cm, z. B. 220x95x85", text: $size).textFieldStyle(.roundedBorder)
                    Button("Speichern und platzieren") {
                        let n = size.lowercased().split(separator: "x").compactMap { Float($0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")) }
                        guard n.count == 3, !name.isEmpty else { return }
                        let t = Item(name: name, w: n[0] / 100, d: n[1] / 100, h: n[2] / 100)
                        lib.append(t); UserDefaults.standard.set(try? JSONEncoder().encode(lib), forKey: "lib")
                        add(t); name = ""; size = ""
                    }.buttonStyle(Primary(fill: ink))
                    needs
                    ForEach(project.measures ?? []) { m in
                        let fits = lib.filter { $0.w <= m.length }.map(\.name).joined(separator: ", ")
                        Text("\(m.name): \(de(m.length)) m. Breite passt: \(fits.isEmpty ? "nichts" : fits)").font(.footnote)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(16).background(sand).foregroundStyle(ink)
        .fullScreenCover(isPresented: $scanning) { ObjectScanView { lib = library() } }
    }
    var bare: Project { var p = project; p.furniture = nil; return p }
    func piece(_ f: Item, o: SIMD2<Float>, ux: SIMD2<Float>, uy: SIMD2<Float>, k: CGFloat) -> some View {
        let d = SIMD2<Float>(f.x, f.z) - o
        let px = CGFloat(simd_dot(d, ux) / simd_length_squared(ux))
        let py = CGFloat(simd_dot(d, uy) / simd_length_squared(uy))
        let scale: CGFloat = k / CGFloat(simd_length(ux))
        let turn = Double(f.angle - atan2(ux.y, ux.x))
        let drag = DragGesture(coordinateSpace: .named("plan")).onChanged { g in
            selected = f.id
            let at = CGPoint(x: g.location.x / k, y: g.location.y / k)
            if let i = project.furniture?.firstIndex(where: { $0.id == f.id }), let q = worldPoint(project, at) {
                project.furniture?[i].x = q.x
                project.furniture?[i].z = q.y
            }
        }.onEnded { _ in
            if let i = project.furniture?.firstIndex(where: { $0.id == f.id }), var item = project.furniture?[i] {
                snap(&item, project.structure.walls)
                project.furniture?[i] = item
            }
        }
        return Rectangle().fill((f.detected == true ? Color.gray : copper).opacity(f.id == selected ? 0.8 : 0.45))
            .overlay(Text(f.name).font(.system(size: 8)))
            .frame(width: CGFloat(f.w) * scale, height: CGFloat(f.d) * scale)
            .rotationEffect(.radians(turn))
            .position(x: px * k, y: py * k)
            .gesture(drag)
            .onTapGesture { selected = f.id }
    }
    var needs: some View {
        let s = project.structure
        func area(_ l: [CapturedRoom.Surface]) -> Float { l.reduce(0) { $0 + $1.dimensions.x * $1.dimensions.y } }
        let wall = max(0, area(s.walls) - area(s.doors) - area(s.windows) - area(s.openings))
        let floor = s.floors.first?.transform.columns.3.y ?? -1.4
        return VStack(alignment: .leading, spacing: 4) {
            Text("Bedarf (circa)").bold()
            Text("Wandfarbe, 2 Anstriche: \(de(wall * 2 / 7, 1)) l bei 7 m²/l")
            Text("Bodenbelag mit 10 % Verschnitt: \(de(project.total * 1.1, 1)) m²")
            ForEach(Array(s.windows.enumerated()), id: \.offset) { i, w in
                Text("Vorhang Fenster \(i + 1): \(de(w.dimensions.x * 2)) m Stoffbreite, \(de(w.transform.columns.3.y + w.dimensions.y / 2 - floor)) m lang")
            }
        }
    }
}
func furnitureNode(_ f: Item, floor: Float) -> SCNNode {
    let holder = SCNNode(); holder.name = f.id.uuidString
    if let file = f.model, let loaded = try? SCNScene(url: URL.documentsDirectory.appending(path: file)) {
        let model = loaded.rootNode.clone(), sized = SCNNode()
        let (lo, hi) = model.boundingBox
                model.position = SCNVector3(-(lo.x + hi.x) / 2, -lo.y, -(lo.z + hi.z) / 2)
        sized.addChildNode(model); sized.scale = SCNVector3(f.w / max(hi.x - lo.x, 0.001), f.h / max(hi.y - lo.y, 0.001), f.d / max(hi.z - lo.z, 0.001)); holder.addChildNode(sized)
    } else {
        let box = SCNNode(geometry: SCNBox(width: CGFloat(f.w), height: CGFloat(f.h), length: CGFloat(f.d), chamferRadius: 0.03))
        box.geometry?.firstMaterial?.diffuse.contents = f.detected == true ? UIColor.gray : copperUI
        box.position.y = f.h / 2; holder.addChildNode(box)
    }
    holder.position = SCNVector3(f.x, floor + (f.lift ?? 0), f.z); holder.eulerAngles.y = -f.angle
    return holder
}
struct CameraGuard: ViewModifier {
    @State var denied = false
    func body(content: Content) -> some View {
        content.task { denied = !(await AVCaptureDevice.requestAccess(for: .video)) }
            .alert("Kamera nicht erlaubt", isPresented: $denied) {
                Button("Einstellungen öffnen") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                Button("Später", role: .cancel) {}
            } message: { Text("Ohne Kamera kann die App nicht scannen oder messen.") }
    }
}
struct Backup: Codable { var projects: [Project]; var maps: [String: Data]; var library: [Item]; var models: [String: Data]? = nil }
func makeBackup() throws -> URL {
    let projects = loadProjects()
    var maps: [String: Data] = [:]
    for p in projects { maps[p.id.uuidString] = try? Data(contentsOf: p.url("map")) }
    let url = URL.documentsDirectory.appending(path: "Sicherung.wohnscan")
    var models: [String: Data] = [:]
    for file in library().compactMap(\.model) { models[file] = try? Data(contentsOf: URL.documentsDirectory.appending(path: file)) }
    try JSONEncoder().encode(Backup(projects: projects, maps: maps, library: library(), models: models)).write(to: url, options: .atomic)
    return url
}
// Vorhandene Objekte bleiben unangetastet, nur fehlende kommen dazu
func restore(_ url: URL) throws -> Int {
    let access = url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    let backup = try JSONDecoder().decode(Backup.self, from: Data(contentsOf: url))
    var count = 0
    for p in backup.projects where !FileManager.default.fileExists(atPath: p.url("json").path) {
        try backup.maps[p.id.uuidString]?.write(to: p.url("map"))
        try p.structure.export(to: p.url("usdz"))
        try writePDF(p)
        try JSONEncoder().encode(p).write(to: p.url("json"))
        count += 1
    }
    for (file, data) in backup.models ?? [:] {
        try data.write(to: URL.documentsDirectory.appending(path: URL(filePath: file).lastPathComponent))
    }
    let known = UserDefaults.standard.data(forKey: "lib") == nil ? [] : library()
    let extra = backup.library.filter { item in !known.contains { $0.id == item.id } }
    UserDefaults.standard.set(try JSONEncoder().encode(known + extra), forKey: "lib")
    return count
}
struct BackupView: View {
    let changed: () -> Void
    @State var file: URL?
    @State var importing = false
    @State var info = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Datensicherung").font(.headline)
            Button("Sicherung erstellen") {
                do { file = try makeBackup(); info = "Bereit. Speichere sie außerhalb der App." }
                catch { info = error.localizedDescription }
            }
            if let file { ShareLink("Sicherung in Dateien speichern", item: file) }
            Button("Sicherung einspielen") { importing = true }
            Text(info).font(.footnote)
        }
        .frame(maxWidth: .infinity, alignment: .leading).modifier(Card()).foregroundStyle(ink)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            do { info = "\(try restore(result.get())) Objekt(e) wiederhergestellt"; changed() }
            catch { info = "Fehlgeschlagen: \(error.localizedDescription)" }
        }
    }
}

struct IntroView: View {
    let done: () -> Void
    @State var page = 0
    let pages = [("viewfinder", "Scannen", "Licht an, Türen auf und Raum für Raum langsam abgehen."),
                 ("sofa", "Einrichten", "Scanne deine Möbel einmal und probiere sie in jeder Wohnung aus."),
                 ("ruler", "Prüfen", "Miss nach und markiere Steckdosen und Anschlüsse. Alle Maße sind Näherungen.")]
    var body: some View {
        VStack(spacing: 24) {
            HStack { Spacer(); Button("Überspringen", action: done) }
            Spacer()
            Image(systemName: pages[page].0).font(.system(size: 72, weight: .light)).foregroundStyle(copper)
            Text(pages[page].1).font(.system(size: 34, weight: .bold, design: .serif))
            Text(pages[page].2).font(.title3).multilineTextAlignment(.center)
            Spacer()
            HStack { ForEach(pages.indices, id: \.self) { Capsule().fill($0 == page ? copper : .white.opacity(0.3)).frame(height: 4) } }
            Button(page == pages.count - 1 ? "Los geht’s" : "Weiter") {
                if page == pages.count - 1 { done() } else { withAnimation { page += 1 } }
            }.buttonStyle(Primary())
        }
        .padding(28).foregroundStyle(.white).background(ink.ignoresSafeArea())
    }
}

// Dreht parallel zur Wand und schiebt bündig, wenn weniger als 20 cm fehlen
func snap(_ f: inout Item, _ walls: [CapturedRoom.Surface]) {
    for wall in walls {
        let (a, b) = flat(wall), e = simd_normalize(b - a), c = SIMD2<Float>(f.x, f.z)
        var n = SIMD2<Float>(-e.y, e.x)
        var distance = simd_dot(c - a, n)
        if distance < 0 { n = -n; distance = -distance }
        let along = simd_dot(c - a, e)
        if along < 0 || along > simd_distance(a, b) { continue }
        let base = atan2(e.y, e.x), quarter = ((f.angle - base) / (.pi / 2)).rounded()
        let half = Int(quarter) % 2 == 0 ? f.d / 2 : f.w / 2
        let gap = distance - half - 0.03
        if gap < 0.2 && gap > -0.3 {
            f.angle = base + quarter * .pi / 2
            f.x -= n.x * gap; f.z -= n.y * gap
        }
    }
}
// MARK: 3D-Studio. wischen = schauen, halten = Möbel nehmen, tippen = auswählen
final class Stage: NSObject, ObservableObject {
    let view = SCNView()
    private let orbit = SCNNode(), walker = SCNNode()   // getrennte Kameras, kein Übersprechen
    private let look = UIPanGestureRecognizer(), zoom = UIPinchGestureRecognizer()
    @Published var items: [Item] = []
    @Published var measures: [Measure] = []
    @Published var selected: UUID?
    @Published var walking = false
    @Published var from: SIMD3<Float>?
    @Published var tool: String?          // "Messen" oder Art der Markierung
    @Published var marks: [Mark] = []
    @Published var chosenMark: UUID?
    private let overlay = SCNNode()
    private var end: (id: UUID, first: Bool)?
    @Published var info = ""
    private var walls: [CapturedRoom.Surface] = []
    private var floor: Float = -1.4
    private var center = SIMD3<Float>(0, 0, 0), eye = SIMD3<Float>(0, 0, 0)
    private var yaw: Float = 0, pitch: Float = 0
    private var held: UUID?
    private var grab = SIMD2<Float>(0, 0)

    func load(_ p: Project) {
        guard view.scene == nil else { return }
        walls = p.structure.walls; items = p.shown; measures = p.measures ?? []; marks = p.marks ?? []
        floor = p.structure.floors.first?.transform.columns.3.y ?? -1.4
        var sum = SIMD3<Float>(0, 0, 0)
        for w in walls { sum += SIMD3(w.transform.columns.3.x, floor + 1, w.transform.columns.3.z) }
        if !walls.isEmpty { center = sum / Float(walls.count) }
        eye = SIMD3(p.rooms.first?.x ?? center.x, floor + 1.6, p.rooms.first?.z ?? center.z)

        let scene = makeScene(p.structure)
        for f in items { scene.rootNode.addChildNode(furnitureNode(f, floor: floor)) }
        orbit.camera = SCNCamera()
        orbit.simdPosition = center + SIMD3(0, 7, 7); orbit.simdLook(at: center)
        walker.camera = SCNCamera(); walker.camera?.zNear = 0.05; walker.camera?.fieldOfView = 80
        scene.rootNode.addChildNode(orbit); scene.rootNode.addChildNode(walker)
        view.scene = scene; view.autoenablesDefaultLighting = true
        view.pointOfView = orbit
        scene.rootNode.addChildNode(overlay); redraw()

        look.maximumNumberOfTouches = 1
        look.addTarget(self, action: #selector(turn)); zoom.addTarget(self, action: #selector(pinch))
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(carry))
        hold.minimumPressDuration = 0.3
        for g in [look, zoom, hold, UITapGestureRecognizer(target: self, action: #selector(tap))] { view.addGestureRecognizer(g) }
        cameraMode()
    }
    // Übersicht nutzt Apples Steuerung wie die 3D-Vorschau, Begehen die eigene
    private func cameraMode() {
        look.isEnabled = walking; zoom.isEnabled = walking
        view.allowsCameraControl = !walking
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.defaultCameraController.target = SCNVector3(center.x, center.y, center.z)
    }
    func setWalking(_ on: Bool) {
        walking = on
        view.allowsCameraControl = false
        view.pointOfView = on ? walker : orbit
        if on { aim() }
        cameraMode()
    }
    private func aim() {
        walker.simdPosition = eye
        walker.eulerAngles = SCNVector3(pitch, yaw, 0)
    }
    func step(_ stick: CGSize) {
        guard walking, stick != .zero else { return }
        let side = Float(stick.width) / 1100, ahead = Float(-stick.height) / 1100
        eye.x += cos(yaw) * side - sin(yaw) * ahead
        eye.z += -sin(yaw) * side - cos(yaw) * ahead
        aim()
    }
    @objc private func turn(_ g: UIPanGestureRecognizer) {
        let move = g.translation(in: view); g.setTranslation(.zero, in: view)
        yaw += Float(move.x) * 0.005
        pitch = min(max(pitch + Float(move.y) * 0.004, -1.1), 1.1)
        aim()
    }
    @objc private func pinch(_ g: UIPinchGestureRecognizer) {
        let now = walker.camera?.fieldOfView ?? 80
        walker.camera?.fieldOfView = min(max(now / g.scale, 35), 110)
        g.scale = 1
    }
    private func furniture(at p: CGPoint) -> UUID? {
        for hit in view.hitTest(p, options: [.searchMode: SCNHitTestSearchMode.all.rawValue]) {
            var node: SCNNode? = hit.node
            while let n = node {
                if let id = UUID(uuidString: n.name ?? ""), items.contains(where: { $0.id == id }) { return id }
                node = n.parent
            }
        }
        return nil
    }
    // Schnittpunkt des Fingers mit der Ebene, auf der das Möbel steht
    private func point(_ p: CGPoint, height: Float) -> SIMD2<Float>? {
        let a = view.unprojectPoint(SCNVector3(Float(p.x), Float(p.y), 0))
        let b = view.unprojectPoint(SCNVector3(Float(p.x), Float(p.y), 1))
        let t = (height - Float(a.y)) / (Float(b.y) - Float(a.y))
        guard t > 0, t < 1 else { return nil }
        return SIMD2(Float(a.x) + (Float(b.x) - Float(a.x)) * t, Float(a.z) + (Float(b.z) - Float(a.z)) * t)
    }
    // Ändert Werte und verschiebt nur den vorhandenen Knoten (kein Neuladen des Modells)
    func update(_ id: UUID, _ edit: (inout Item) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        edit(&items[i])
        let f = items[i]
        let node = view.scene?.rootNode.childNode(withName: id.uuidString, recursively: false)
        node?.position = SCNVector3(f.x, floor + (f.lift ?? 0), f.z)
        node?.eulerAngles.y = -f.angle
    }
    @objc private func carry(_ g: UILongPressGestureRecognizer) {
        let p = g.location(in: view)
        switch g.state {
        case .began:
            if tool == "Messen" {
                guard let found = endpoint(near: p) else { return }
                end = found
            } else {
                guard tool == nil, let id = furniture(at: p), let f = items.first(where: { $0.id == id }),
                      let q = point(p, height: floor + (f.lift ?? 0)) else { return }
                held = id; selected = id; grab = SIMD2(f.x, f.z) - q
            }
            view.allowsCameraControl = false; look.isEnabled = false
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .changed:
            if let end, let target = surface(p), let i = measures.firstIndex(where: { $0.id == end.id }) {
                let value = [target.x, target.y, target.z]
                if end.first { measures[i].a = value } else { measures[i].b = value }
                if let a = vector(measures[i].a), let b = vector(measures[i].b) { measures[i].length = simd_distance(a, b) }
                redraw()
            }
            guard let id = held, let f = items.first(where: { $0.id == id }),
                  let q = point(p, height: floor + (f.lift ?? 0)) else { return }
            let target = q + grab
            if simd_distance(target, SIMD2(f.x, f.z)) < 1.5 { update(id) { $0.x = target.x; $0.z = target.y } }
        default:
            if let id = held { update(id) { snap(&$0, walls) } }
            held = nil; end = nil; cameraMode()
        }
    }
    @objc private func tap(_ g: UITapGestureRecognizer) {
        let p = g.location(in: view)
        guard let tool else { selected = furniture(at: p); return }
        if tool != "Messen", let near = marks.first(where: { screenDistance(SIMD3($0.x, $0.y, $0.z), p) < 30 }) {
            chosenMark = near.id; redraw(); return
        }
        guard let hit = surface(p) else { info = "Tippe auf Wand, Boden oder Möbel."; return }
        if tool != "Messen" {
            marks.append(Mark(kind: tool, x: hit.x, y: hit.y, z: hit.z))
            info = "\(tool) gesetzt, Höhe \(de(hit.y - floor)) m"
        } else if let a = from {
            let length = simd_distance(a, hit)
            measures.append(Measure(name: "Maß \(measures.count + 1)", length: length, a: [a.x, a.y, a.z], b: [hit.x, hit.y, hit.z]))
            from = nil; info = "\(de(length)) m. Punkte halten, um sie zu ziehen."
        } else {
            from = hit; info = "Jetzt den Endpunkt antippen."
        }
        redraw()
    }
    private func vector(_ v: [Float]?) -> SIMD3<Float>? {
        guard let v, v.count == 3 else { return nil }
        return SIMD3(v[0], v[1], v[2])
    }
    private func screenDistance(_ w: SIMD3<Float>, _ p: CGPoint) -> CGFloat {
        let s = view.projectPoint(SCNVector3(w.x, w.y, w.z))
        return hypot(CGFloat(s.x) - p.x, CGFloat(s.y) - p.y)
    }
    private func endpoint(near p: CGPoint) -> (id: UUID, first: Bool)? {
        for m in measures {
            if let a = vector(m.a), screenDistance(a, p) < 40 { return (m.id, true) }
            if let b = vector(m.b), screenDistance(b, p) < 40 { return (m.id, false) }
        }
        return nil
    }
    // Ecken von Wänden und Möbeln zum Einrasten
    private func corners() -> [SIMD3<Float>] {
        var result: [SIMD3<Float>] = []
        for w in walls {
            for x in [-w.dimensions.x / 2, w.dimensions.x / 2] {
                for y in [-w.dimensions.y / 2, w.dimensions.y / 2] {
                    let c = w.transform * SIMD4<Float>(x, y, 0, 1)
                    result.append(SIMD3(c.x, c.y, c.z))
                }
            }
        }
        for f in items {
            let u = SIMD2<Float>(cos(f.angle), sin(f.angle)) * (f.w / 2), v = SIMD2<Float>(-sin(f.angle), cos(f.angle)) * (f.d / 2)
            let low: Float = floor + (f.lift ?? 0)
            for q in [u + v, u - v, v - u, -u - v] {
                result.append(SIMD3(f.x + q.x, low, f.z + q.y))
                result.append(SIMD3(f.x + q.x, low + f.h, f.z + q.y))
            }
        }
        return result
    }
    private func surface(_ p: CGPoint) -> SIMD3<Float>? {
        let hits = view.hitTest(p, options: [.searchMode: SCNHitTestSearchMode.all.rawValue])
        guard let hit = hits.first(where: { $0.node.parent !== overlay && !($0.node.geometry is SCNText) }) else { return nil }
        let c = hit.worldCoordinates
        let point = SIMD3<Float>(Float(c.x), Float(c.y), Float(c.z))
        let near = corners().min { simd_distance($0, point) < simd_distance($1, point) }
        if let near, simd_distance(near, point) < 0.12 { return near }
        return point
    }
    func redraw() {
        overlay.childNodes.forEach { $0.removeFromParentNode() }
        func ball(_ p: SIMD3<Float>, _ color: UIColor, _ radius: CGFloat = 0.04) {
            let n = SCNNode(geometry: SCNSphere(radius: radius))
            n.geometry?.firstMaterial?.diffuse.contents = color
            n.simdPosition = p; overlay.addChildNode(n)
        }
        func caption(_ text: String, _ p: SIMD3<Float>) {
            let t = SCNText(string: text, extrusionDepth: 0)
            t.font = .boldSystemFont(ofSize: 14); t.firstMaterial?.diffuse.contents = UIColor.systemTeal
            let n = SCNNode(geometry: t)
            n.scale = SCNVector3(0.01, 0.01, 0.01); n.simdPosition = p + SIMD3(0, 0.05, 0)
            n.constraints = [SCNBillboardConstraint()]; overlay.addChildNode(n)
        }
        for m in measures {
            guard let a = vector(m.a), let b = vector(m.b), m.length > 0.01 else { continue }
            ball(a, .systemTeal); ball(b, .systemTeal)
            let line = SCNCylinder(radius: 0.01, height: CGFloat(m.length))
            line.firstMaterial?.diffuse.contents = UIColor.systemTeal
            let n = SCNNode(geometry: line)
            n.simdPosition = (a + b) / 2
            n.simdOrientation = simd_quatf(from: SIMD3(0, 1, 0), to: simd_normalize(b - a))
            overlay.addChildNode(n)
            caption("\(de(m.length)) m", (a + b) / 2)
        }
        if let from { ball(from, .systemTeal) }
        for m in marks {
            let p = SIMD3<Float>(m.x, m.y, m.z)
            ball(p, m.id == chosenMark ? .systemRed : .systemOrange, 0.06); caption(m.kind, p)
        }
    }
    func topView() {
        setWalking(false)
        orbit.simdPosition = center + SIMD3(0, 12, 0.01); orbit.simdLook(at: center)
        view.pointOfView = orbit
    }
    func add(_ template: Item) {
        var f = template; f.id = UUID(); f.lift = nil
        f.x = walking ? eye.x - sin(yaw) * 1.8 : center.x
        f.z = walking ? eye.z - cos(yaw) * 1.8 : center.z
        items.append(f); selected = f.id
        view.scene?.rootNode.addChildNode(furnitureNode(f, floor: floor))
    }
    func remove(_ id: UUID) {
        view.scene?.rootNode.childNode(withName: id.uuidString, recursively: false)?.removeFromParentNode()
        items.removeAll { $0.id == id }; selected = nil
    }
}
struct SCNHost: UIViewRepresentable {
    let view: SCNView
    func makeUIView(context: Context) -> SCNView { view }
    func updateUIView(_ v: SCNView, context: Context) {}
}
struct Chip: ButtonStyle {
    var active = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.bold()).padding(.horizontal, 16).frame(minHeight: 44)
            .foregroundStyle(active ? .white : ink).background(active ? ink : sand, in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
struct StudioView: View {
    @Binding var project: Project
    var startMeasuring = false
    @State var listing = false
    @Environment(\.dismiss) var dismiss
    @StateObject var stage = Stage()
    @State var stick = CGSize.zero
    @State var scanning = false
    @State var lib = library()
    let tick = Timer.publish(every: 1.0 / 30, on: .main, in: .common).autoconnect()
    var chosen: Item? { stage.items.first { $0.id == stage.selected } }

    var body: some View {
        ZStack {
            SCNHost(view: stage.view).ignoresSafeArea()
            VStack(spacing: 12) {
                HStack {
                    Button("Fertig") {
                        let hidden = (project.furniture ?? []).filter { old in !project.shown.contains { $0.id == old.id } }
                        project.furniture = stage.items + hidden; project.measures = stage.measures; project.marks = stage.marks; dismiss()
                    }.buttonStyle(Chip())
                    Spacer()
                    Button("Übersicht") { stage.setWalking(false) }.buttonStyle(Chip(active: !stage.walking))
                    Button("Oben") { stage.topView() }.buttonStyle(Chip())
                    Button("Begehen") { stage.setWalking(true) }.buttonStyle(Chip(active: stage.walking))
                }
                Spacer()
                if stage.walking { HStack { Spacer(); joystick } }
                if stage.tool != nil { toolPanel } else if let f = chosen { panel(f) } else { toolbar }
            }.padding().foregroundStyle(ink)
        }
        .onAppear { stage.load(project); if startMeasuring { stage.tool = "Messen" } }
        .onReceive(tick) { _ in stage.step(stick) }
        .fullScreenCover(isPresented: $scanning) { ObjectScanView { lib = library() } }
        .sheet(isPresented: $listing, onDismiss: { stage.redraw() }) { MeasureList(stage: stage).presentationDetents([.medium, .large]) }
    }
    var joystick: some View {
        Circle().fill(sand.opacity(0.85)).frame(width: 110, height: 110)
            .overlay(Circle().fill(ink).frame(width: 46, height: 46).offset(stick))
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let x = g.location.x - 55, y = g.location.y - 55
                let k = min(1, 45 / max(hypot(x, y), 1))
                stick = CGSize(width: x * k, height: y * k)
            }.onEnded { _ in stick = .zero })
    }
    var toolbar: some View {
        VStack(spacing: 8) {
            if !stage.items.isEmpty {
                Text("Möbel gedrückt halten zum Verschieben").font(.footnote).padding(8).background(sand, in: Capsule())
            }
            HStack {
                Menu {
                    ForEach(lib) { t in Button(t.name) { stage.add(t) } }
                    Button("Neues Möbel scannen", systemImage: "camera") { scanning = true }
                } label: { Label("Möbel", systemImage: "plus") }.buttonStyle(Chip())
                Button { stage.selected = nil; stage.tool = "Messen" } label: { Label("Messen", systemImage: "ruler") }.buttonStyle(Chip())
                Menu {
                    ForEach(["Steckdose", "Schalter", "Wasser", "Abfluss", "Herdanschluss"], id: \.self) { kind in
                        Button(kind) { stage.selected = nil; stage.tool = kind; stage.info = "Tippe auf die Stelle: \(kind)" }
                    }
                } label: { Label("Anschluss", systemImage: "powerplug") }.buttonStyle(Chip())
            }
        }
    }
    var toolPanel: some View {
        VStack(spacing: 8) {
            Text(stage.info.isEmpty ? "Tippe Start und Ende an." : stage.info).padding(8).background(sand, in: Capsule())
            HStack {
                Button("Schließen") {
                    stage.tool = nil; stage.from = nil; stage.info = ""; stage.chosenMark = nil; stage.redraw()
                }.buttonStyle(Chip())
                Button("Liste") { listing = true }.buttonStyle(Chip())
                if let id = stage.chosenMark {
                    Button("Markierung löschen") { stage.marks.removeAll { $0.id == id }; stage.chosenMark = nil; stage.redraw() }
                        .buttonStyle(Chip(active: true))
                }
            }
        }
    }
    func panel(_ f: Item) -> some View {
        let height = Binding<Float>(get: { f.lift ?? 0 }, set: { value in stage.update(f.id) { $0.lift = value } })
        return VStack(spacing: 10) {
            HStack {
                Text(f.name).font(.headline)
                Spacer()
                Button { stage.selected = nil } label: { Image(systemName: "xmark") }.frame(width: 44, height: 44)
            }
            HStack {
                Button("↺ 15°") { stage.update(f.id) { $0.angle -= .pi / 12 } }.buttonStyle(Chip(active: true))
                Button("↻ 15°") { stage.update(f.id) { $0.angle += .pi / 12 } }.buttonStyle(Chip(active: true))
                Spacer()
                Button("Entfernen", role: .destructive) { stage.remove(f.id) }
            }
            HStack {
                Text("Höhe \(de(f.lift ?? 0)) m").monospacedDigit()
                Slider(value: height, in: 0...2.5, step: 0.05)
            }
            Text(dimensionText(f)).font(.footnote)
            if f.detected == true { Button("Zu „Meine Möbel“ hinzufügen") { keep(f); lib = library() }.disabled(lib.contains { $0.id == f.id }) }
        }.padding(14).background(sand, in: RoundedRectangle(cornerRadius: 18))
    }
}

func keep(_ f: Item) {
    var item = f; item.detected = nil
    saveLibrary(library().filter { $0.id != f.id } + [item])
}
func germanName(_ c: CapturedRoom.Object.Category) -> String {
    switch c {
    case .storage: return "Schrank"
    case .refrigerator: return "Kühlschrank"
    case .stove: return "Herd"
    case .bed: return "Bett"
    case .sink: return "Spüle"
    case .washerDryer: return "Waschmaschine"
    case .toilet: return "WC"
    case .bathtub: return "Badewanne"
    case .oven: return "Backofen"
    case .dishwasher: return "Spülmaschine"
    case .table: return "Tisch"
    case .sofa: return "Sofa"
    case .chair: return "Stuhl"
    case .fireplace: return "Kamin"
    case .television: return "Fernseher"
    case .stairs: return "Treppe"
    @unknown default: return "Möbel"
    }
}
struct MeasureList: View {
    @ObservedObject var stage: Stage
    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Text("Maße und Anschlüsse").font(.headline)
                ForEach($stage.measures) { $m in
                    HStack {
                        TextField("Name", text: $m.name).textFieldStyle(.roundedBorder)
                        Text("\(de(m.length)) m").monospacedDigit()
                        Button("Löschen", role: .destructive) { stage.measures.removeAll { $0.id == m.id } }
                    }
                }
                ForEach(stage.marks) { m in
                    HStack {
                        Text(m.kind); Spacer()
                        Button("Löschen", role: .destructive) { stage.marks.removeAll { $0.id == m.id } }
                    }
                }
            }.padding(16)
        }.background(sand).foregroundStyle(ink)
    }
}
