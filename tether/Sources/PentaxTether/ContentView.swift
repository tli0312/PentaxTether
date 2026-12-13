import AppKit
import PTPKit
import SwiftUI

struct ContentView: View {
    @ObservedObject var controller: TetherController
    @ObservedObject var settings: AppSettings
    @State private var showLog = false
    @State private var showExperimental = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let problem = controller.problem { problemBanner(problem) }
            folderRow
            Divider()
            shootSection
            if controller.isTethered { exposureSection }
            lastPhotos
            if controller.isTethered {
                DisclosureGroup("Experimental: live view and focus", isExpanded: $showExperimental) { experimental }
            }
            DisclosureGroup("Log", isExpanded: $showLog) { logView }
        }
        .padding(18)
        .frame(minWidth: 520, minHeight: 560, alignment: .topLeading)
        .onAppear { controller.start() }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Circle()
                .fill(statusColor)
                .frame(width: 11, height: 11)
            VStack(alignment: .leading, spacing: 2) {
                Text(controller.camera?.displayName ?? "No camera")
                    .font(.title2.weight(.semibold))
                Text(statusLine)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Button("Open Tether Viewer") { controller.openTetherViewer() }
        }
    }

    private var statusColor: Color {
        switch controller.mode {
        case .tethered: return .green
        case .basic: return .yellow
        case .connecting: return .orange
        case .searching, .stopped: return .gray
        }
    }

    private var statusLine: String {
        var parts = [controller.statusText]
        if controller.mode == .basic { parts.append("Pentax control mode isn't active, so only shooting and download are available") }
        if let fw = controller.camera?.firmware, !fw.isEmpty { parts.append("firmware \(fw)") }
        return parts.joined(separator: " · ")
    }

    private func problemBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).font(.callout).textSelection(.enabled)
            Spacer()
            if controller.stuckPhoto {
                Button("Discard Stuck Photo") { controller.discardStuckPhoto() }
            }
            Button {
                controller.dismissProblem()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
    }

    private var folderRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder")
            Text(settings.folderURL.path)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(settings.folderURL.path)
            Spacer()
            Button("Change…") { controller.chooseFolder() }
            Button("Show") { controller.revealFolder() }
        }
        .font(.callout)
    }

    // MARK: Shooting

    private var shootSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Button {
                    controller.takePhoto()
                } label: {
                    Label("Take Photo", systemImage: "camera.fill")
                        .font(.title3.weight(.semibold))
                        .frame(minWidth: 170, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!controller.canShoot || isBusy)

                if controller.isTethered {
                    Toggle("Autofocus first", isOn: $settings.autofocusOnCapture)
                }
                Spacer()
                captureStatus
            }
            if controller.canShoot { intervalRow }
            if let c = controller.conditions, controller.isTethered {
                Text(readout(c))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var isBusy: Bool {
        if case .downloading = controller.captureState { return true }
        return false
    }

    @ViewBuilder private var captureStatus: some View {
        switch controller.captureState {
        case .idle:
            EmptyView()
        case .waitingForCamera:
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Waiting for the camera…") }
                .font(.callout)
        case .downloading(let name, let received):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(received > 0 ? "\(name) · \(ByteCountFormatter.string(fromByteCount: Int64(received), countStyle: .file))" : "Downloading \(name)…")
            }
            .font(.callout)
        }
    }

    private var intervalRow: some View {
        HStack(spacing: 10) {
            Text("Interval")
            Stepper(value: $settings.intervalSeconds, in: 2...3600) { Text("every \(settings.intervalSeconds) s") }
                .fixedSize()
            Stepper(value: $settings.intervalCount, in: 1...999) { Text("\(settings.intervalCount) photos") }
                .fixedSize()
            if let remaining = controller.intervalRemaining {
                Button("Stop (\(remaining) left)") { controller.stopInterval() }
            } else {
                Button("Start") { controller.startInterval() }
            }
        }
        .font(.callout)
    }

    private func readout(_ c: PentaxConditions) -> String {
        var parts = [c.exposureModeName]
        if let av = c.apertureText { parts.append(av) }
        if let ev = c.exposureCompText { parts.append(ev) }
        if c.iso > 0 { parts.append("ISO \(c.iso)") }
        if let format = c.writingFormat { parts.append(["JPEG", "RAW", "RAW+JPEG"].indices.contains(Int(format)) ? ["JPEG", "RAW", "RAW+JPEG"][Int(format)] : "format \(format)") }
        if c.afMode == 0 { parts.append("MF") }
        return parts.joined(separator: "  ·  ")
    }

    // MARK: Exposure

    private var exposureSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Exposure").font(.headline)
                Spacer()
                Button {
                    controller.refreshControls()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Read the settings from the camera again")
            }
            if controller.controls.isEmpty {
                Text("Reading settings from the camera…").font(.callout).foregroundStyle(.secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                ForEach(controller.controls) { control in
                    GridRow {
                        Text(control.title)
                        ControlPicker(control: control) { value in controller.set(control, to: value) }
                    }
                }
            }
            Text("Greyed-out settings are set by the camera's current mode dial position.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Photos

    private var lastPhotos: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Saved this session").font(.headline)
            if controller.recentPhotos.isEmpty {
                Text("Nothing yet. Photos appear here and in Tether Viewer as soon as they're saved.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(controller.recentPhotos.prefix(5)) { photo in
                    HStack {
                        Text(photo.name).font(.callout.monospaced())
                        Text(photo.detail).font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        if let url = photo.url {
                            Button("Show") { controller.reveal(url) }.buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
    }

    // MARK: Experimental

    private var experimental: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("These use commands that others confirmed on the K-1 II and K-3 III. They haven't been tried on the K-1 or KP yet.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Toggle("Live view", isOn: Binding(get: { controller.liveViewActive }, set: { controller.setLiveView($0) }))
                Spacer()
                Text("Focus")
                Button("◀◀◀") { controller.focus(steps: -5) }.help("Nearer, large step")
                Button("◀◀") { controller.focus(steps: -2) }.help("Nearer")
                Button("◀") { controller.focus(steps: -1) }.help("Nearer, small step")
                Button("AF") { controller.autofocus() }.help("Autofocus without taking a photo")
                Button("▶") { controller.focus(steps: 1) }.help("Farther, small step")
                Button("▶▶") { controller.focus(steps: 2) }.help("Farther")
                Button("▶▶▶") { controller.focus(steps: 5) }.help("Farther, large step")
            }
            Toggle("Reverse focus direction", isOn: $settings.reverseFocus)
                .onChange(of: settings.reverseFocus) { _, _ in controller.settingsChanged() }
            if controller.liveViewActive {
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(Color.black)
                    if let image = controller.liveViewImage {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    } else {
                        ProgressView()
                    }
                }
                .frame(minHeight: 280)
            }
        }
        .padding(.top, 6)
    }

    // MARK: Log

    private var logView: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(controller.logLines.suffix(200).enumerated()), id: \.offset) { item in
                            Text(item.element)
                                .font(.system(size: 10.5, design: .monospaced))
                                .textSelection(.enabled)
                                .id(item.offset)
                        }
                    }
                }
                .frame(height: 170)
                .onChange(of: controller.logLines.count) { _, _ in
                    proxy.scrollTo(min(199, controller.logLines.count - 1), anchor: .bottom)
                }
            }
            HStack {
                Button("Run Camera Check") { controller.runCameraCheck() }
                Toggle("Detailed log", isOn: $settings.verboseLogging)
                    .onChange(of: settings.verboseLogging) { _, _ in controller.settingsChanged() }
                Spacer()
                Button("Show Log Files") { controller.revealLogs() }
            }
        }
        .padding(.top, 6)
    }
}

/// A menu of the values the camera says it accepts.
struct ControlPicker: View {
    let control: ExposureControl
    let onChange: (Int64) -> Void

    var body: some View {
        if control.allowed.count > 1 {
            Picker("", selection: Binding(get: { control.current }, set: { onChange($0) })) {
                if !control.allowed.contains(control.current) {
                    Text(control.currentLabel).tag(control.current)
                }
                ForEach(Array(control.allowed.enumerated()), id: \.offset) { item in
                    Text(control.labels[item.offset]).tag(item.element)
                }
            }
            .labelsHidden()
            .frame(width: 160)
            .disabled(!control.changeable)
        } else {
            Text(control.currentLabel).foregroundStyle(.secondary)
        }
    }
}
