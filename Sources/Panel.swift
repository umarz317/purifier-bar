import ServiceManagement
import SwiftUI

/// The icon's orange, darkened so white button text stays readable on it.
/// Only setup uses it: on the dashboard the air reading is the one thing in color.
private let brand = Color(red: 0.78, green: 0.29, blue: 0.04)

struct Panel: View {
    @Bindable var store: Store

    var body: some View {
        VStack(spacing: 18) {
            if store.setup {
                SetupView(store: store)
            } else if store.offline {
                OfflineView(store: store)
            } else if let state = store.state {
                Dashboard(store: store, state: state)
            } else if store.error == nil {
                Header(store: store) {}
                AirDial(pm25: nil) { ProgressView() }
            }
            if let error = store.error {
                Label { Text(error) } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(AirBand.red.color)
                }
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            footer
        }
        .padding(18)
        .frame(width: 300)
        .task { await store.refresh() }
    }

    private var footer: some View {
        HStack {
            if !store.setup {
                IconButton("Settings", "gearshape") { store.setup = true }
            } else if store.connected {
                IconButton("Back", "chevron.left") { store.cancelLogin(); store.setup = false }
            }
            Spacer()
            IconButton("Quit Purifier Bar", "rectangle.portrait.and.arrow.right") { NSApplication.shared.terminate(nil) }
        }
    }
}

// MARK: - Dashboard

struct Dashboard: View {
    let store: Store
    let state: PurifierState
    @State private var fan = 0.0

