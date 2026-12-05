#!/bin/bash
# NetSpeed v5.1 — speed live + Ping Monitor + Wi-Fi (n/ac/ax/be) + IP + Speed Test + pop-up AirDrop
# Install / update:  bash netspeed-install.sh
# Uninstall:         bash netspeed-install.sh uninstall
set -e

NAME="NetSpeed"
LABEL="com.fathir.netspeed"
APP="$HOME/Applications/$NAME.app"
OLD_DIR="$HOME/Applications/NetSpeed"          # lokasi versi lama (v1–v3)
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

stop_app() {
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  pkill -x "$NAME" 2>/dev/null || true
  pkill -x netspeed 2>/dev/null || true
}

if [ "$1" = "uninstall" ]; then
  stop_app
  rm -f "$PLIST"
  rm -rf "$APP" "$OLD_DIR"
  echo "🗑️  NetSpeed sudah dihapus."
  exit 0
fi

if ! command -v swiftc >/dev/null 2>&1; then
  echo "⚠️  Swift compiler belum ada. Install Command Line Tools dulu:"
  echo "    xcode-select --install"
  exit 1
fi

stop_app
rm -rf "$APP" "$OLD_DIR"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$HOME/Library/LaunchAgents"

cat > "$APP/Contents/Resources/netspeed.swift" <<'SWIFT'
import Cocoa
import CoreWLAN
import CoreLocation
import UserNotifications

// MARK: - Network helpers

enum Net {
    static func readBytes() -> (UInt32, UInt32) {
        var inB: UInt32 = 0
        var outB: UInt32 = 0
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return (0, 0) }
        defer { freeifaddrs(ifap) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let ifa = cur.pointee
            if let addr = ifa.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_LINK),
               let data = ifa.ifa_data {
                let name = String(cString: ifa.ifa_name)
                if name.hasPrefix("en") {
                    let d = data.assumingMemoryBound(to: if_data.self).pointee
                    inB = inB &+ d.ifi_ibytes
                    outB = outB &+ d.ifi_obytes
                }
            }
            ptr = ifa.ifa_next
        }
        return (inB, outB)
    }

    /// Bytes in/out of one exact interface (e.g. awdl0 = AirDrop)
    static func readBytes(exact iface: String) -> (UInt32, UInt32) {
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return (0, 0) }
        defer { freeifaddrs(ifap) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let ifa = cur.pointee
            if let addr = ifa.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_LINK),
               let data = ifa.ifa_data,
               String(cString: ifa.ifa_name) == iface {
                let d = data.assumingMemoryBound(to: if_data.self).pointee
                return (d.ifi_ibytes, d.ifi_obytes)
            }
            ptr = ifa.ifa_next
        }
        return (0, 0)
    }

    static func size(_ bytes: Double) -> String {
        if bytes >= 1_073_741_824 { return String(format: "%.2f GB", bytes / 1_073_741_824) }
        if bytes >= 1_048_576 { return String(format: "%.1f MB", bytes / 1_048_576) }
        return String(format: "%.0f KB", bytes / 1024)
    }

    static func speed(_ bytesPerSec: Double) -> String {
        if bytesPerSec >= 1_048_576 { return String(format: "%.1f MB/s", bytesPerSec / 1_048_576) }
        return String(format: "%.0f KB/s", bytesPerSec / 1024)
    }

    static func clock(_ s: TimeInterval) -> String {
        let t = max(0, Int(s))
        return String(format: "%d:%02d", t / 60, t % 60)
    }

    /// First IPv4 address on a physical interface (en*)
    static func localIP() -> String? {
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return nil }
        defer { freeifaddrs(ifap) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let ifa = cur.pointee
            let name = String(cString: ifa.ifa_name)
            if name.hasPrefix("en"), let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    if !ip.hasPrefix("169.254") { return ip }
                }
            }
            ptr = ifa.ifa_next
        }
        return nil
    }

    /// One ICMP ping, returns milliseconds or nil
    static func ping(_ host: String) -> Double? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/sbin/ping")
        p.arguments = ["-c", "1", "-t", "2", host]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0,
              let out = String(data: data, encoding: .utf8),
              let r = out.range(of: "time=") else { return nil }
        let rest = out[r.upperBound...]
        let num = rest.prefix { $0.isNumber || $0 == "." }
        return Double(num)
    }
}

