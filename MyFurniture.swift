import SwiftUI
import SceneKit

func saveLibrary(_ items: [Item]) {
    UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: "lib")
}
func dimensionText(_ f: Item) -> String { "B \(de(f.w)) × T \(de(f.d)) × H \(de(f.h)) m" }
func preview(_ f: Item) -> SCNScene {
    var item = f; item.x = 0; item.z = 0; item.angle = 0; item.lift = nil
    let scene = SCNScene()
    scene.rootNode.addChildNode(furnitureNode(item, floor: 0))
    let camera = SCNNode(); camera.camera = SCNCamera()
    let far = max(f.w, f.d, f.h) * 1.7 + 0.5
    camera.simdPosition = SIMD3(far * 0.7, f.h / 2 + far * 0.5, far)
    camera.simdLook(at: SIMD3(0, f.h / 2, 0))
    scene.rootNode.addChildNode(camera)
    return scene
}
func thumbnail(_ f: Item) -> UIImage {
    let renderer = SCNRenderer(device: nil, options: nil)
    renderer.scene = preview(f); renderer.autoenablesDefaultLighting = true
    return renderer.snapshot(atTime: 0, with: CGSize(width: 200, height: 200), antialiasingMode: .multisampling2X)
}

struct MyFurnitureView: View {
    @Environment(\.dismiss) var dismiss
    @State var items = library()
    @State var images: [UUID: UIImage] = [:]
    @State var scanning = false
    @State var edited: Item?
    func render() { for f in items { images[f.id] = thumbnail(f) } }
    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                HStack { Text("Meine Möbel").font(.system(size: 30, weight: .bold, design: .serif)); Spacer(); Button("Fertig") { dismiss() }.bold() }
                HStack(spacing: 10) {
                    Button("Scannen") { saveLibrary(items); scanning = true }.buttonStyle(Primary())
                    Button("Maße eingeben") { edited = Item(name: "", w: 1, d: 0.5, h: 0.8) }.buttonStyle(Primary(fill: ink))
                }
                if items.isEmpty { Text("Noch keine Möbel. Scanne eines oder gib seine Maße ein.").padding(.top, 30) }
                ForEach(items) { f in
                    Button { edited = f } label: {
                        HStack(spacing: 14) {
                            if let image = images[f.id] { Image(uiImage: image).resizable().frame(width: 72, height: 72) }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(f.name).font(.headline)
                                Text(dimensionText(f)).font(.caption)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                        }.modifier(Card())
                    }
                }
            }.padding(16)
        }
        .background(sand).foregroundStyle(ink)
        .onAppear { render() }
        .fullScreenCover(isPresented: $scanning) { ObjectScanView { items = library(); render() } }
        .sheet(item: $edited) { f in
            FurnitureDetail(item: f, isNew: !items.contains { $0.id == f.id }) { result in
                if let result {
                    if let i = items.firstIndex(where: { $0.id == result.id }) { items[i] = result } else { items.append(result) }
                } else { items.removeAll { $0.id == f.id } }
                saveLibrary(items); render(); edited = nil
            }
        }
    }
}
struct FurnitureDetail: View {
    @State var item: Item
    let isNew: Bool
    let finish: (Item?) -> Void   // nil = löschen
    @State var deleting = false
    func field(_ title: String, _ value: Binding<Float>) -> some View {
        HStack {
            Text(title); Spacer()
            TextField("cm", value: Binding<Float>(get: { (value.wrappedValue * 100).rounded() }, set: { value.wrappedValue = max($0, 1) / 100 }), format: .number)
                .keyboardType(.decimalPad).textFieldStyle(.roundedBorder).frame(width: 90)
            Text("cm")
        }
    }
    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                SceneView(scene: preview(item), options: [.allowsCameraControl, .autoenablesDefaultLighting])
                    .frame(height: 260).modifier(Card())
                Text(dimensionText(item)).bold()
                TextField("Name", text: $item.name).textFieldStyle(.roundedBorder)
                field("Breite", $item.w); field("Tiefe", $item.d); field("Höhe", $item.h)
                Button("Speichern") { finish(item) }.buttonStyle(Primary()).disabled(item.name.isEmpty)
                if !isNew { Button("Möbel löschen", role: .destructive) { deleting = true } }
                Text("Änderungen gelten für neu platzierte Möbel.").font(.footnote)
            }.padding(16)
        }
        .background(sand).foregroundStyle(ink)
        .confirmationDialog("Wirklich löschen?", isPresented: $deleting) { Button("Löschen", role: .destructive) { finish(nil) } }
    }
}
