// Eigene Datei: RealityKit kennt selbst einen Typ "Scene", der sonst mit SwiftUI kollidiert
import SwiftUI
import RealityKit

struct ObjectScanView: View {
    let done: () -> Void
    @Environment(\.dismiss) var dismiss
    @State var session: ObjectCaptureSession?
    @State var name = ""
    @State var status = "Gib dem Möbel zuerst einen Namen."
    @State var processing = false
    @State var images = URL.temporaryDirectory.appending(path: UUID().uuidString)

    func start() {
        guard ObjectCaptureSession.isSupported else { status = "Dieses Gerät unterstützt den Objektscan nicht."; return }
        do {
            images = URL.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
            let s = ObjectCaptureSession()
            s.start(imagesDirectory: images)
            session = s
            status = "Richte den Punkt auf das Möbel."
        } catch { status = error.localizedDescription }
    }

    @MainActor func build() async {
        session = nil   // Kamera freigeben, bevor gerechnet wird
        processing = true
        defer { processing = false; try? FileManager.default.removeItem(at: images) }
        do {
            let file = "moebel-\(UUID().uuidString).usdz"
            let url = URL.documentsDirectory.appending(path: file)
            let photo = try PhotogrammetrySession(input: images)
            try photo.process(requests: [.modelFile(url: url)])
            for try await output in photo.outputs {
                if case .requestProgress(_, let part) = output { status = "Modell wird berechnet: \(Int(part * 100)) %" }
                if case .requestError(_, let error) = output { throw error }
                if case .processingComplete = output { break }
            }
            let size = try Entity.load(contentsOf: url).visualBounds(relativeTo: nil).extents
            let item = Item(name: name, w: size.x, d: size.z, h: size.y, model: file)
            UserDefaults.standard.set(try JSONEncoder().encode(library() + [item]), forKey: "lib")
            done(); dismiss()
        } catch { status = "Fehlgeschlagen: \(error.localizedDescription)" }
    }

    var body: some View {
        ZStack {
            if let session { ObjectCaptureView(session: session).ignoresSafeArea() } else { sand.ignoresSafeArea() }
            VStack(spacing: 12) {
                HStack {
                    Button("Abbrechen") { session?.cancel(); dismiss() }.bold().disabled(processing)
                        .padding(10).background(sand, in: Capsule())
                    Spacer()
                }
                Text(status).padding(10).background(sand, in: RoundedRectangle(cornerRadius: 12))
                Spacer()
                if processing { ProgressView() }
                else if let session { controls(session) }
                else {
                    TextField("z. B. Graues Sofa", text: $name).padding(14).background(.white, in: RoundedRectangle(cornerRadius: 12))
                    Button("Scan starten") { start() }.buttonStyle(Primary())
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }.padding().foregroundStyle(ink)
        }
        .onChange(of: session?.state == .completed) { _, finished in
            if finished { Task { await build() } }
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    @ViewBuilder func controls(_ s: ObjectCaptureSession) -> some View {
        switch s.state {
        case .ready:
            Button("Möbel erfassen") {
                if !s.startDetecting() { status = "Nicht erkannt. Mehr Licht oder anderer Abstand." }
            }.buttonStyle(Primary())
        case .detecting:
            Button("Rahmen passt, Aufnahme starten") {
                s.startCapturing(); status = "Geh langsam einmal rundherum, auf zwei Höhen."
            }.buttonStyle(Primary())
        case .capturing:
            Button(s.userCompletedScanPass ? "Fertig" : "Fertig (Runde noch unvollständig)") { s.finish() }
                .buttonStyle(Primary())
        case .failed(let error):
            Text(error.localizedDescription).padding().background(sand)
            Button("Neu versuchen") { session = nil }.buttonStyle(Primary())
        default:
            ProgressView()
        }
    }
}
