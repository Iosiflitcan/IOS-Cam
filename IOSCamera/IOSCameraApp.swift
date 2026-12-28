import SwiftUI
import AVFoundation
import UIKit

final class CameraAppModel: ObservableObject {
    let engine: CameraEngine
    let server: CameraServer
    private var requested = false
    init() { let e = CameraEngine(); engine = e; server = CameraServer(engine: e) }
    func active() {
        UIApplication.shared.isIdleTimerDisabled = true
        server.start(); engine.resume()
        if !requested { requested = true; engine.start() }
    }
    func background() {
        UIApplication.shared.isIdleTimerDisabled = false
        server.stop(); engine.suspend()
    }
}

@main struct IOSCameraApp: App {
    @StateObject private var model = CameraAppModel()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            CameraScreen(engine: model.engine, server: model.server)
                .onAppear { model.active() }
                .onChange(of: phase) { value in
                    if value == .active { model.active() }
                    if value == .background { model.background() }
                }
        }
    }
}

private final class PreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let c = preview.connection, c.isVideoOrientationSupported else { return }
        switch window?.windowScene?.interfaceOrientation {
        case .landscapeLeft: c.videoOrientation = .landscapeLeft
        case .landscapeRight: c.videoOrientation = .landscapeRight
        case .portraitUpsideDown: c.videoOrientation = .portraitUpsideDown
        default: c.videoOrientation = .portrait
        }
    }
}
private struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView(); view.preview.session = session; view.preview.videoGravity = .resizeAspect
        view.backgroundColor = .black; return view
    }
    func updateUIView(_ uiView: PreviewView, context: Context) { uiView.setNeedsLayout() }
}