struct WifiInfo {
    var ssid: String?
    var phy: String
    var band: String
    var channel: Int
    var width: String
    var rssi: Int
    var noise: Int
    var txRate: Double

    var quality: String {
        if rssi >= -55 { return "Sangat bagus" }
        if rssi >= -67 { return "Bagus" }
        if rssi >= -75 { return "Lumayan" }
        return "Lemah"
    }
    var dot: String {
        if rssi >= -67 { return "🟢" }
        if rssi >= -75 { return "🟡" }
        return "🔴"
    }

    static func read() -> WifiInfo? {
        guard let iface = CWWiFiClient.shared().interface(), iface.powerOn() else { return nil }
        let rssi = iface.rssiValue()
        guard rssi != 0 else { return nil }                  // not connected

        let phy: String
        switch iface.activePHYMode().rawValue {
        case 1: phy = "802.11a"
        case 2: phy = "802.11b"
        case 3: phy = "802.11g"
        case 4: phy = "Wi-Fi 4 (802.11n)"
        case 5: phy = "Wi-Fi 5 (802.11ac)"
        case 6: phy = "Wi-Fi 6 (802.11ax)"
        case 7: phy = "Wi-Fi 7 (802.11be)"
        default: phy = "Tidak diketahui"
        }

        var band = "?"
        var channel = 0
        var width = "?"
        if let ch = iface.wlanChannel() {
            channel = ch.channelNumber
            switch ch.channelBand.rawValue {
            case 1: band = "2.4 GHz"
            case 2: band = "5 GHz"
            case 3: band = "6 GHz"
            default: band = "?"
            }
            switch ch.channelWidth.rawValue {
            case 1: width = "20 MHz"
            case 2: width = "40 MHz"
            case 3: width = "80 MHz"
            case 4: width = "160 MHz"
            case 5: width = "320 MHz"
            default: width = "?"
            }
        }

        return WifiInfo(ssid: iface.ssid(), phy: phy, band: band, channel: channel, width: width,
                        rssi: rssi, noise: iface.noiseMeasurement(), txRate: iface.transmitRate())
    }
}

// MARK: - Speedometer view

final class GaugeView: NSView {
    static let maxMbps = 500.0
    static let ticks: [Double] = [0, 5, 10, 25, 50, 100, 250, 500]

    var target: Double = 0
    private var shown: Double = 0
    var phase = "Siap tes" { didSet { needsDisplay = true } }
    var resultLine = "" { didSet { needsDisplay = true } }
    var onStart: (() -> Void)?
    let button = NSButton(title: "⚡ Mulai Tes", target: nil, action: nil)
    private var anim: Timer?
    private let startAngle: CGFloat = 225
    private let sweep: CGFloat = 270

    override init(frame: NSRect) {
        super.init(frame: frame)
        button.bezelStyle = .rounded
        button.target = self
        button.action = #selector(tapStart)
        button.frame = NSRect(x: (frame.width - 130) / 2, y: 10, width: 130, height: 28)
        addSubview(button)
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.step() }
        RunLoop.main.add(t, forMode: .common)
        anim = t
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func tapStart() { onStart?() }

    func reset() { target = 0; shown = 0; needsDisplay = true }

    private func step() {
        let diff = target - shown
        if abs(diff) < 0.02 {
            if shown != target { shown = target; needsDisplay = true }
            return
        }
        shown += diff * 0.12
        needsDisplay = true
    }

    private func frac(_ v: Double) -> CGFloat {
        CGFloat(min(1, log10(1 + max(0, v)) / log10(1 + Self.maxMbps)))
    }
    private func angle(for v: Double) -> CGFloat { startAngle - sweep * frac(v) }

