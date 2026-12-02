import SwiftUI
import Photos

struct SessionStartView: View {
    @ObservedObject var camera: CameraManager
    @ObservedObject var garmin: GarminManager
    let onDismiss: () -> Void

    @State private var isImporting = false
    @State private var showVideoPicker = false
    @State private var importError: String?
    @StateObject private var calibrator = CalibrationManager()
    @AppStorage("calibrationLensZoom") private var lensZoom = 1.0
    @Environment(\.colorScheme) private var scheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    // iPhone landscape is the only compact-height case this screen sees.
    private var isLandscape: Bool { verticalSizeClass == .compact }

    private let steps: [(icon: String, title: String, detail: String)] = [
        ("camera.fill",            "Hit record",        "Open the native Camera, frame the lineup, and set your phone down facing the break."),
        ("lock.fill",              "Lock it down",      "Keep the phone locked while it films — safer if a stranger picks it up."),
        ("applewatch",             "Tag from your wrist","Caught one? Tag your Watch. We remember the moment you rode."),
        ("square.and.arrow.down",  "Reel it in",        "Back on the sand, import the clip and sync your watch — we slice out every wave."),
    ]

    var body: some View {
        ZStack {
            TLBackground()

            // Accent glow
            RadialGradient(
                colors: [Color.tlAccent.opacity(0.20), .clear],
                center: .init(x: 0.5, y: 0),
                startRadius: 0, endRadius: 280
            )
            .ignoresSafeArea()

            if isLandscape {
                // Landscape: title and CTA on the left, steps scrolling on the right.
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        header
                        Spacer(minLength: 8)
                        cta
                            .padding(.bottom, 16)
                    }
                    .padding(.top, 16)
                    .overlay(alignment: .topLeading) {
                        TLRoundel(systemName: "xmark", action: onDismiss)
                            .padding(.leading, 22)
                            .padding(.top, 16)
                    }
                    .frame(maxWidth: .infinity)

                    ScrollView(showsIndicators: false) { stepsList }
                        .frame(maxWidth: .infinity)
                }
            } else {
                VStack(spacing: 0) {
                    // Close button
                    HStack {
                        TLRoundel(systemName: "xmark", action: onDismiss)
                        Spacer()
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 16)

                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 0) {
                            header
                            stepsList
                        }
                    }

