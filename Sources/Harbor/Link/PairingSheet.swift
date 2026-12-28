import CoreImage.CIFilterBuiltins
import SwiftUI

/// A QR code on white, so every camera reads it in every theme.
struct QRCode: View {
    let text: String
    let label: String
    var body: some View {
        if let code = Self.image(text) {
            Image(decorative: code, scale: 1).interpolation(.none).resizable().scaledToFit().frame(width: 230, height: 230)
                .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .accessibilityElement().accessibilityLabel(label)
        }
    }
    static func image(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let image = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        return CIContext().createCGImage(image, from: image.extent)
    }
}

/// The way to pair, at the top of Settings on both devices.
struct PairCard: View {
    let open: () -> Void
    #if os(macOS)
        private let icon = "iphone"
        private var paired: Bool { !MacRelay.shared.devices.isEmpty }
        private var title: String { paired ? "iPhone and iPad" : "Pair your iPhone or iPad" }
        private var detail: String {
            let devices = MacRelay.shared.devices
            return paired
                ? devices.count == 1 ? "Paired with \(devices[0].name)" : "\(devices.count) devices paired"
                : "Scan one code to use this Mac’s firewalls and AIs there."
        }
        private let again = "Manage"
    #else
        private let icon = "laptopcomputer"
        private var paired: Bool { MacLink.shared.mac != nil }
        private var title: String { paired ? "Your Mac" : "Pair with your Mac" }
        private var detail: String {
            paired ? "Paired with \(MacLink.shared.name)" : "Scan one code to bring over its firewalls and use its AIs."
        }
        private let again = "Pair again"
    #endif
    var body: some View {
        HStack(spacing: 13) {
            IconBox(name: icon, size: Touch.size(42, 44))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).titleFont(15)
                Text(detail).smallText()
            }.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if paired {
                Button(again, action: open).buttonStyle(Quiet(small: true)).fixedSize()
            } else {
                Button("Pair", action: open).buttonStyle(Primary()).fixedSize()
            }
        }.panel()
    }
}

#if os(macOS)
/// Shows the code for a new iPhone or iPad, and the ones that are already paired.
struct PairingSheet: View {
    @Environment(Workspace.self) private var ui
    @State private var relay = MacRelay.shared
    @State private var copied = false
    @State private var ready: [String] = []
    @State private var shares = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 11) {
                IconBox(name: "iphone")
                VStack(alignment: .leading, spacing: 3) {
                    Text("mSense on your iPhone").titleFont(20)
                    Text(shares > 0 ? "Uses the \(shares > 1 ? "firewalls" : "firewall") and the AIs of this Mac" : "Uses the AIs that are set up on this Mac").smallText()
                }
                Spacer()
                Button("Done") { ui.sheet = nil }.keyboardShortcut(.cancelAction).buttonStyle(Quiet())
            }
            if ready.isEmpty {
                Notice(message: "No AI is set up on this Mac yet. You can pair now and set one up in Ask AI later.")
            }
            VStack(spacing: 14) {
                if let joined = relay.joined {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(Color.lime).accessibilityHidden(true)
                    Text("\(joined.name) is paired").titleFont(17)
                    Text((shares > 0 ? "It also received your firewall \(shares > 1 ? "connections" : "connection"). " : "") + "Keep mSense open on this Mac while you use Ask AI there.").foregroundStyle(Color.dim).multilineTextAlignment(.center)
                    again("Pair another")
                } else if let code = relay.code {
                    QRCode(text: code.text, label: "Pairing code for mSense on an iPhone or iPad")
                    Text("On your iPhone, open mSense and go to Settings. Tap Pair at the top, then scan this code.")
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        TimelineView(.periodic(from: .now, by: 1)) { now in
                            let left = max(0, Int(relay.codeEnds.timeIntervalSince(now.date)))
                            Text("Works once, for \(left / 60):\(String(format: "%02d", left % 60))").smallText().monospacedDigit()
                        }
                        Button(copied ? "Copied" : "Copy code") {
                            Clipboard.copy(code.text)
                            copied = true
                        }.buttonStyle(Quiet(small: true))
                    }
                } else if relay.issue.isEmpty {
                    Text("The code has expired.").foregroundStyle(Color.dim)
                    again("New code")
                } else {
                    Notice(message: relay.issue, icon: "exclamationmark.triangle.fill", tint: .amber)
                    again("Try again")
                }
            }.frame(maxWidth: .infinity, minHeight: 300).panel()
            if !relay.devices.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Paired devices").titleFont()
                    ForEach(relay.devices) { device in
                        if device != relay.devices.first { Divider() }
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(device.name).fontWeight(.medium)
                                Text("Since " + device.paired.formatted(date: .abbreviated, time: .omitted)).smallText()
                            }
                            Spacer()
                            Button("Remove", role: .destructive) { Task { await relay.remove(device) } }.buttonStyle(Quiet(small: true))
                        }
                    }
                }.panel()
            }
            Text(
                "The connection is encrypted, and a paired device can’t control this Mac."
                    + (shares > 0
                        ? " Pairing also copies the address and API key of your \(shares > 1 ? "\(shares) firewalls" : "firewall") to the device, so only pair your own. Removing a device here doesn’t delete that copy."
                        : "")
            )
                .smallText().fixedSize(horizontal: false, vertical: true)
        }.sheetFit(460, padding: 23)
            .task {
                ready = MacRelay.ready()
                shares = relay.firewalls().count
                await relay.invite()
            }
            .onDisappear { Task { await relay.endInvite() } }
    }
    private func again(_ title: String) -> some View {
        Button(title) {
            copied = false
            Task { await relay.invite() }
        }.buttonStyle(Quiet())
    }
}
#else
import AVFoundation
import UniformTypeIdentifiers