    override func draw(_ dirtyRect: NSRect) {
        let c = NSPoint(x: bounds.midX, y: 150)
        let radius: CGFloat = 85

        let bg = NSBezierPath()
        bg.appendArc(withCenter: c, radius: radius, startAngle: startAngle,
                     endAngle: startAngle - sweep, clockwise: true)
        bg.lineWidth = 12
        bg.lineCapStyle = .round
        NSColor.quaternaryLabelColor.setStroke()
        bg.stroke()

        let f = frac(shown)
        let a = angle(for: shown)
        if f > 0.002 {
            let p = NSBezierPath()
            p.appendArc(withCenter: c, radius: radius, startAngle: startAngle, endAngle: a, clockwise: true)
            p.lineWidth = 12
            p.lineCapStyle = .round
            (NSColor.systemTeal.blended(withFraction: f, of: .systemPurple) ?? .systemTeal).setStroke()
            p.stroke()
        }

        let tickAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        for t in Self.ticks {
            let rad = angle(for: t) * .pi / 180
            let s = String(Int(t))
            let size = s.size(withAttributes: tickAttrs)
            let lr = radius - 24
            s.draw(at: NSPoint(x: c.x + cos(rad) * lr - size.width / 2,
                               y: c.y + sin(rad) * lr - size.height / 2), withAttributes: tickAttrs)
        }

        let rad = a * .pi / 180
        let needle = NSBezierPath()
        needle.move(to: c)
        needle.line(to: NSPoint(x: c.x + cos(rad) * (radius - 12), y: c.y + sin(rad) * (radius - 12)))
        needle.lineWidth = 3
        needle.lineCapStyle = .round
        NSColor.labelColor.setStroke()
        needle.stroke()
        NSColor.labelColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: c.x - 6, y: c.y - 6, width: 12, height: 12)).fill()

        drawCentered(String(format: shown >= 100 ? "%.0f" : "%.1f", shown), y: c.y - 70,
                     font: NSFont.monospacedDigitSystemFont(ofSize: 28, weight: .bold), color: .labelColor)
        drawCentered("Mbps · \(phase)", y: c.y - 86,
                     font: .systemFont(ofSize: 11, weight: .medium), color: .secondaryLabelColor)
        if !resultLine.isEmpty {
            drawCentered(resultLine, y: 44,
                         font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), color: .labelColor)
        }
    }

    private func drawCentered(_ s: String, y: CGFloat, font: NSFont, color: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = s.size(withAttributes: attrs)
        s.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: y), withAttributes: attrs)
    }
}

// MARK: - AirDrop pop-up view