    var body: some View {
        Header(store: store) {
            IconButton(state.power ? "Turn off" : "Turn on", "power", on: state.power) {
                store.set(.power, !state.power) { $0.power.toggle() }
            }
        }

        AirDial(pm25: state.pm25, active: state.power) {
            Text("\(state.pm25)")
                .font(.system(size: state.pm25 > 99 ? 48 : 60, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(state.power ? .primary : .secondary)
                .accessibilityLabel("PM2.5: \(state.pm25) micrograms per cubic meter")
        }
        .help("PM2.5 in µg/m³")

        VStack(spacing: 14) {
            Picker("Mode", selection: Binding(get: { state.mode }, set: { mode in store.set(.mode, mode) { $0.mode = mode } })) {
                Text("Auto").tag(0)
                Text("Sleep").tag(1)
                Text("Manual").tag(2)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.large).fillWidth()

            if state.mode == 2 {
                HStack {
                    Image(systemName: "fan").font(.caption)
                    Slider(value: $fan, in: 0...14) { Text("Fan speed") } onEditingChanged: { dragging in
                        guard !dragging else { return }
                        let level = Int(fan.rounded())
                        store.set(.favoriteLevel, level) { $0.favoriteLevel = level }
                    }
                    .labelsHidden()
                    .tint(.secondary)
                    Image(systemName: "fan.fill")
                }
                .foregroundStyle(.secondary)
                .onAppear { fan = Double(state.favoriteLevel) }
                .onChange(of: state.favoriteLevel) { fan = Double($1) }
            }

            HStack(spacing: 8) {
                IconButton("Display: \(["off", "dim", "on"][brightness])", ["eye.slash", "sun.min.fill", "sun.max.fill"][brightness],
                           on: brightness > 0) {
                    let next = (brightness + 2) % 3  // On → Dim → Off → On
                    store.set(.brightness, next) { $0.brightness = next }
                }
                IconButton("Beep: \(state.buzzer ? "on" : "off")", state.buzzer ? "bell.fill" : "bell.slash", on: state.buzzer) {
                    store.set(.buzzer, !state.buzzer) { $0.buzzer.toggle() }
                }
                IconButton("Child lock: \(state.childLock ? "on" : "off")", state.childLock ? "lock.fill" : "lock.open", on: state.childLock) {
                    store.set(.childLock, !state.childLock) { $0.childLock.toggle() }
                }
                Spacer()
                Label("\(state.filterLife)%", systemImage: state.filterLife < 10 ? "exclamationmark.triangle.fill" : "air.purifier")
                    .font(.system(.body, design: .rounded).weight(.medium))
                    .foregroundStyle(state.filterLife < 10 ? AirBand.red.color : .primary)
                    .help("Filter life left")
                    .accessibilityLabel("Filter life: \(state.filterLife)%")
            }
        }
        .disabled(!state.power)
    }

    private var brightness: Int { min(max(state.brightness, 0), 2) }
}

struct OfflineView: View {
    let store: Store

    var body: some View {
        Header(store: store) {}

        AirDial(pm25: nil) {
            Image(systemName: "wifi.slash").font(.system(size: 40, weight: .medium)).foregroundStyle(.secondary)
                .accessibilityLabel("Offline")
        }

        VStack(spacing: 12) {
            if let lastSeen = store.lastSeen {
                Text("Last seen \(Text(lastSeen, style: .relative)) ago")
            } else {
                Text("Offline")
            }
            Button { Task { await store.retry() } } label: {
                // Both stay in the layout so the button keeps its height.
                ZStack {
                    Text("Retry").opacity(store.retrying ? 0 : 1)
                    if store.retrying { ProgressView().controlSize(.small) }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).tint(brand)
            .disabled(store.retrying)
            if store.remote == nil {
                Button {
                    store.setup = true
                    store.signIn()
                } label: {
                    Label("Turn on remote access", systemImage: "icloud").frame(maxWidth: .infinity)
                }
            }
        }
        .controlSize(.large)
    }
}

// MARK: - Shared pieces

private struct Header<Trailing: View>: View {
    let store: Store
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack {
            Text(store.name.isEmpty ? "Air Purifier" : store.name).font(.headline).lineLimit(1)
            if store.viaCloud, !store.offline {
                Image(systemName: "icloud").foregroundStyle(.secondary)
                    .help("Away from home: via Xiaomi cloud")
                    .accessibilityLabel("Connected through Xiaomi cloud")
            }
            Spacer()
            trailing
        }
        .frame(height: 32)
    }
}

/// A round icon-only button. On is a filled circle; off is the bare icon.
private struct IconButton: View {
    let title: String, icon: String, on: Bool, action: () -> Void
    @State private var hovering = false

    init(_ title: String, _ icon: String, on: Bool = false, action: @escaping () -> Void) {
        (self.title, self.icon, self.on, self.action) = (title, icon, on, action)
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color.primary.opacity((on ? 0.16 : 0) + (hovering ? 0.08 : 0))))
                .foregroundStyle(on || hovering ? .primary : .secondary)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private extension View {
    /// Segmented pickers hug their labels unless told otherwise, which needs macOS 26.
    @ViewBuilder func fillWidth() -> some View {
        if #available(macOS 26, *) { buttonSizing(.flexible) } else { self }
    }
}

/// Mi Home / China PM2.5 bands, with darker shades in light mode so the dots stay visible.
enum AirBand {
    case green, yellow, orange, red, purple

    init(pm25: Int) {
        self = switch pm25 {
        case ..<35: .green
        case ..<75: .yellow
        case ..<115: .orange
        case ..<150: .red
        default: .purple
        }
    }

    var color: Color {
        let (light, dark): (Int, Int) = switch self {
        case .green: (0x1A8240, 0x3DD169)
        case .yellow: (0x9A6F00, 0xFFD02E)
        case .orange: (0xC25200, 0xFF9838)
        case .red: (0xC62828, 0xFF6059)
        case .purple: (0x7B2FBE, 0xC587FF)
        }
        return Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

/// The app icon's particles as a gauge around the reading. `pm25` is nil when there's no reading.
private struct AirDial<Center: View>: View {
    let pm25: Int?
    var active = true
    @ViewBuilder let center: Center
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            AirDots(level: min(Double(pm25 ?? 0) / 150, 1))
                .fill(pm25 != nil && active ? AnyShapeStyle(AirBand(pm25: pm25!).color) : AnyShapeStyle(.tertiary))
                .accessibilityHidden(true)
            center
        }
        .frame(width: 208, height: 208)
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : .smooth, value: pm25)
    }
}

/// Dirty air in on the left, clean air out on the right: the dots grow with the pollution level (0...1).
private struct AirDots: Shape {
    var level: Double
    var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let n = 15, step = rect.width / Double(n)
        var path = Path()
        for row in 0..<n {
            for col in 0..<n {
                let p = CGPoint(x: rect.minX + step * (Double(col) + 0.5), y: rect.minY + step * (Double(row) + 0.5))
                let distance = hypot(p.x - rect.midX, p.y - rect.midY) / (rect.width / 2)
                guard distance > 0.58, distance < 0.98 else { continue }  // the hole holds the reading
                let across = Double(col) / Double(n - 1)
                let r = step * (0.12 + 0.33 * pow(max(level, 0), 0.6) * (1 - 0.75 * across))
                path.addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
            }
        }
        return path
    }
}