/// Scans the code that mSense shows on the Mac.
struct PairingSheet: View {
    @Environment(Workspace.self) private var ui
    @State private var camera = Camera.asking
    @State private var working = false
    @State private var issue = ""
    @State private var pairing: Task<Void, Never>?
    /// Set once the Mac is paired.
    @State private var result: Outcome?
    @Environment(Monitor.self) private var model
    private enum Camera { case asking, on, denied, missing }
    private enum Outcome {
        /// The Mac has no firewall, or can't share it.
        case none
        /// Which firewalls are new here, whether one was open before, and what is wrong with the open one.
        case done([Profile], had: Bool, issue: String?)
        var trouble: Bool { if case .done(_, _, .some) = self { true } else { false } }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let result { finished(result) } else { scanning }
        }.sheetFit(460, padding: 23, height: 640).sheetBar("Pair with your Mac", closable: !working || result == nil) { close() }
            .interactiveDismissDisabled(working)
            .task {
                guard AVCaptureDevice.default(for: .video) != nil else { return camera = .missing }
                camera = await AVCaptureDevice.requestAccess(for: .video) ? .on : .denied
            }
            .onDisappear { pairing?.cancel() }
    }
    private func finished(_ result: Outcome) -> some View {
        VStack(spacing: 14) {
            Image(systemName: result.trouble ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 42)).foregroundStyle(result.trouble ? Color.amber : Color.lime).accessibilityHidden(true)
            Text("Paired with \(MacLink.shared.name)").titleFont(19).multilineTextAlignment(.center)
            Text(words(result)).foregroundStyle(Color.dim).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 10) {
                Button { close() } label: { Text("Done").frame(maxWidth: .infinity) }.buttonStyle(Primary())
                if result.trouble {
                    Button { ui.sheet = .settings } label: { Text("Open settings").frame(maxWidth: .infinity) }.buttonStyle(Quiet())
                }
            }.padding(.top, 6)
        }.frame(maxWidth: .infinity).padding(.top, 14).environment(\.tall, true).panel()
    }
    private func words(_ result: Outcome) -> String {
        guard case .done(let added, let had, let issue) = result else {
            return "Your Mac has no firewall connected, or its mSense is too old to share it."
        }
        let new = added.filter { had || $0.id != model.profile.id }.map(\.title).formatted(.list(type: .and))
        let more = new.isEmpty ? "" : " Added \(new). You can switch between them in Settings."
        if let issue {
            return (had ? "\(model.profile.title) can’t be read right now." : "\(model.profile.title) was saved, but it can’t be read yet.")
                + " " + issue + more
        }
        if had { return new.isEmpty ? "Your firewall is already connected here." : "This device stays with \(model.profile.title)." + more }
        return "Connected to \(model.profile.title)." + more
    }
    private func close() {
        // Ask AI shows what the Mac offers next.
        if result != nil { ui.choosingAI = true }
        ui.sheet = nil
    }
    @ViewBuilder private var scanning: some View {
            VStack(alignment: .leading, spacing: 12) {
                step(1, "Open mSense on your Mac.")
                step(2, "Go to Settings and click Pair at the top.")
                step(3, "Scan the code it shows.")
            }.frame(maxWidth: .infinity, alignment: .leading).panel()
            ZStack {
                RoundedRectangle(cornerRadius: Touch.card, style: .continuous).fill(Color.soft)
                if working {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Connecting to your Mac…").foregroundStyle(Color.dim)
                    }
                } else if !issue.isEmpty {
                    VStack(spacing: 14) {
                        Text(issue).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        Button("Try again") { issue = "" }.buttonStyle(Quiet())
                    }.padding(20)
                } else {
                    switch camera {
                    case .asking: ProgressView()
                    case .on: Scanner { pair($0) }.accessibilityLabel("Camera, looking for the pairing code")
                    case .denied:
                        VStack(spacing: 14) {
                            Text("mSense can’t use the camera. Allow it in Settings, or paste the code instead.").multilineTextAlignment(.center)
                            Button("Open Settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                            }.buttonStyle(Quiet())
                        }.padding(20)
                    case .missing:
                        Text("There is no camera here. Copy the code on your Mac and paste it below.").multilineTextAlignment(.center).padding(20)
                    }
                }
            }.frame(maxWidth: .infinity).frame(height: 300).clipShape(.rect(cornerRadius: Touch.card, style: .continuous))
            HStack {
                Text("Copied the code on your Mac?").smallText()
                Spacer()
                PasteButton(payloadType: String.self) { found in
                    if let text = found.first { pair(text) }
                }.buttonBorderShape(.capsule).tint(Color.accentButton).disabled(working)
            }.padding(.horizontal, 4)
    }
    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)").fontWeight(.semibold).monospacedDigit().foregroundStyle(Color.accent).frame(width: 16)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
    private func pair(_ text: String) {
        guard !working else { return }
        working = true
        issue = ""
        pairing = Task { @MainActor in
            defer { working = false }
            do {
                let found = try await MacLink.shared.pair(text, name: UIDevice.current.name)
                guard !found.isEmpty else { return result = Outcome.none }
                let had = model.live || model.previewMode
                // Goes on when the page is closed. The code works only once, so the logins must not get lost.
                let (added, trouble) = await Task { await model.adopt(found) }.value
                result = .done(added, had: had, issue: trouble)
            } catch is CancellationError {} catch { issue = error.localizedDescription }
        }
    }
}