final class AirDropView: NSView {
    var title = "📲 AirDrop"
    var speed: Double = 0          // bytes/s
    var total: Double = 0          // bytes
    var elapsed: TimeInterval = 0
    var history: [Double] = []
    var done = false
    var summary = ""
    var onClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) { onClick?() }

    override func draw(_ dirtyRect: NSRect) {
        let pad: CGFloat = 14
        let h = bounds.height

        text(title, x: pad, y: h - 26, font: .systemFont(ofSize: 12, weight: .semibold),
             color: .secondaryLabelColor)
        text(done ? "✅ Selesai" : Net.speed(speed), x: pad, y: h - 60,
             font: NSFont.monospacedDigitSystemFont(ofSize: 24, weight: .bold), color: .labelColor)
        let line = done ? summary : "Total \(Net.size(total))  ·  \(Net.clock(elapsed))"
        text(line, x: pad, y: h - 78, font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
             color: .secondaryLabelColor)

        // Sparkline of the transfer speed
        let sr = NSRect(x: pad, y: 10, width: bounds.width - pad * 2, height: 24)
        guard history.count > 1 else { return }
        let maxV = max(history.max() ?? 1, 1)
        let slots = 40
        let step = sr.width / CGFloat(slots - 1)
        let offset = slots - history.count
        let line2 = NSBezierPath()
        var lastPoint = NSPoint.zero
        var firstPoint = NSPoint.zero
        for (i, v) in history.enumerated() {
            let pt = NSPoint(x: sr.minX + CGFloat(i + offset) * step,
                             y: sr.minY + CGFloat(v / maxV) * sr.height)
            if i == 0 { line2.move(to: pt); firstPoint = pt } else { line2.line(to: pt) }
            lastPoint = pt
        }
        let fill = line2.copy() as! NSBezierPath
        fill.line(to: NSPoint(x: lastPoint.x, y: sr.minY))
        fill.line(to: NSPoint(x: firstPoint.x, y: sr.minY))
        fill.close()
        NSColor.controlAccentColor.withAlphaComponent(0.2).setFill()
        fill.fill()
        line2.lineWidth = 2
        line2.lineJoinStyle = .round
        NSColor.controlAccentColor.setStroke()
        line2.stroke()
    }

    private func text(_ s: String, x: CGFloat, y: CGFloat, font: NSFont, color: NSColor) {
        s.draw(at: NSPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: color])
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    private var item: NSStatusItem!
    private var timers: [Timer] = []
    private let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    private let location = CLLocationManager()       // needed by macOS to read the Wi-Fi name (SSID)

    // Live speed
    private var lastIn: UInt32 = 0
    private var lastOut: UInt32 = 0
    private var lastTime = Date()
    private var lastUp: Double = 0
    private var lastDown: Double = 0

    // Ping monitor
    private var pingMs: Double?
    private var pingHost = "Cloudflare"
    private var pingHistory: [Bool] = []
    private var failStreak = 0
    private var isOffline = false
    private var offlineSince: Date?
    private var pingBusy = false

    // Wi-Fi + IP
    private var wifi: WifiInfo?
    private var localIP: String?
    private var publicIP: String?

    // Speed test
    private var testing = false
    private let popover = NSPopover()
    private let gauge = GaugeView(frame: NSRect(x: 0, y: 0, width: 280, height: 260))
    private var sampler: Timer?
    private var sIn: UInt32 = 0
    private var sOut: UInt32 = 0
    private var sTime = Date()
    private var testLines: [String] = []
    private var testTime: String?

    // AirDrop monitor (awdl0)
    private var aIn: UInt32 = 0
    private var aOut: UInt32 = 0
    private var aTime = Date()
    private var adActive = false
    private var adHigh = 0
    private var adLow = 0
    private var adStart = Date()
    private var adRecv: Double = 0
    private var adSent: Double = 0
    private var adHist: [Double] = []
    private var adPanel: NSPanel?
    private let adView = AirDropView(frame: NSRect(x: 0, y: 0, width: 300, height: 118))
    private var adHideWork: DispatchWorkItem?
    private var airdropPopup: Bool {
        get { UserDefaults.standard.object(forKey: "airdropPopup") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "airdropPopup") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu

        let vc = NSViewController()
        vc.view = gauge
        popover.contentViewController = vc
        popover.contentSize = gauge.frame.size
        popover.behavior = .transient
        gauge.onStart = { [weak self] in self?.startTest() }

        let nc = UNUserNotificationCenter.current()
        nc.delegate = self
        nc.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        location.requestWhenInUseAuthorization()

        (lastIn, lastOut) = Net.readBytes()
        lastTime = Date()
        refreshNetworkInfo()
        refreshPublicIP()
        refreshTitle()

        (aIn, aOut) = Net.readBytes(exact: "awdl0")
        aTime = Date()
        adView.onClick = { [weak self] in self?.hideAirDrop(after: 0) }

        schedule(1) { [weak self] in self?.tick() }
        schedule(0.5) { [weak self] in self?.airdropTick() }
        schedule(5) { [weak self] in self?.runPing() }
        schedule(5) { [weak self] in self?.refreshNetworkInfo() }
        schedule(300) { [weak self] in self?.refreshPublicIP() }
        runPing()
    }

    private func schedule(_ interval: TimeInterval, _ action: @escaping () -> Void) {
        let t = Timer(timeInterval: interval, repeats: true) { _ in action() }
        RunLoop.main.add(t, forMode: .common)
        timers.append(t)
    }

    // MARK: Live speed

    private func tick() {
        let (inB, outB) = Net.readBytes()
        let now = Date()
        let dt = max(now.timeIntervalSince(lastTime), 0.001)
        lastDown = Double(inB &- lastIn) / dt
        lastUp = Double(outB &- lastOut) / dt
        lastIn = inB
        lastOut = outB
        lastTime = now
        refreshTitle()
    }

    private func refreshTitle() {
        let text: String
        if isOffline {
            text = "🔴 Offline"
        } else {
            let prefix = (adActive ? "📲 " : "") + (testing ? "⚡ " : "")
            text = "\(prefix)↑\(Self.format(lastUp)) ↓\(Self.format(lastDown))"
        }
        item.button?.attributedTitle = NSAttributedString(string: text, attributes: [.font: font])
    }

    static func format(_ bytesPerSec: Double) -> String {
        // Compact: "3K", "850K", "1.4M" (per second)
        if bytesPerSec >= 1_048_576 { return String(format: "%.1fM", bytesPerSec / 1_048_576) }
        return String(format: "%.0fK", bytesPerSec / 1024)
    }

    // MARK: AirDrop monitor

    private func airdropTick() {
        let (i, o) = Net.readBytes(exact: "awdl0")
        let now = Date()
        let dt = max(now.timeIntervalSince(aTime), 0.001)
        let dIn = Double(i &- aIn)
        let dOut = Double(o &- aOut)
        aIn = i
        aOut = o
        aTime = now
        let rate = (dIn + dOut) / dt

        if !adActive {
            adHigh = rate > 200_000 ? adHigh + 1 : 0          // >200 KB/s selama ±1 detik
            if adHigh >= 2 { beginAirDrop(now: now, firstIn: dIn, firstOut: dOut, rate: rate) }
            return
        }

        adRecv += dIn
        adSent += dOut
        adHist.append(rate)
        if adHist.count > 40 { adHist.removeFirst(adHist.count - 40) }
        adLow = rate < 20_000 ? adLow + 1 : 0

        adView.title = adRecv >= adSent ? "📲 AirDrop · Menerima" : "📲 AirDrop · Mengirim"
        adView.speed = rate
        adView.total = adRecv + adSent
        adView.elapsed = now.timeIntervalSince(adStart)
        adView.history = adHist
        adView.needsDisplay = true

        if adLow >= 6 { finishAirDrop(now: now) }              // sepi ±3 detik → selesai
    }

    private func beginAirDrop(now: Date, firstIn: Double, firstOut: Double, rate: Double) {
        adActive = true
        adHigh = 0
        adLow = 0
        adStart = now.addingTimeInterval(-1)
        adRecv = firstIn
        adSent = firstOut
        adHist = [rate]
        adHideWork?.cancel()
        adView.done = false
        adView.summary = ""
        refreshTitle()
        if airdropPopup { showAirDrop() }
    }

    private func finishAirDrop(now: Date) {
        adActive = false
        let total = adRecv + adSent
        let secs = max(now.timeIntervalSince(adStart) - 3, 1)  // exclude the idle tail
        adView.done = true
        adView.summary = "\(Net.size(total)) · \(Net.clock(secs)) · rata-rata \(Net.speed(total / secs))"
        adView.needsDisplay = true
        refreshTitle()
        hideAirDrop(after: 5)
    }

    private func showAirDrop() {
        if adPanel == nil {
            let p = NSPanel(contentRect: adView.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.isFloatingPanel = true
            p.level = .statusBar
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            let fx = NSVisualEffectView(frame: adView.frame)
            fx.material = .hudWindow
            fx.blendingMode = .behindWindow
            fx.state = .active
            fx.wantsLayer = true
            fx.layer?.cornerRadius = 14
            fx.layer?.masksToBounds = true
            adView.autoresizingMask = [.width, .height]
            fx.addSubview(adView)
            p.contentView = fx
            adPanel = p
        }
        guard let p = adPanel, let screen = NSScreen.main else { return }
        let vf = screen.visibleFrame
        p.setFrameOrigin(NSPoint(x: vf.maxX - p.frame.width - 12, y: vf.maxY - p.frame.height - 8))
        p.alphaValue = 1
        p.orderFrontRegardless()
    }

    private func hideAirDrop(after delay: TimeInterval) {
        adHideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let p = self.adPanel, !self.adActive || delay == 0 else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.4
                p.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                if self?.adActive == false || delay == 0 { p.orderOut(nil) }
            })
        }
        adHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    @objc private func toggleAirDropPopup() {
        airdropPopup.toggle()
    }

    // MARK: Ping monitor

    private func runPing() {
        guard !pingBusy else { return }
        pingBusy = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var ms = Net.ping("1.1.1.1")
            var host = "Cloudflare"
            if ms == nil {
                ms = Net.ping("8.8.8.8")
                host = "Google"
            }
            let result = ms
            let name = host
            DispatchQueue.main.async { self?.applyPing(result, host: name) }
        }
    }

    private func applyPing(_ ms: Double?, host: String) {
        pingBusy = false
        pingMs = ms
        pingHost = host
        pingHistory.append(ms != nil)
        if pingHistory.count > 20 { pingHistory.removeFirst(pingHistory.count - 20) }

        if ms != nil {
            failStreak = 0
            if isOffline {
                isOffline = false
                let down = offlineSince.map { Self.duration(Date().timeIntervalSince($0)) } ?? "-"
                notify("🟢 Internet kembali", "Sempat putus selama \(down).")
                refreshPublicIP()
            }
        } else {
            failStreak += 1
            if failStreak >= 3 && !isOffline {                 // ±15 detik gagal berturut-turut
                isOffline = true
                offlineSince = Date()
                notify("🔴 Internet putus!", "Ping ke Cloudflare & Google gagal. Cek Wi-Fi atau router.")
            }
        }
        refreshTitle()
    }

    private var lossPercent: Int {
        guard !pingHistory.isEmpty else { return 0 }
        let fails = pingHistory.filter { !$0 }.count
        return Int((Double(fails) / Double(pingHistory.count) * 100).rounded())
    }

    static func duration(_ s: TimeInterval) -> String {
        let total = Int(s)
        if total < 60 { return "\(total) detik" }
        return "\(total / 60)m \(total % 60)d"
    }

    // MARK: Wi-Fi + IP

    private func refreshNetworkInfo() {
        wifi = WifiInfo.read()
        localIP = Net.localIP()
    }

    private func refreshPublicIP() {
        guard let url = URL(string: "https://api.ipify.org") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            let ip = data.flatMap { String(data: $0, encoding: .utf8) }?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async { if let ip, !ip.isEmpty { self?.publicIP = ip } }
        }.resume()
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshNetworkInfo()
        menu.removeAllItems()

        // Internet status
        menu.addItem(header("🌐 Internet"))
        if isOffline {
            let since = offlineSince.map { Self.duration(Date().timeIntervalSince($0)) } ?? "-"
            menu.addItem(info("   🔴 Offline — sudah \(since)"))
        } else if let ms = pingMs {
            let dot = ms < 50 ? "🟢" : (ms < 120 ? "🟡" : "🔴")
            menu.addItem(info(String(format: "   %@ Online · Ping %.0f ms (%@)", dot, ms, pingHost)))
        } else {
            menu.addItem(info("   ⏳ Mengecek…"))
        }
        menu.addItem(info("   Packet loss: \(lossPercent)%  (20 ping terakhir)"))

        // Wi-Fi
        menu.addItem(.separator())
        menu.addItem(header("📶 Wi-Fi"))
        if let w = wifi {
            let name = w.ssid ?? "(nama tersembunyi — izinkan Lokasi)"
            menu.addItem(info("   \(name)"))
            menu.addItem(info("   \(w.phy)"))
            menu.addItem(info("   \(w.band) · Channel \(w.channel) · \(w.width)"))
            menu.addItem(info("   \(w.dot) Sinyal \(w.rssi) dBm (\(w.quality)) · SNR \(w.rssi - w.noise) dB"))
            menu.addItem(info(String(format: "   Link rate %.0f Mbps", w.txRate)))
        } else {
            menu.addItem(info("   Tidak tersambung ke Wi-Fi"))
        }

        // IP
        menu.addItem(.separator())
        menu.addItem(header("🖥 Alamat IP  (klik untuk copy)"))
        menu.addItem(copyItem("   Lokal:  \(localIP ?? "-")", value: localIP))
        menu.addItem(copyItem("   Publik:  \(publicIP ?? "-")", value: publicIP))

        // Speed test
        menu.addItem(.separator())
        let test = NSMenuItem(title: testing ? "⏳ Testing…" : "⚡ Run Speed Test",
                              action: #selector(openSpeedTest), keyEquivalent: "s")
        test.target = self
        test.isEnabled = !testing
        menu.addItem(test)
        for l in testLines { menu.addItem(info("   \(l)")) }
        if let t = testTime { menu.addItem(info("   🕒 Tes terakhir: \(t)")) }

        menu.addItem(.separator())
        let ad = NSMenuItem(title: "📲 Pop-up kecepatan AirDrop", action: #selector(toggleAirDropPopup),
                            keyEquivalent: "")
        ad.target = self
        ad.state = airdropPopup ? .on : .off
        menu.addItem(ad)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit NetSpeed",
                                action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func header(_ s: String) -> NSMenuItem {
        let mi = NSMenuItem(title: s, action: nil, keyEquivalent: "")
        mi.attributedTitle = NSAttributedString(string: s, attributes: [.font: NSFont.boldSystemFont(ofSize: 12)])
        mi.isEnabled = false
        return mi
    }

    private func info(_ s: String) -> NSMenuItem {
        let mi = NSMenuItem(title: s, action: nil, keyEquivalent: "")
        mi.isEnabled = true
        return mi
    }

    private func copyItem(_ title: String, value: String?) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: #selector(copyValue(_:)), keyEquivalent: "")
        mi.target = self
        mi.representedObject = value
        return mi
    }

    @objc private func copyValue(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(v, forType: .string)
    }

    // MARK: Speed test

    @objc private func openSpeedTest() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let button = self.item.button else { return }
            NSApp.activate(ignoringOtherApps: true)
            self.popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            self.startTest()
        }
    }

    private func startTest() {
        guard !testing else { return }
        let tool = "/usr/bin/networkQuality"
        guard FileManager.default.isExecutableFile(atPath: tool) else {
            gauge.phase = "networkQuality tidak tersedia"
            return
        }
        testing = true
        gauge.reset()
        gauge.resultLine = ""
        gauge.phase = "Menyiapkan…"
        gauge.button.title = "Testing…"
        gauge.button.isEnabled = false
        refreshTitle()

        (sIn, sOut) = Net.readBytes()
        sTime = Date()
        let s = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.sample() }
        RunLoop.main.add(s, forMode: .common)
        sampler = s

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var result: [String: Any]?
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = ["-s", "-c"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            do {
                try p.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            } catch {
                result = nil
            }
            DispatchQueue.main.async { self?.finishTest(result) }
        }
    }

    private func sample() {
        let (inB, outB) = Net.readBytes()
        let now = Date()
        let dt = max(now.timeIntervalSince(sTime), 0.001)
        let downMbps = Double(inB &- sIn) * 8 / dt / 1_000_000
        let upMbps = Double(outB &- sOut) * 8 / dt / 1_000_000
        sIn = inB
        sOut = outB
        sTime = now
        if downMbps >= upMbps {
            gauge.target = downMbps
            gauge.phase = "↓ Download…"
        } else {
            gauge.target = upMbps
            gauge.phase = "↑ Upload…"
        }
    }

    private func finishTest(_ r: [String: Any]?) {
        sampler?.invalidate()
        sampler = nil
        func num(_ key: String) -> Double? { (r?[key] as? NSNumber)?.doubleValue }

        if let dl = num("dl_throughput"), let ul = num("ul_throughput") {
            let dlM = dl / 1_000_000
            let ulM = ul / 1_000_000
            testLines = [String(format: "↓ Download:  %.1f Mbps", dlM),
                         String(format: "↑ Upload:  %.1f Mbps", ulM)]
            var line = String(format: "↓ %.1f   ↑ %.1f Mbps", dlM, ulM)
            if let rtt = num("base_rtt") {
                testLines.append(String(format: "⏱ Ping:  %.0f ms", rtt))
                line += String(format: "   ⏱ %.0f ms", rtt)
            }
            if let rpm = num("responsiveness") ?? num("dl_responsiveness") {
                let label = rpm >= 1000 ? "Bagus" : (rpm >= 200 ? "Sedang" : "Lemot")
                testLines.append(String(format: "📶 Responsiveness:  %.0f RPM (%@)", rpm, label))
            }
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            testTime = f.string(from: Date())
            gauge.target = dlM
            gauge.phase = "Selesai ✅"
            gauge.resultLine = line
        } else {
            testLines = ["❌ Tes gagal — cek koneksi"]
            gauge.target = 0
            gauge.phase = "Tes gagal ❌"
            gauge.resultLine = "Cek koneksi internet lalu coba lagi"
        }

        testing = false
        gauge.button.title = "🔁 Tes Lagi"
        gauge.button.isEnabled = true
        refreshTitle()
    }

    // MARK: Notifications

    private func notify(_ title: String, _ body: String) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil)
        UNUserNotificationCenter.current().add(req) { _ in }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler:
                                    @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
SWIFT

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$LABEL</string>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>5.1</string>
  <key>CFBundleVersion</key><string>5</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSLocationUsageDescription</key>
  <string>macOS mewajibkan izin Lokasi supaya NetSpeed bisa membaca nama Wi-Fi (SSID). Lokasi kamu tidak disimpan atau dikirim.</string>
  <key>NSLocationWhenInUseUsageDescription</key>
  <string>macOS mewajibkan izin Lokasi supaya NetSpeed bisa membaca nama Wi-Fi (SSID). Lokasi kamu tidak disimpan atau dikirim.</string>
</dict>
</plist>
PLIST

echo "⚙️  Compiling NetSpeed v5.1..."
swiftc -O "$APP/Contents/Resources/netspeed.swift" -o "$APP/Contents/MacOS/$NAME"
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true

cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/open</string>
    <string>-a</string>
    <string>$APP</string>
  </array>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
PLIST

sleep 1
launchctl bootstrap "gui/$(id -u)" "$PLIST"

echo "✅ NetSpeed v5.1 aktif!"
echo "   Izinkan Notifikasi & Lokasi (untuk nama Wi-Fi) saat diminta."
