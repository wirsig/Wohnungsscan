import SwiftUI
import RoomPlan   // alles Apple-Frameworks, keine Pakete nötig
import ARKit
import SceneKit
import simd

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
struct Room: Codable, Identifiable { var id = UUID(); var name: String; var area: Float; var height: Float }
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
func drawPlan(_ s: CapturedStructure, in rect: CGRect) {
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
    for w in s.walls where w.dimensions.x > 0.6 {
        let a = map(ends(w).0), b = map(ends(w).1)
        let text = de(w.dimensions.x) as NSString, t = text.size(withAttributes: font)
        text.draw(at: CGPoint(x: (a.x + b.x - t.width) / 2, y: (a.y + b.y - t.height) / 2), withAttributes: font)
    }
}
func planImage(_ s: CapturedStructure) -> UIImage {
    let r = CGRect(x: 0, y: 0, width: 360, height: 360)
    let format = UIGraphicsImageRendererFormat(); format.scale = 4
    return UIGraphicsImageRenderer(size: r.size, format: format).image { _ in
        UIColor.white.setFill(); UIRectFill(r); drawPlan(s, in: r)
    }
}
func writePDF(_ p: Project) throws {
    let page = CGRect(x: 0, y: 0, width: 595, height: 842)
    try UIGraphicsPDFRenderer(bounds: page).writePDF(to: p.url("pdf")) { ctx in
        func text(_ s: String, _ y: CGFloat, _ size: CGFloat = 11, x: CGFloat = 40) {
            (s as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: UIFont.systemFont(ofSize: size)])
        }
        ctx.beginPage()
        text(p.title, 36, 22)
        text("Aufmaß vom \(p.date.formatted(date: .numeric, time: .omitted))", 66)
        drawPlan(p.structure, in: CGRect(x: 40, y: 90, width: 515, height: 460))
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
    @Published var name = "Wohnzimmer"
    @Published var error: String?

    override init() { super.init() }
    required init?(coder: NSCoder) { super.init() }
    func encode(with coder: NSCoder) {}

    func start() { error = nil; scanning = true; view.captureSession.run(configuration: .init()) }
    func finishRoom() { busy = true; view.captureSession.stop(pauseARSession: false) }
    func cancel() { discard = true; if scanning { view.captureSession.stop() }; ar.pause() }
    func captureView(shouldPresent data: CapturedRoomData, error: Error?) -> Bool { !discard }
    func captureView(didPresent room: CapturedRoom, error: Error?) {
        busy = false; scanning = false
        if let error { self.error = error.localizedDescription; return }
        captured.append(room)
        rooms.append(Room(name: name, area: floorArea(room), height: room.walls.map(\.dimensions.y).max() ?? 0))
    }
    @MainActor func save(title: String) async -> Bool {
        busy = true; defer { busy = false }
        do {
            let s = try await StructureBuilder(options: [.beautifyObjects]).capturedStructure(from: captured)
            let p = Project(title: title, rooms: rooms, structure: s)
            try s.export(to: p.url("usdz"))
            try writePDF(p)
            try JSONEncoder().encode(p).write(to: p.url("json"))
            ar.pause(); return true
        } catch { self.error = "Speichern fehlgeschlagen: \(error.localizedDescription)"; return false }
    }
}
struct CaptureView: UIViewRepresentable {
    let scanner: Scanner
    func makeUIView(context: Context) -> RoomCaptureView { scanner.view }
    func updateUIView(_ v: RoomCaptureView, context: Context) {}
}