private struct CameraScreen: View {
    @ObservedObject var engine: CameraEngine
    let server: CameraServer
    @State private var blank = false
    @State private var discovery = false
    @State private var zoom = 1.0
    @State private var iso = 100.0
    @State private var exposure = 1.0 / 60
    @State private var focus = 0.5
    @State private var manual = false
    @State private var editingZoom = false
    @State private var editingISO = false
    @State private var editingExposure = false
    @State private var editingFocus = false
    @State private var showCode = false
    @State private var error = ""
    @State private var previousBrightness: CGFloat?
    private var config: [String:Any] { engine.ui["config"] as? [String:Any] ?? [:] }
    private var cameras: [[String:Any]] { engine.ui["cameras"] as? [[String:Any]] ?? [] }
    private var camera: [String:Any] { cameras.first { ($0["id"] as? String) == (config["camera"] as? String) } ?? [:] }
    private var live: Bool { engine.ui["direct"] as? Bool ?? false }
    private func number(_ value: Any?, _ fallback: Double) -> Double { (value as? NSNumber)?.doubleValue ?? fallback }
    private func send(_ action: String, _ body: [String:Any]) {
        engine.command(action, body) { e in if let e = e { DispatchQueue.main.async { error = e } } }
    }
    private func sync() {
        if !editingZoom { zoom = number(config["zoom"], 1) }
        if !editingISO && !editingExposure {
            manual = number(config["iso"], 0) > 0
            iso = number(manual ? config["iso"] : engine.ui["sensorIso"], 100)
            exposure = number(manual ? config["shutter"] : engine.ui["sensorShutter"], 1.0 / 60)
        }
        if !editingFocus && number(config["focus"], -1) >= 0 { focus = number(config["focus"], 0.5) }
        blank = engine.ui["screenBlank"] as? Bool ?? false
    }
    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.10, blue: 0.16).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Image("Mark").resizable().scaledToFit().frame(width: 40, height: 40)
                        Text("IOS CAMERA").font(.title2.bold())
                        Spacer()
                        Text(live ? "● LIVE" : "● Pregătire").foregroundColor(live ? .mint : .secondary)
                    }
                    CameraPreview(session: engine.session).aspectRatio(16/9, contentMode: .fit).background(Color.black).cornerRadius(12)
                    Text(engine.ui["message"] as? String ?? "Pornire cameră…").font(.caption).foregroundColor(.secondary)
                    Button(live ? "OPREȘTE CAMERA IP" : "PORNEȘTE CAMERA IP") { send("direct", ["enabled": !live]) }
                        .buttonStyle(CameraButton())
                    HStack {
                        Button("Stinge ecranul") { send("screen", ["blank":true]) }.buttonStyle(CameraButton())
                        Button("Camere în rețea") { discovery = true }.buttonStyle(CameraButton())
                    }
                    if !cameras.isEmpty {
                        Picker("Cameră", selection: Binding(get: { config["camera"] as? String ?? "" }, set: { id in
                            if let c = cameras.first(where: { $0["id"] as? String == id }),
                               let modes = c["modes"] as? [[String:Int]], let m = modes.first {
                                send("config", ["camera":id,"width":m["width"] ?? 1920,"height":m["height"] ?? 1080,"fps":m["fps"] ?? 30])
                            }
                        })) { ForEach(cameras, id: \.selfID) { c in Text(c["label"] as? String ?? "Cameră").tag(c["id"] as? String ?? "") } }
                        if let modes = camera["modes"] as? [[String:Int]] {
                            Picker("Format", selection: Binding(get: { "\(Int(number(config["width"], 1920)))x\(Int(number(config["height"], 1080)))@\(Int(number(config["fps"], 30)))" }, set: { value in
                                if let m = modes.first(where: { "\($0["width"] ?? 0)x\($0["height"] ?? 0)@\($0["fps"] ?? 0)" == value }) { send("config", m) }
                            })) { ForEach(Array(modes.enumerated()), id: \.offset) { _, m in
                                Text("\(m["width"] ?? 0)×\(m["height"] ?? 0) / \(m["fps"] ?? 0) FPS").tag("\(m["width"] ?? 0)x\(m["height"] ?? 0)@\(m["fps"] ?? 0)")
                            } }
                        }
                        let zMin = number(camera["zoomMin"], 1), zMax = max(zMin + 0.01, number(camera["zoomMax"], 1))
                        Text(String(format: "Zoom %.1f×", zoom))
                        Slider(value: $zoom, in: zMin...zMax, onEditingChanged: { editing in
                            editingZoom = editing; if !editing { send("config", ["zoom":zoom]) }
                        })
                        Toggle("Expunere automată", isOn: Binding(get: { !manual }, set: { auto in
                            manual = !auto
                            let i = min(max(iso, number(camera["isoMin"], 100)), number(camera["isoMax"], 800))
                            let t = min(max(exposure, number(camera["shutterMin"], 0.0001)), min(number(camera["shutterMax"], 0.03), 1 / number(config["fps"], 30)))
                            send("config", auto ? ["iso":0,"shutter":0] : ["iso":i,"shutter":t])
                        })).disabled(camera["manualExposure"] as? Bool != true)
                        if manual {
                            let lo = max(1, number(camera["isoMin"], 100)), hi = max(lo + 1, number(camera["isoMax"], 800))
                            Text(String(format: "ISO %.0f", iso))
                            Slider(value: $iso, in: lo...hi, onEditingChanged: { e in editingISO = e; if !e { send("config", ["iso":iso,"shutter":exposure]) } })
                            let sMin = max(0.00001, number(camera["shutterMin"], 0.0001))
                            let sMax = max(sMin + 0.000001, min(number(camera["shutterMax"], 0.03), 1 / number(config["fps"], 30)))
                            Text(String(format: "Expunere %.2f ms", exposure * 1000))
                            Slider(value: $exposure, in: sMin...sMax, onEditingChanged: { e in editingExposure = e; if !e { send("config", ["iso":iso,"shutter":exposure]) } })
                        }
                        Text(String(format: "Focus %.2f", focus))
                        Slider(value: $focus, in: 0...1, onEditingChanged: { e in editingFocus = e; if !e { send("config", ["focus":focus]) } })
                            .disabled(camera["manualFocus"] as? Bool != true)
                        Button("Focus automat") { send("config", ["focus":-1]) }
                        if camera["torch"] as? Bool == true {
                            Toggle("Lanternă", isOn: Binding(get: { config["torch"] as? Bool ?? false }, set: { send("config", ["torch":$0]) }))
                        }
                    }
                    Divider()
                    Text("Control web").font(.headline)
                    Text("http://\(NetworkDiscovery.addresses().first ?? "IP-indisponibil"):8080").textSelection(.enabled)
                    HStack {
                        Text("Cod ").foregroundColor(.secondary)
                        Text(showCode ? server.pin : "••••").font(.title3.monospaced()).textSelection(.enabled)
                        Button(showCode ? "Ascunde" : "Arată") { showCode.toggle() }
                        Button("Copiază") { UIPasteboard.general.string = server.pin }
                    }
                    Text("Aplicația trebuie să rămână deschisă pe iPhone pentru captură.")
                        .font(.caption).foregroundColor(.secondary)
                }.padding(16)
            }
            if blank { Color.black.ignoresSafeArea().contentShape(Rectangle()).onTapGesture { send("screen", ["blank":false]) } }
        }
        .preferredColorScheme(.dark)
        .onReceive(engine.$ui) { _ in sync(); if blank { discovery = false } }
        .onChange(of: blank) { value in
            if value { previousBrightness = UIScreen.main.brightness; UIScreen.main.brightness = 0 }
            else if let old = previousBrightness { UIScreen.main.brightness = old; previousBrightness = nil }
        }
        .onDisappear { if let old = previousBrightness { UIScreen.main.brightness = old; previousBrightness = nil } }
        .statusBarHidden(blank)
        .sheet(isPresented: $discovery) { DiscoverySheet() }
        .alert("IOS Camera", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) {
            Button("OK") { error = "" }
        } message: { Text(error) }
    }
}