                    cta
                        .padding(.bottom, 36)
                        .background(
                            LinearGradient(
                                colors: [.clear, scheme == .dark ? Color(tlHex: "071322") : Color(tlHex: "F4ECDC")],
                                startPoint: .top, endPoint: .bottom
                            )
                            .ignoresSafeArea(edges: .bottom)
                        )
                }
            }
        }
        .sheet(isPresented: $showVideoPicker) {
            VideoPicker(
                onProgress: { progress in
                    camera.iCloudDownloadProgress = progress
                },
                onResult: { result in
                    isImporting = true
                    camera.isLoadingVideo = true
                    Task {
                        switch result {
                        case .success(let (asset, tempURL, assetID)):
                            camera.lastImportedOriginalAssetID = assetID
                            let success = await camera.storeImportedVideo(asset: asset, tempURL: tempURL)
                            camera.isLoadingVideo = false
                            if !success { importError = "Could not read video timestamp." }
                        case .failure(let error):
                            print("[VideoImport] SessionStartView: picker error=\(error)")
                            camera.isLoadingVideo = false
                            importError = "Could not load video."
                        }
                        isImporting = false
                    }
                }
            )
        }
        .fullScreenCover(
            isPresented: Binding(
                get: { camera.pendingImportVideo != nil || camera.isLoadingVideo },
                set: { if !$0 { camera.cancelPendingImport(); camera.isLoadingVideo = false } }
            )
        ) {
            PendingImportView(camera: camera, garmin: garmin)
        }
        .alert("Import Error", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("OK") { importError = nil }
        } message: {
            if let err = importError { Text(err) }
        }
        .onChange(of: camera.clipGenerationCompleted) { _, _ in
            onDismiss()
        }
        .onAppear { OrientationLock.mask = .allButUpsideDown }
        .onDisappear { OrientationLock.mask = .portrait }
        .onChange(of: allowsLandscape) { _, allowed in
            OrientationLock.mask = allowed ? .allButUpsideDown : .portrait
        }
    }

    // The phone gets calibrated in the same landscape pose it films in, so this screen follows it.
    // The picker and import cover presented on top stay portrait like the rest of the app.
    private var allowsLandscape: Bool {
        !showVideoPicker && camera.pendingImportVideo == nil && !camera.isLoadingVideo
    }

    // MARK: Sections

    private var header: some View {
        VStack(spacing: 0) {
            // Shield icon
            ZStack {
                RoundedRectangle(cornerRadius: 24)
                    .fill(Color.tlAccent)
                    .frame(width: 78, height: 78)
                    .shadow(color: Color.tlAccent.opacity(0.45), radius: 20, x: 0, y: 10)
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .padding(.top, 8)

            // Title
            Text(isLandscape ? "Before you\npaddle out" : "Before you paddle out")
                .font(.bricolage(32))
                .foregroundStyle(Color.tlDynamicInk(scheme))
                .kerning(-0.8)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .padding(.top, 18)

            // Subtitle
            WaveRule(width: nil)
                .padding(.horizontal, 28)
                .padding(.top, 12)
        }
    }

    private var stepsList: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaddleStepRow(
                number: 1,
                icon: "scope",
                title: "Calibrate (Optional)",
                detail: "Plant your phone facing the break, pick the lens you'll film with, then calibrate with the watch app open. Your watch buzzes if you drift out of frame.",
                isLast: false
            ) {
                calibrationControls
            }
            ForEach(Array(steps.enumerated()), id: \.offset) { idx, step in
                PaddleStepRow(
                    number: idx + 2,
                    icon: step.icon,
                    title: step.title,
                    detail: step.detail,
                    isLast: idx == steps.count - 1
                )
            }
        }
        .padding(.top, 28)
        .padding(.horizontal, 28)
        .padding(.bottom, 28)
    }

    private var cta: some View {
        VStack(spacing: 8) {
            Button {
                PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in
                    DispatchQueue.main.async { showVideoPicker = true }
                }
            } label: {
                HStack(spacing: 10) {
                    if isImporting {
                        ProgressView().tint(.white).scaleEffect(0.85)
                    } else {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 18, weight: .semibold))
                    }
                    Text(isImporting ? "Importing..." : "Import video & sync")
                        .font(.hanken(17, weight: .bold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .background(Color.tlAccent)
                .clipShape(RoundedRectangle(cornerRadius: 22))
                .shadow(color: Color.tlAccent.opacity(0.45), radius: 16, x: 0, y: 8)
            }
            .disabled(isImporting)

            Text("Pulls the latest clip from your camera roll")
                .font(.hanken(12.5, weight: .semibold))
                .foregroundStyle(Color.tlDynamicInkFaint(scheme))
        }
        .padding(.horizontal, 22)
    }

    // MARK: Calibration

    private var calibrationControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Lens", selection: $lensZoom) {
                Text("0.5x").tag(0.5)
                Text("1x").tag(1.0)
                Text("2x").tag(2.0)
            }
            .pickerStyle(.segmented)

            Button {
                Task {
                    guard let calibration = await calibrator.calibrate(zoom: lensZoom) else { return }
                    camera.sendCalibrationToWatch(calibration.payload)
                    garmin.sendCalibration(calibration.payload)
                }
            } label: {
                HStack(spacing: 8) {
                    if calibrator.state == .measuring {
                        ProgressView().tint(.white).scaleEffect(0.8)
                    }
                    Text(calibrateLabel)
                        .font(.hanken(15, weight: .bold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(Color.tlAccent)
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .disabled(calibrator.state == .measuring)

            if let status = calibrationStatus {
                Text(status.text)
                    .font(.hanken(12.5, weight: .semibold))
                    .foregroundStyle(status.isError ? Color.red : Color.tlDynamicInkSoft(scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 8)
    }

    private var calibrateLabel: String {
        switch calibrator.state {
        case .measuring: return "Hold the phone still..."
        case .done: return "Recalibrate?"
        case .idle, .failed: return "Calibrate"
        }
    }

    private var calibrationStatus: (text: String, isError: Bool)? {
        switch calibrator.state {
        case .idle, .measuring:
            return nil
        case .failed(let message):
            return (message, true)
        case .done(let c):
            // The bearing is shown so a bad compass read is obvious before paddling out.
            let compass = c.compassAccuracy.map { " (±\(Int($0.rounded()))°)" } ?? ""
            let facing = "Facing \(Int(c.heading.rounded()))°\(compass), GPS ±\(Int(c.accuracy.rounded())) m."
            guard camera.appleWatchReady || !garmin.deviceNames.isEmpty else {
                return ("\(facing) No watch paired to send it to.", true)
            }
            return ("\(facing) Sent to your watch. Don't move the phone.", false)
        }
    }

}

// MARK: - Step row

private struct PaddleStepRow<Extra: View>: View {
    @Environment(\.colorScheme) private var scheme
    let number: Int
    let icon: String
    let title: String
    let detail: String
    let isLast: Bool
    //! Controls under the detail text. Only the calibration step has any.
    @ViewBuilder var extra: Extra

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 0) {
                ZStack(alignment: .topTrailing) {
                    RoundedRectangle(cornerRadius: 15)
                        .fill(scheme == .dark ? Color.white.opacity(0.07) : Color.tlInk.opacity(0.05))
                        .frame(width: 46, height: 46)
                        .overlay(RoundedRectangle(cornerRadius: 15).stroke(Color.tlHairline, lineWidth: 1))
                    Image(systemName: icon)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Color.tlAccent)
                        .frame(width: 46, height: 46)
                    ZStack {
                        Circle().fill(Color.tlAccent).frame(width: 20, height: 20)
                        Text("\(number)")
                            .font(.bricolage(11))
                            .foregroundStyle(.white)
                    }
                    .offset(x: 7, y: -7)
                }

                if !isLast {
                    Rectangle()
                        .fill(Color.tlHairline)
                        // Stretches with the row (see fixedSize below) so a step with controls
                        // under it still reaches the next roundel.
                        .frame(width: 2)
                        .frame(minHeight: 32, maxHeight: .infinity)
                        .padding(.top, 4)
                        .mask(
                            LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom)
                        )
                }
            }
            .frame(width: 46)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.bricolage(17))
                    .foregroundStyle(Color.tlDynamicInk(scheme))
                    .kerning(-0.3)
                Text(detail)
                    .font(.hanken(14))
                    .foregroundStyle(Color.tlDynamicInkSoft(scheme))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                extra
            }
            .padding(.top, 4)
            .padding(.bottom, isLast ? 0 : 20)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension PaddleStepRow where Extra == EmptyView {
    init(number: Int, icon: String, title: String, detail: String, isLast: Bool) {
        self.init(number: number, icon: icon, title: title, detail: detail, isLast: isLast) { EmptyView() }
    }
}