// MARK: Oberflächen
struct HomeView: View {
    @State var projects = loadProjects()
    @State var title = ""
    @State var scanning = false
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Aufmaß").font(.system(size: 40, weight: .bold, design: .serif)).foregroundStyle(ink)
                    TextField("Adresse des Objekts", text: $title)
                        .padding(16).background(.white, in: RoundedRectangle(cornerRadius: 14))
                    Button("Wohnung scannen") { scanning = true }
                        .buttonStyle(Primary())
                        .disabled(title.isEmpty || !RoomCaptureSession.isSupported)
                        .opacity(title.isEmpty ? 0.5 : 1)
                    ForEach(projects) { p in
                        NavigationLink { DetailView(project: p) } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(p.title).font(.headline)
                                    Text("\(p.rooms.count) Räume · \(p.date.formatted(date: .numeric, time: .omitted))").font(.caption)
                                }
                                Spacer()
                                Text("\(de(p.total, 1)) m²").font(.title3.bold()).foregroundStyle(copper)
                            }
                            .foregroundStyle(ink).padding(16).background(.white, in: RoundedRectangle(cornerRadius: 14))
                        }
                        .contextMenu {
                            Button("Objekt löschen", role: .destructive) {
                                for e in ["json", "pdf", "usdz"] { try? FileManager.default.removeItem(at: p.url(e)) }
                                projects = loadProjects()
                            }
                        }
                    }
                }.padding(20)
            }.background(sand)
        }
        .tint(ink)
        .fullScreenCover(isPresented: $scanning, onDismiss: { projects = loadProjects() }) { ScanView(title: title) }
    }
}
struct ScanView: View {
    let title: String
    @Environment(\.dismiss) var dismiss
    @StateObject var scanner = Scanner()
    @State var confirmCancel = false
    let names = ["Wohnzimmer", "Küche", "Schlafzimmer", "Bad", "Flur", "Kinderzimmer", "Büro", "WC", "Abstellraum", "Balkon"]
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
                Spacer()
                VStack(spacing: 10) {
                    if let e = scanner.error { Text(e).foregroundStyle(.red) }
                    if scanner.busy { ProgressView("Wird berechnet …") }
                    else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(names, id: \.self) { n in
                                    Button(n) { scanner.name = n }
                                        .padding(.horizontal, 12).padding(.vertical, 8)
                                        .foregroundStyle(scanner.name == n ? .white : ink)
                                        .background(scanner.name == n ? ink : .white, in: Capsule())
                                }
                            }
                        }
                        if scanner.scanning {
                            Button("\(scanner.name) fertig") { scanner.finishRoom() }.buttonStyle(Primary())
                        } else {
                            Button("\(scanner.name) scannen") { scanner.start() }.buttonStyle(Primary())
                            if !scanner.rooms.isEmpty {
                                Button("Wohnung abschließen") { Task { if await scanner.save(title: title) { dismiss() } } }
                                    .buttonStyle(Primary(fill: ink))
                            }
                        }
                    }
                }.padding(14).background(sand, in: RoundedRectangle(cornerRadius: 20))
            }.padding()
        }
        .confirmationDialog("Scan verwerfen?", isPresented: $confirmCancel) {
            Button("Verwerfen", role: .destructive) { scanner.cancel(); dismiss() }
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }
}
struct DetailView: View {
    let project: Project
    @State var threeD = false
    @State var scene: SCNScene?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("\(de(project.total, 1)) m²").font(.system(size: 44, weight: .bold, design: .serif))
                HStack {
                    Button("Grundriss") { threeD = false }.buttonStyle(Primary(fill: threeD ? .gray : ink))
                    Button("3D") { threeD = true }.buttonStyle(Primary(fill: threeD ? ink : .gray))
                }
                Group {
                    if threeD { SceneView(scene: scene, options: [.allowsCameraControl, .autoenablesDefaultLighting]) }
                    else { Image(uiImage: planImage(project.structure)).resizable().scaledToFit() }
                }.frame(maxWidth: .infinity).frame(height: 350).background(.white)
                ForEach(project.rooms) { r in
                    HStack { Text(r.name); Spacer(); Text("\(de(r.area, 1)) m² · \(de(r.height)) m hoch") }
                    Divider()
                }
                ShareLink(item: project.url("pdf")) { Text("Exposé-PDF teilen") }.buttonStyle(Primary())
                ShareLink(item: project.url("usdz")) { Text("3D-Modell teilen") }.buttonStyle(Primary(fill: ink))
            }.padding(20).foregroundStyle(ink)
        }
        .background(sand).navigationTitle(project.title)
        .onAppear { scene = try? SCNScene(url: project.url("usdz")) }
    }
}