private struct Scanner: UIViewRepresentable {
    let found: (String) -> Void
    func makeUIView(context: Context) -> Preview { Preview(found) }
    func updateUIView(_ view: Preview, context: Context) {}
    static func dismantleUIView(_ view: Preview, coordinator: ()) { view.stop() }

    final class Preview: UIView, AVCaptureMetadataOutputObjectsDelegate {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        private var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        private nonisolated(unsafe) let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "mSense camera")
        private let found: (String) -> Void
        private var turn: AVCaptureDevice.RotationCoordinator?
        private var watch: NSKeyValueObservation?
        private var done = false

        init(_ found: @escaping (String) -> Void) {
            self.found = found
            super.init(frame: .zero)
            preview.videoGravity = .resizeAspectFill
            guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device) else { return }
            let output = AVCaptureMetadataOutput()
            guard session.canAddInput(input), session.canAddOutput(output) else { return }
            session.addInput(input)
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            if output.availableMetadataObjectTypes.contains(.qr) { output.metadataObjectTypes = [.qr] }
            preview.session = session
            let turn = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: preview)
            self.turn = turn
            watch = turn.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] turn, _ in
                let angle = turn.videoRotationAngleForHorizonLevelPreview
                Task { @MainActor in
                    guard let link = self?.preview.connection, link.isVideoRotationAngleSupported(angle) else { return }
                    link.videoRotationAngle = angle
                }
            }
            queue.async { [session] in session.startRunning() }
        }
        required init?(coder: NSCoder) { nil }
        func stop() {
            done = true
            watch = nil
            queue.async { [session] in session.stopRunning() }
        }
        nonisolated func metadataOutput(
            _ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection
        ) {
            let text = objects.lazy.compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }.first
            MainActor.assumeIsolated {
                // Other codes in view are ignored.
                guard !done, let text, text.hasPrefix(LinkCode.prefix) else { return }
                done = true
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                found(text)
            }
        }
    }
}
#endif