// MARK: - Setup

struct SetupView: View {
    @Bindable var store: Store
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(spacing: 14) {
            switch store.login {
            case .idle where store.connected:
                HStack(spacing: 8) {
                    Text(store.name.isEmpty ? "Air Purifier" : store.name).font(.headline).lineLimit(1)
                        .help(store.host)
                    if store.remote != nil {
                        Image(systemName: "icloud").foregroundStyle(.secondary)
                            .help("Remote access on").accessibilityLabel("Remote access on")
                    }
                    Spacer()
                }
                .frame(height: 32)
                Toggle(isOn: $openAtLogin) {
                    Text("Open at login").frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch).tint(brand)
                .onChange(of: openAtLogin) { _, on in
                    guard on != (SMAppService.mainApp.status == .enabled) else { return }
                    do {
                        try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                    } catch {
                        store.error = error.localizedDescription
                        openAtLogin = SMAppService.mainApp.status == .enabled
                    }
                }
                Button(action: store.signIn) {
                    Label(store.remote == nil ? "Turn on remote access" : "Change purifier", systemImage: "qrcode")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                manualButton

            case .idle:
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: 96, height: 96)
                    .accessibilityHidden(true)
                Button(action: store.signIn) {
                    Label("Sign in with Mi Home", systemImage: "qrcode").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(brand).controlSize(.large)
                manualButton

            case .loading, .searching:
                ProgressView().frame(height: 216)
                cancelButton

            case .qr(let image):
                Image(nsImage: image)
                    .resizable().interpolation(.none)
                    .frame(width: 200, height: 200)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 14).fill(.white))
                    .accessibilityLabel("Sign-in QR code")
                Text("Scan with Mi Home").font(.headline)
                cancelButton

            case .pick(let devices):
                VStack(spacing: 6) {
                    ForEach(devices) { device in
                        Button { store.use(device) } label: {
                            HStack {
                                Text(device.name)
                                Spacer()
                                Text(device.ip.isEmpty ? "Offline" : device.ip).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .controlSize(.large)
                    }
                }
                cancelButton

            case .manual:
                Form {
                    TextField("IP address", text: $store.host)
                    SecureField("Token", text: $store.token)
                }
                .textFieldStyle(.roundedBorder)
                HStack {
                    cancelButton
                    Spacer()
                    Button("Connect") { store.connect(manual: true) }.keyboardShortcut(.defaultAction).tint(brand)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var manualButton: some View {
        Button("Enter IP and token") { store.login = .manual }.buttonStyle(.borderless).foregroundStyle(.primary)
    }

    private var cancelButton: some View {
        Button("Cancel", action: store.cancelLogin).buttonStyle(.borderless).foregroundStyle(.primary).keyboardShortcut(.cancelAction)
    }
}