private extension Dictionary where Key == String, Value == Any {
    var selfID: String { self["id"] as? String ?? "" }
}
private struct CameraButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.bold()).frame(maxWidth: .infinity).padding(12)
            .background(Color(red: 0.12, green: 0.34, blue: 0.32).opacity(configuration.isPressed ? 0.7 : 1))
            .cornerRadius(10).foregroundColor(.white)
    }
}

private struct DiscoverySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var cameras = [[String:Any]]()
    @State private var ip = ""
    @State private var pin = ""
    @State private var busy = false
    @State private var message = ""
    private func scan() {
        busy = true; message = "Caut camere…"
        NetworkDiscovery.scan { found in DispatchQueue.main.async {
            cameras = found; busy = false; message = found.isEmpty ? "Nicio cameră găsită. Poți introduce IP-ul." : "Selectează o cameră."
        } }
    }
    private func connect() {
        guard NetworkDiscovery.isLocal(ip), pin.range(of: "^[0-9]{4}$", options: .regularExpression) != nil,
              let url = URL(string: "http://\(ip):8080/api/pair") else { message = "Introdu IP-ul local și codul de 4 cifre."; return }
        busy = true; var request = URLRequest(url: url); request.httpMethod = "POST"; request.timeoutInterval = 6
        request.setValue("Bearer " + pin, forHTTPHeaderField: "Authorization")
        URLSession.shared.dataTask(with: request) { data, response, _ in DispatchQueue.main.async {
            busy = false
            guard (response as? HTTPURLResponse)?.statusCode == 200, let data = data,
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String:Any],
                  let ticket = obj["ticket"] as? String, ticket.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil,
                  let target = URL(string: "http://\(ip):8080/#pair=\(ticket)") else { message = "Conectare eșuată. Verifică IP-ul și codul."; return }
            pin = ""; UIApplication.shared.open(target); dismiss()
        } }.resume()
    }
    var body: some View {
        NavigationView {
            Form {
                Section("Camere") {
                    Text(message); Button("Caută din nou", action: scan).disabled(busy)
                    ForEach(cameras, id: \.selfID) { c in
                        Button("\(c["ip"] as? String ?? "") · \((c["live"] as? Bool ?? false) ? "LIVE" : "Online")") {
                            ip = c["ip"] as? String ?? ""; pin = ""
                        }
                    }
                }
                Section("Conectare") {
                    TextField("IP cameră", text: $ip).keyboardType(.numbersAndPunctuation).autocapitalization(.none)
                    SecureField("Cod de 4 cifre", text: $pin).keyboardType(.numberPad)
                        .onChange(of: pin) { pin = String($0.filter { $0.isNumber }.prefix(4)) }
                    Button("Deschide controlul", action: connect).disabled(busy)
                }
            }.navigationTitle("Camere în rețea").toolbar { ToolbarItem(placement: .cancellationAction) { Button("Închide") { dismiss() } } }
        }.onAppear(perform: scan)
    }
}
