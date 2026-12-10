// Tailscale panel: connection, this machine's addresses, the handful of
// preferences worth flipping from a bar, exit-node choice and the tailnet's
// devices -- in the same native card the Wi-Fi and calendar panels use.
//
// Everything goes through the `tailscale` CLI (the standalone app's wrapper at
// /usr/local/bin/tailscale), so there is one implementation of each action on
// this machine and nothing here needs an entitlement:
//
//   status --json    connection state, addresses, peers, health
//   debug prefs      DNS / routes / shields / exit node / LAN access
//   up / down        connect / disconnect (a bare `up` only flips WantRunning)
//   set --<flag>     every toggle in the panel
//
//   tailscale_panel [--anchor-x <px>] [--anchor-y <px>] [--display-id <id>]
//                   [--width <px>] [--radius <px>] [--font <family>]
//                   [--tailscale <path>] [--stay] [...palette]
//
//   tailscale_panel --render-icons <dir> --size <pt> --canvas <w>x<h>
//                   <name>=<0xaarrggbb>[:dim] ...
//
// The second form writes the bar's logo as @2x PNGs, one per state colour, so
// the widget gets the real mark in the active theme without a bundled asset.
// `:dim` draws all nine dots faded, the way Tailscale's own menu-bar icon
// shows a stopped client.
//
// Colours are "#rrggbb" or "0xaarrggbb", the argb form sketchybar uses:
//   --foreground --background --accent --urgent --muted --border

import AppKit
import SwiftUI
import Combine

// MARK: - options

extension NSColor {
    convenience init?(hex: String) {
        var t = hex.lowercased()
        if t.hasPrefix("#") { t.removeFirst() }
        if t.hasPrefix("0x") { t.removeFirst(2) }
        guard let v = UInt32(t, radix: 16) else { return nil }
        let a = t.count == 8 ? CGFloat((v >> 24) & 0xff) / 255 : 1
        self.init(calibratedRed: CGFloat((v >> 16) & 0xff) / 255,
                  green: CGFloat((v >> 8) & 0xff) / 255,
                  blue: CGFloat(v & 0xff) / 255, alpha: a)
    }

    func darker(_ factor: CGFloat) -> NSColor {
        guard let c = usingColorSpace(.deviceRGB) else { return self }
        return NSColor(deviceRed: c.redComponent / factor, green: c.greenComponent / factor,
                       blue: c.blueComponent / factor, alpha: c.alphaComponent)
    }
}

struct Palette {
    var foreground = NSColor(calibratedWhite: 0.88, alpha: 1)
    var background = NSColor(calibratedRed: 0.10, green: 0.09, blue: 0.14, alpha: 1)
    var accent     = NSColor(calibratedRed: 0.61, green: 0.81, blue: 0.85, alpha: 1)
    var urgent     = NSColor(calibratedRed: 0.92, green: 0.44, blue: 0.57, alpha: 1)
    var muted      = NSColor(calibratedWhite: 0.55, alpha: 1)
    var border     = NSColor(calibratedWhite: 0.43, alpha: 1)
}

struct Options {
    var anchorX: CGFloat?
    var anchorY: CGFloat?
    var displayID: UInt32?
    var width: CGFloat = 340
    var radius: CGFloat = 5
    var font = "JetBrainsMono Nerd Font"
    var tailscale = "/usr/local/bin/tailscale"
    var exitOnBlur = true
    var palette = Palette()

    static func parse(_ argv: [String]) -> Options {
        var o = Options()
        var i = 0
        while i < argv.count {
            let next: String? = i + 1 < argv.count ? argv[i + 1] : nil
            var used = true
            switch argv[i] {
            case "--anchor-x":   o.anchorX = next.flatMap(Double.init).map { CGFloat($0) }
            case "--anchor-y":   o.anchorY = next.flatMap(Double.init).map { CGFloat($0) }
            case "--display-id": o.displayID = next.flatMap { UInt32($0) }
            case "--width":      if let d = next.flatMap(Double.init) { o.width = CGFloat(d) }
            case "--radius":     if let d = next.flatMap(Double.init) { o.radius = CGFloat(d) }
            case "--font":       if let v = next { o.font = v }
            case "--tailscale":  if let v = next { o.tailscale = v }
            case "--foreground": if let c = next.flatMap(NSColor.init(hex:)) { o.palette.foreground = c }
            case "--background": if let c = next.flatMap(NSColor.init(hex:)) { o.palette.background = c }
            case "--accent":     if let c = next.flatMap(NSColor.init(hex:)) { o.palette.accent = c }
            case "--urgent":     if let c = next.flatMap(NSColor.init(hex:)) { o.palette.urgent = c }
            case "--muted":      if let c = next.flatMap(NSColor.init(hex:)) { o.palette.muted = c }
            case "--border":     if let c = next.flatMap(NSColor.init(hex:)) { o.palette.border = c }
            case "--stay":       o.exitOnBlur = false; used = false
            default:             used = false
            }
            i += used ? 2 : 1
        }
        return o
    }
}

// MARK: - design tokens (shared with the Wi-Fi panel)

enum T {
    static let caption: CGFloat   = 10
    static let bodySmall: CGFloat = 11
    static let body: CGFloat      = 12
    static let subtitle: CGFloat  = 13
    static let title: CGFloat     = 14

    static let xxs: CGFloat = 2
    static let sm: CGFloat  = 4
    static let md: CGFloat  = 6
    static let lg: CGFloat  = 8
    static let xl: CGFloat  = 10
    static let xxl: CGFloat = 12
    static let popupPadding: CGFloat = 14

    static let normalFillAlpha: CGFloat   = 0.04
    static let hoverFillAlpha: CGFloat    = 0.08
    static let selectedFillAlpha: CGFloat = 0.18
    static let normalBorderAlpha: CGFloat = 0.40
    static let hoverBorderAlpha: CGFloat  = 0.25

    static let devicesMaxHeight: CGFloat = 200
    static let exitMaxHeight: CGFloat = 132
}

struct Theme {
    let palette: Palette
    let font: String
    let radius: CGFloat

    var fg: Color { Color(palette.foreground) }
    var bg: Color { Color(palette.background) }
    var accent: Color { Color(palette.accent) }
    var urgent: Color { Color(palette.urgent) }
    var dim: Color { Color(palette.foreground.darker(1.4)) }
    var dimmer: Color { Color(palette.foreground.darker(1.5)) }
    var hoverFill: Color { fg.opacity(T.hoverFillAlpha) }
    var selectedFill: Color { fg.opacity(T.selectedFillAlpha) }
    var normalFill: Color { fg.opacity(T.normalFillAlpha) }
    var normalBorder: Color { fg.opacity(T.normalBorderAlpha) }
    var hoverBorder: Color { fg.opacity(T.hoverBorderAlpha) }

    func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom(font, size: size).weight(weight)
    }
}

// MARK: - the logo

/// Tailscale's mark: a 3x3 grid of dots, the middle row and the bottom-centre
/// dot solid, the other four faded.
enum Logo {
    static let solid: Set<Int> = [3, 4, 5, 7]
    static let fadedAlpha: CGFloat = 0.4

    /// Dot centres and diameter inside a square of side `side`.
    static func dots(side: CGFloat) -> (diameter: CGFloat, centres: [CGPoint]) {
        let d = side * 0.27
        let gap = (side - 3 * d) / 2
        var out: [CGPoint] = []
        for row in 0..<3 {
            for col in 0..<3 {
                out.append(CGPoint(x: d / 2 + CGFloat(col) * (d + gap),
                                   y: d / 2 + CGFloat(row) * (d + gap)))
            }
        }
        return (d, out)
    }

    /// Writes the mark centred on a `canvas`-sized (points) PNG at 2x.
    static func writePNG(to url: URL, side: CGFloat, canvas: CGSize, color: NSColor, allDim: Bool) -> Bool {
        let scale: CGFloat = 2
        let pw = Int((canvas.width * scale).rounded()), ph = Int((canvas.height * scale).rounded())
        guard pw > 0, ph > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pw, pixelsHigh: ph,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return false }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let cg = ctx.cgContext
        cg.clear(CGRect(x: 0, y: 0, width: pw, height: ph))
        cg.setShouldAntialias(true)
        let s = (side * scale).rounded()
        let ox = ((CGFloat(pw) - s) / 2).rounded(), oy = ((CGFloat(ph) - s) / 2).rounded()
        let (d, centres) = dots(side: s)
        let base = color.usingColorSpace(.deviceRGB) ?? color
        for (i, c) in centres.enumerated() {
            let faded = allDim || !solid.contains(i)
            cg.setFillColor(base.withAlphaComponent(base.alphaComponent * (faded ? fadedAlpha : 1)).cgColor)
            // CG's y axis runs up; the grid was laid out top-down.
            cg.fillEllipse(in: CGRect(x: ox + c.x - d / 2, y: oy + s - c.y - d / 2, width: d, height: d))
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }
}

struct LogoView: View {
    let side: CGFloat
    let color: Color
    let allDim: Bool

    var body: some View {
        let (d, centres) = Logo.dots(side: side)
        ZStack(alignment: .topLeading) {
            ForEach(centres.indices, id: \.self) { i in
                Circle()
                    .fill(color.opacity(allDim || !Logo.solid.contains(i) ? Logo.fadedAlpha : 1))
                    .frame(width: d, height: d)
                    .offset(x: centres[i].x - d / 2, y: centres[i].y - d / 2)
            }
        }
        .frame(width: side, height: side, alignment: .topLeading)
    }
}

// MARK: - model

struct Peer: Identifiable, Equatable {
    let id: String
    let name: String
    let fqdn: String
    let os: String
    let ipv4: String
    let online: Bool
    let active: Bool
    let direct: Bool
    let relay: String
    let lastSeen: Date?
    let exitOption: Bool
    let exitNode: Bool
    let location: String
    let rx: Double
    let tx: Double
    let isMullvad: Bool
}

struct Prefs: Equatable {
    var corpDNS = true
    var routeAll = false
    var shieldsUp = false
    var allowLAN = false
    var exitNodeID = ""
    var wantRunning = false
}

struct Status: Equatable {
    var state = "NoState"
    var hostName = ""
    var fqdn = ""
    var ipv4 = ""
    var ipv6 = ""
    var tailnet = ""
    var suffix = ""
    var version = ""
    var keyExpiry: Date?
    var health: [String] = []
    var authURL = ""
    var peers: [Peer] = []

    var running: Bool { state == "Running" }
    var needsLogin: Bool { state == "NeedsLogin" || state == "NeedsMachineAuth" }
}

enum Parse {
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain = ISO8601DateFormatter()

    static func date(_ any: Any?) -> Date? {
        guard let s = any as? String,
              let d = iso.date(from: s) ?? isoPlain.date(from: s),
              d.timeIntervalSince1970 > 0 else { return nil }
        return d
    }

    static func label(_ fqdn: String) -> String {
        String(fqdn.split(separator: ".").first ?? "")
    }

    static func ipv4(_ any: Any?) -> String {
        (any as? [String])?.first { !$0.contains(":") } ?? ""
    }

    static func status(_ data: Data) -> Status? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var s = Status()
        s.state = root["BackendState"] as? String ?? "NoState"
        s.version = String((root["Version"] as? String ?? "").split(separator: "-").first ?? "")
        s.health = root["Health"] as? [String] ?? []
        s.authURL = root["AuthURL"] as? String ?? ""
        s.suffix = root["MagicDNSSuffix"] as? String ?? ""
        if let tailnet = root["CurrentTailnet"] as? [String: Any] {
            s.tailnet = tailnet["Name"] as? String ?? ""
            if s.suffix.isEmpty { s.suffix = tailnet["MagicDNSSuffix"] as? String ?? "" }
        }
        let ips = root["TailscaleIPs"] as? [String] ?? []
        s.ipv4 = ips.first { !$0.contains(":") } ?? ""
        s.ipv6 = ips.first { $0.contains(":") } ?? ""
        if let me = root["Self"] as? [String: Any] {
            s.hostName = me["HostName"] as? String ?? ""
            s.fqdn = (me["DNSName"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "."))
            s.keyExpiry = date(me["KeyExpiry"])
            if s.ipv4.isEmpty { s.ipv4 = ipv4(me["TailscaleIPs"]) }
        }
        let peers = (root["Peer"] as? [String: Any] ?? [:]).values.compactMap { $0 as? [String: Any] }
        s.peers = peers.map { p in
            let fqdn = (p["DNSName"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let host = p["HostName"] as? String ?? ""
            let label = Parse.label(fqdn)
            var location = ""
            if let loc = p["Location"] as? [String: Any] {
                location = [loc["City"] as? String, loc["Country"] as? String]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
            }
            let tags = p["Tags"] as? [String] ?? []
            return Peer(
                id: p["ID"] as? String ?? fqdn,
                name: label.isEmpty ? host : label,
                fqdn: fqdn,
                os: p["OS"] as? String ?? "",
                ipv4: ipv4(p["TailscaleIPs"]),
                online: p["Online"] as? Bool ?? false,
                active: p["Active"] as? Bool ?? false,
                direct: !(p["CurAddr"] as? String ?? "").isEmpty,
                relay: p["Relay"] as? String ?? "",
                lastSeen: date(p["LastSeen"]),
                exitOption: p["ExitNodeOption"] as? Bool ?? false,
                exitNode: p["ExitNode"] as? Bool ?? false,
                location: location,
                rx: (p["RxBytes"] as? NSNumber)?.doubleValue ?? 0,
                tx: (p["TxBytes"] as? NSNumber)?.doubleValue ?? 0,
                isMullvad: tags.contains("tag:mullvad-exit-node") || fqdn.contains("mullvad.ts.net"))
        }
        return s
    }

    static func prefs(_ data: Data) -> Prefs? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var p = Prefs()
        p.corpDNS = root["CorpDNS"] as? Bool ?? true
        p.routeAll = root["RouteAll"] as? Bool ?? false
        p.shieldsUp = root["ShieldsUp"] as? Bool ?? false
        p.allowLAN = root["ExitNodeAllowLANAccess"] as? Bool ?? false
        p.exitNodeID = root["ExitNodeID"] as? String ?? ""
        p.wantRunning = root["WantRunning"] as? Bool ?? false
        return p
    }
}

enum Fmt {
    static func bytes(_ n: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = n, i = 0
        while v >= 1024 && i < units.count - 1 { v /= 1024; i += 1 }
        return i == 0 ? "\(Int(v)) B" : String(format: v < 10 ? "%.1f %@" : "%.0f %@", v, units[i])
    }

    static func ago(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "offline" }
        let s = max(0, now.timeIntervalSince(date))
        if s < 60 { return "seen just now" }
        if s < 3600 { return "seen \(Int(s / 60))m ago" }
        if s < 86_400 { return "seen \(Int(s / 3600))h ago" }
        return "seen \(Int(s / 86_400))d ago"
    }

    static func expiry(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "Never" }
        let s = date.timeIntervalSince(now)
        if s <= 0 { return "Expired" }
        if s < 3600 { return "in \(Int(s / 60))m" }
        if s < 86_400 { return "in \(Int(s / 3600))h" }
        return "in \(Int(s / 86_400)) days"
    }

    static func osGlyph(_ os: String) -> String {
        switch os.lowercased() {
        case "macos", "ios", "tvos": return "\u{F179}"
        case "linux": return "\u{F17C}"
        case "windows": return "\u{F17A}"
        case "android": return "\u{F17B}"
        case "freebsd", "openbsd": return "\u{F30C}"
        default: return "\u{F0379}"
        }
    }
}

enum Action: Hashable {
    case power, dns, routes, shields, lan, exit(String), login
}

@MainActor
final class TailscaleStore: ObservableObject {
    @Published var status = Status()
    @Published var prefs = Prefs()
    @Published var available = true
    @Published var loaded = false
    @Published var busy: Set<Action> = []
    @Published var failure = ""
    @Published var copied = ""

    let cli: String
    private var copiedReset: DispatchWorkItem?

    init(cli: String) { self.cli = cli }

    var connected: Bool { status.running }

    var exitPeers: [Peer] {
        status.peers.filter(\.exitOption).sorted {
            if $0.online != $1.online { return $0.online }
            if $0.isMullvad != $1.isMullvad { return !$0.isMullvad }
            return ($0.location.isEmpty ? $0.name : $0.location)
                .localizedCaseInsensitiveCompare($1.location.isEmpty ? $1.name : $1.location) == .orderedAscending
        }
    }

    /// Mullvad's few hundred exit nodes are peers too, but they are not
    /// devices anyone owns, so they only show up in the exit-node list.
    var devices: [Peer] {
        status.peers.filter { !$0.isMullvad }.sorted {
            if $0.online != $1.online { return $0.online }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    var currentExit: Peer? {
        status.peers.first { $0.exitNode }
            ?? (prefs.exitNodeID.isEmpty ? nil : status.peers.first { $0.id == prefs.exitNodeID })
    }

    var traffic: (rx: Double, tx: Double) {
        status.peers.reduce((0, 0)) { ($0.0 + $1.rx, $0.1 + $1.tx) }
    }

    func refresh() {
        let cli = self.cli
        DispatchQueue.global(qos: .userInitiated).async {
            let s = Self.run(cli, ["status", "--json"]).flatMap { Parse.status($0.data) }
            let p = Self.run(cli, ["debug", "prefs"]).flatMap { Parse.prefs($0.data) }
            DispatchQueue.main.async {
                self.loaded = true
                self.available = s != nil
                if let s, s != self.status { self.status = s }
                if let p, p != self.prefs { self.prefs = p }
            }
        }
    }

    func perform(_ action: Action) {
        guard !busy.contains(action) else { return }
        let args: [String]
        switch action {
        case .power: args = connected ? ["down"] : ["up"]
        case .dns: args = ["set", "--accept-dns=\(!prefs.corpDNS)"]
        case .routes: args = ["set", "--accept-routes=\(!prefs.routeAll)"]
        case .shields: args = ["set", "--shields-up=\(!prefs.shieldsUp)"]
        case .lan: args = ["set", "--exit-node-allow-lan-access=\(!prefs.allowLAN)"]
        case .exit(let id):
            let ip = status.peers.first { $0.id == id }?.ipv4 ?? ""
            args = ["set", "--exit-node=\(ip)"]
        case .login:
            if let url = URL(string: status.authURL), !status.authURL.isEmpty {
                NSWorkspace.shared.open(url)
            } else {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Tailscale.app"))
            }
            return
        }
        // A bare `up` on a logged-in node only flips WantRunning, but it is the
        // one command here that can sit and wait (on a slow control plane), so
        // it gets a deadline rather than a spinner that never stops.
        if action == .power && !connected && status.needsLogin { perform(.login); return }
        busy.insert(action)
        failure = ""
        optimistic(action)
        let cli = self.cli
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Self.run(cli, args, timeout: action == .power ? 20 : 8)
            DispatchQueue.main.async {
                self.busy.remove(action)
                if let result, result.code != 0 {
                    let line = result.error.split(separator: "\n").last.map(String.init) ?? ""
                    self.failure = line.isEmpty ? "tailscale \(args.joined(separator: " ")) failed" : line
                } else if result == nil {
                    self.failure = "Tailscale did not answer"
                }
                self.refresh()
                Self.notifyBar()
            }
        }
    }

    /// Flip the switch the moment it is clicked; the refresh that follows the
    /// command puts it back if the change did not take.
    private func optimistic(_ action: Action) {
        switch action {
        case .dns: prefs.corpDNS.toggle()
        case .routes: prefs.routeAll.toggle()
        case .shields: prefs.shieldsUp.toggle()
        case .lan: prefs.allowLAN.toggle()
        case .exit(let id): prefs.exitNodeID = id
        default: break
        }
    }

    func copy(_ text: String, key: String) {
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = key
        copiedReset?.cancel()
        let reset = DispatchWorkItem { [weak self] in self?.copied = "" }
        copiedReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: reset)
    }

    func open(_ url: String) {
        if let u = URL(string: url) { NSWorkspace.shared.open(u) }
    }

    /// The bar polls on its own, but a switch flipped here should not wait
    /// for the next tick to recolour the logo.
    nonisolated static func notifyBar() {
        let bin = ["/opt/homebrew/bin/sketchybar", "/usr/local/bin/sketchybar"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
        guard let bin else { return }
        _ = run(bin, ["--trigger", "tailscale_update"], timeout: 3)
    }

    struct Result { let code: Int32; let data: Data; let error: String }

    nonisolated static func run(_ path: String, _ args: [String], timeout: TimeInterval = 6) -> Result? {
        guard FileManager.default.isExecutableFile(atPath: path) else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch { return nil }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        // Drain stderr alongside stdout so neither pipe can fill and stall the CLI.
        var errData = Data()
        let drained = DispatchGroup()
        DispatchQueue.global().async(group: drained) {
            errData = err.fileHandleForReading.readDataToEndOfFile()
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        drained.wait()
        p.waitUntilExit()
        killer.cancel()
        if p.terminationReason == .uncaughtSignal { return nil }
        let errText = String(data: errData, encoding: .utf8) ?? ""
        let cleaned = errText.split(separator: "\n")
            .map { line -> String in
                // The CLI prefixes log lines with a timestamp; the message is what reads.
                let s = String(line)
                if s.count > 20, s.prefix(4).allSatisfy(\.isNumber) { return String(s.dropFirst(20)) }
                return s
            }.joined(separator: "\n")
        return Result(code: p.terminationStatus, data: data, error: cleaned)
    }
}

// MARK: - focus

/// One highlight on screen, driven by keyboard and mouse alike, as in the
/// Wi-Fi panel: hover moves the cursor and the cursor draws.
enum Target: Hashable {
    case power, dns, routes, shields, lan
    case exit(String)
    case peer(String)
    case admin, app
}

// MARK: - chrome

struct SectionHeader: View {
    let text: String
    let theme: Theme
    var trailing: String = ""

    var body: some View {
        HStack {
            Text(text).kerning(1.2)
            Spacer(minLength: 0)
            if !trailing.isEmpty { Text(trailing) }
        }
        .font(theme.mono(T.caption, .bold))
        .foregroundStyle(theme.dim)
        .padding(.top, ceil(T.caption * 0.15))
    }
}

struct Separator: View {
    let theme: Theme
    var body: some View { Rectangle().fill(theme.fg.opacity(0.12)).frame(height: 1) }
}

/// Nerd Font marks paint wider than their advance; rasterising from the ink
/// box keeps SwiftUI from cropping them (see the Wi-Fi panel's Glyph).
struct Glyph: View {
    let text: String
    let size: CGFloat
    let family: String
    var color: Color

    var body: some View {
        if let image = Glyph.rasterise(text, family: family, size: size) {
            Image(nsImage: image).renderingMode(.template).foregroundStyle(color)
        } else {
            Text(text).font(.custom(family, size: size)).foregroundStyle(color)
        }
    }

    @MainActor private static var cache: [String: NSImage?] = [:]

    @MainActor static func rasterise(_ text: String, family: String, size: CGFloat) -> NSImage? {
        let key = "\(text)|\(family)|\(size)"
        if let hit = cache[key] { return hit }
        guard let font = NSFont(name: family, size: size) else { cache[key] = NSImage?.none; return nil }
        let attributed = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.black])
        let line = CTLineCreateWithAttributedString(attributed)
        let ink = CTLineGetImageBounds(line, nil)
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        let width = ceil(max(ink.maxX, attributed.size().width)) + 2
        let height = ceil(ascent + descent) + 2
        guard width > 0, height > 0 else { cache[key] = NSImage?.none; return nil }
        let image = NSImage(size: NSSize(width: width, height: height))
        image.lockFocus()
        if let ctx = NSGraphicsContext.current?.cgContext {
            ctx.textPosition = CGPoint(x: 1, y: descent + 1)
            CTLineDraw(line, ctx)
        }
        image.unlockFocus()
        image.isTemplate = true
        cache[key] = image
        return image
    }
}

struct Switch: View {
    let on: Bool
    let busy: Bool
    let theme: Theme
    var height: CGFloat = 16

    private var width: CGFloat { height * 1.9 }
    private var knob: CGFloat { (height * 0.72).rounded() }
    private var inset: CGFloat { max(1, ((height - knob) / 2).rounded()) }

    var body: some View {
        ZStack(alignment: on ? .trailing : .leading) {
            Capsule()
                .fill(on ? theme.selectedFill : theme.normalFill)
                .overlay(Capsule().strokeBorder(on ? theme.fg : theme.normalBorder, lineWidth: 1))
            Circle()
                .fill(on ? theme.fg : theme.dim)
                .frame(width: knob, height: knob)
                .padding(.horizontal, inset)
        }
        .frame(width: width, height: height)
        .opacity(busy ? 0.5 : 1)
        .animation(.easeOut(duration: 0.12), value: on)
    }
}

/// The row chrome every focusable line shares: no fill at rest, hover fill and
/// border under the cursor, an optional resting fill for "selected".
struct RowChrome: ViewModifier {
    let theme: Theme
    let hot: Bool
    var selected = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: theme.radius)
                    .fill(hot ? theme.hoverFill : (selected ? theme.selectedFill : .clear))
                    .overlay(RoundedRectangle(cornerRadius: theme.radius)
                        .strokeBorder(hot ? theme.hoverBorder : .clear, lineWidth: 1)))
            .animation(.easeOut(duration: 0.06), value: hot)
    }
}

// MARK: - panel

struct PanelView: View {
    @ObservedObject var store: TailscaleStore
    let theme: Theme
    let onClose: () -> Void

    @State private var cursor: Target?
    @State private var phrase = 0
    private let tick = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    private let phrases = ["Tunnelling packets", "Punching holes", "Meshing nodes",
                           "Weaving the tailnet", "Exchanging keys", "Wiring peers"]

    // ------------------------------------------------------------ derived

    private var stateText: String {
        if store.busy.contains(.power) { return store.connected ? "DISCONNECTING…" : "CONNECTING…" }
        if !store.available { return store.loaded ? "NOT RUNNING" : "…" }
        switch store.status.state {
        case "Running": return phrases[phrase % phrases.count].uppercased()
        case "Stopped": return "DISCONNECTED"
        case "Starting": return "STARTING…"
        case "NeedsLogin": return "LOGIN REQUIRED"
        case "NeedsMachineAuth": return "AWAITING APPROVAL"
        default: return store.status.state.uppercased()
        }
    }

    private var logoColor: Color {
        if !store.available || store.status.needsLogin { return theme.urgent }
        return store.connected ? theme.accent : theme.dim
    }

    private var targets: [Target] {
        var out: [Target] = []
        if store.available { out.append(.power) }
        out += [.dns, .routes, .shields]
        if store.connected && !store.exitPeers.isEmpty {
            out.append(.exit(""))
            out += store.exitPeers.map { .exit($0.id) }
            if store.currentExit != nil { out.append(.lan) }
        }
        if store.connected { out += store.devices.map { .peer($0.id) } }
        out += [.admin, .app]
        return out
    }

    private func hot(_ t: Target) -> Bool { cursor == t }

    // ------------------------------------------------------------ body

    var body: some View {
        VStack(alignment: .leading, spacing: T.xxl) {
            hero
            if !store.failure.isEmpty || (store.connected && !store.status.health.isEmpty) {
                notices
            }
            if store.available {
                if store.connected { details }
                Separator(theme: theme)
                options
                if store.connected && !store.exitPeers.isEmpty {
                    Separator(theme: theme)
                    exitNodes
                }
                if store.connected && !store.devices.isEmpty {
                    Separator(theme: theme)
                    devices
                }
            } else if store.loaded {
                Text("The Tailscale app isn't running, so there is nothing to talk to.")
                    .font(theme.mono(T.bodySmall))
                    .foregroundStyle(theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Separator(theme: theme)
            footer
        }
        .padding(T.popupPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.bg)
        .onAppear { store.refresh() }
        .onReceive(tick) { _ in
            store.refresh()
            if store.connected { phrase += 1 }
        }
        .background(KeyCatcher(onMove: move, onActivate: { if let c = cursor { activate(c) } }, onClose: onClose))
    }

    // ------------------------------------------------------------ hero

    private var hero: some View {
        HStack(alignment: .center, spacing: 14) {
            LogoView(side: 24, color: logoColor, allDim: !store.connected)
                .animation(.easeOut(duration: 0.2), value: store.connected)

            VStack(alignment: .leading, spacing: T.xxs) {
                Text(store.status.hostName.isEmpty ? "Tailscale" : store.status.hostName)
                    .font(theme.mono(T.title, .bold))
                    .foregroundStyle(theme.fg)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(stateText)
                    .font(theme.mono(T.caption, .bold))
                    .kerning(1.2)
                    .foregroundStyle(store.status.needsLogin ? theme.urgent : theme.dim)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if store.status.needsLogin {
                textButton("Log in", target: .power) { store.perform(.login) }
            } else if store.available {
                Switch(on: store.connected || (store.busy.contains(.power) && !store.connected),
                       busy: store.busy.contains(.power), theme: theme, height: 22)
                    .padding(6)
                    .overlay(RoundedRectangle(cornerRadius: theme.radius)
                        .strokeBorder(theme.hoverBorder, lineWidth: hot(.power) ? 1 : 0))
                    .contentShape(Rectangle())
                    .onHover { if $0 { cursor = .power } }
                    .onTapGesture { activate(.power) }
                    .help(store.connected ? "Disconnect" : "Connect")
            }
        }
    }

    private var notices: some View {
        VStack(alignment: .leading, spacing: T.sm) {
            if !store.failure.isEmpty { notice(store.failure) }
            if store.connected {
                ForEach(store.status.health.prefix(3), id: \.self) { notice($0) }
            }
        }
    }

    private func notice(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: T.md) {
            Glyph(text: "\u{F0026}", size: T.body, family: theme.font, color: theme.urgent)
            Text(text)
                .font(theme.mono(T.bodySmall))
                .foregroundStyle(theme.urgent)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // ------------------------------------------------------------ details

    private var details: some View {
        let traffic = store.traffic
        return Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: T.sm) {
            GridRow {
                label("Address")
                copyable(store.status.ipv4, key: "self.ip")
            }
            GridRow {
                label("MagicDNS")
                copyable(Parse.label(store.status.fqdn), copyText: store.status.fqdn, key: "self.dns")
            }
            if !store.status.tailnet.isEmpty {
                GridRow { label("Tailnet"); value(store.status.tailnet) }
            }
            GridRow {
                label("Exit node")
                value(store.currentExit.map { $0.location.isEmpty ? $0.name : $0.location } ?? "None",
                      store.currentExit == nil ? theme.fg : theme.accent)
            }
            GridRow { label("Traffic"); value("↓ \(Fmt.bytes(traffic.rx))   ↑ \(Fmt.bytes(traffic.tx))") }
            GridRow {
                label("Key expiry")
                let exp = Fmt.expiry(store.status.keyExpiry)
                let soon = (store.status.keyExpiry?.timeIntervalSinceNow ?? .infinity) < 7 * 86_400
                value(exp, soon ? theme.urgent : theme.fg)
            }
        }
    }

    private func label(_ t: String) -> some View {
        Text(t).font(theme.mono(T.bodySmall)).foregroundStyle(theme.fg.opacity(0.6))
    }

    private func value(_ t: String, _ color: Color? = nil) -> some View {
        Text(t.isEmpty ? "--" : t)
            .font(theme.mono(T.bodySmall))
            .foregroundStyle(color ?? theme.fg)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func copyable(_ t: String, copyText: String? = nil, key: String) -> some View {
        value(store.copied == key ? "Copied" : t, store.copied == key ? theme.accent : nil)
            .contentShape(Rectangle())
            .onTapGesture { store.copy(copyText ?? t, key: key) }
            .help(t.isEmpty ? "" : "Copy \(copyText ?? t)")
    }

    // ------------------------------------------------------------ options

    private var options: some View {
        VStack(alignment: .leading, spacing: T.xxs) {
            SectionHeader(text: "PREFERENCES", theme: theme).padding(.bottom, T.xxs)
            optionRow("Use Tailscale DNS", on: store.prefs.corpDNS, action: .dns, target: .dns)
            optionRow("Accept subnet routes", on: store.prefs.routeAll, action: .routes, target: .routes)
            optionRow("Block incoming connections", on: store.prefs.shieldsUp, action: .shields, target: .shields)
        }
    }

    private func optionRow(_ title: String, on: Bool, action: Action, target: Target) -> some View {
        HStack {
            Text(title).font(theme.mono(T.body)).foregroundStyle(theme.fg)
            Spacer(minLength: T.lg)
            Switch(on: on, busy: store.busy.contains(action), theme: theme)
        }
        .padding(.horizontal, T.lg)
        .padding(.vertical, T.md)
        .modifier(RowChrome(theme: theme, hot: hot(target)))
        .onHover { if $0 { cursor = target } }
        .onTapGesture { activate(target) }
    }

    // ------------------------------------------------------------ exit nodes

    private var exitNodes: some View {
        VStack(alignment: .leading, spacing: T.xxs) {
            SectionHeader(text: "EXIT NODE", theme: theme).padding(.bottom, T.xxs)
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: T.xxs) {
                        exitRow(nil)
                        ForEach(store.exitPeers) { exitRow($0) }
                    }
                }
                .frame(maxHeight: T.exitMaxHeight)
                .fixedSize(horizontal: false, vertical: store.exitPeers.count < 5)
                .onChange(of: cursor) { _, new in
                    if case .exit(let id)? = new { proxy.scrollTo("exit." + id) }
                }
            }
            if store.currentExit != nil {
                optionRow("Allow local network access", on: store.prefs.allowLAN, action: .lan, target: .lan)
            }
        }
    }

    private func exitRow(_ peer: Peer?) -> some View {
        let id = peer?.id ?? ""
        let selected = (store.currentExit?.id ?? "") == id
        let usable = peer?.online ?? true
        return HStack(spacing: T.lg) {
            Glyph(text: selected ? "\u{F0134}" : "\u{F0130}", size: T.subtitle, family: theme.font,
                  color: selected ? theme.accent : theme.dim)
            VStack(alignment: .leading, spacing: 1) {
                Text(peer.map { $0.location.isEmpty ? $0.name : $0.location } ?? "None")
                    .font(theme.mono(T.body))
                    .foregroundStyle(usable ? theme.fg : theme.dimmer)
                    .lineLimit(1)
                if let peer {
                    Text(peer.online ? (peer.isMullvad ? "Mullvad · \(peer.name)" : peer.ipv4) : "offline")
                        .font(theme.mono(T.caption))
                        .foregroundStyle(theme.dimmer)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if store.busy.contains(.exit(id)) {
                Text("…").font(theme.mono(T.caption)).foregroundStyle(theme.dim)
            }
        }
        .padding(.horizontal, T.lg)
        .padding(.vertical, T.sm + 1)
        .modifier(RowChrome(theme: theme, hot: hot(.exit(id))))
        .onHover { if $0 { cursor = .exit(id) } }
        .onTapGesture { activate(.exit(id)) }
        .id("exit." + id)
    }

    // ------------------------------------------------------------ devices

    private var devices: some View {
        let list = store.devices
        return VStack(alignment: .leading, spacing: T.xxs) {
            SectionHeader(text: "DEVICES", theme: theme,
                          trailing: "\(list.filter(\.online).count)/\(list.count) ONLINE")
                .padding(.bottom, T.xxs)
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: T.xxs) {
                        ForEach(list) { peerRow($0).id("peer." + $0.id) }
                    }
                }
                .frame(maxHeight: T.devicesMaxHeight)
                .fixedSize(horizontal: false, vertical: list.count < 6)
                .onChange(of: cursor) { _, new in
                    if case .peer(let id)? = new { proxy.scrollTo("peer." + id) }
                }
            }
        }
    }

    private func peerSubtitle(_ p: Peer) -> String {
        guard p.online else { return Fmt.ago(p.lastSeen) }
        var parts = [p.ipv4]
        if p.active { parts.append(p.direct ? "direct" : (p.relay.isEmpty ? "relayed" : "relay \(p.relay)")) }
        if p.exitNode { parts.append("exit node") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func peerRow(_ p: Peer) -> some View {
        let isHot = hot(.peer(p.id))
        return HStack(spacing: T.lg) {
            ZStack(alignment: .bottomTrailing) {
                Glyph(text: Fmt.osGlyph(p.os), size: T.title, family: theme.font,
                      color: p.online ? theme.fg : theme.dimmer)
                    .frame(width: 18, height: 18)
                Circle()
                    .fill(p.online ? theme.accent : theme.dimmer)
                    .frame(width: 6, height: 6)
                    .overlay(Circle().strokeBorder(theme.bg, lineWidth: 1))
                    .offset(x: 2, y: 1)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(p.name)
                    .font(theme.mono(T.body))
                    .foregroundStyle(p.online ? theme.fg : theme.dim)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(store.copied == "peer." + p.id ? "Copied \(p.ipv4)" :
                        (store.copied == "dns." + p.id ? "Copied \(p.fqdn)" : peerSubtitle(p)))
                    .font(theme.mono(T.caption))
                    .foregroundStyle(store.copied.hasSuffix(p.id) ? theme.accent : theme.dimmer)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isHot && !p.fqdn.isEmpty {
                Glyph(text: "\u{F0337}", size: T.subtitle, family: theme.font, color: theme.dim)
                    .contentShape(Rectangle())
                    .onTapGesture { store.copy(p.fqdn, key: "dns." + p.id) }
                    .help("Copy \(p.fqdn)")
            }
        }
        .padding(.horizontal, T.lg)
        .padding(.vertical, T.sm + 1)
        .modifier(RowChrome(theme: theme, hot: isHot))
        .onHover { if $0 { cursor = .peer(p.id) } }
        .onTapGesture { activate(.peer(p.id)) }
        .help(p.ipv4.isEmpty ? "" : "Copy \(p.ipv4)")
    }

    // ------------------------------------------------------------ footer

    private var footer: some View {
        HStack(spacing: T.lg) {
            textButton("Admin console", glyph: "\u{F059F}", target: .admin) { activate(.admin) }
            Spacer(minLength: 0)
            textButton("Tailscale app", glyph: "\u{F03D6}", target: .app) { activate(.app) }
        }
    }

    private func textButton(_ title: String, glyph: String? = nil, target: Target,
                            action: @escaping () -> Void) -> some View {
        HStack(spacing: T.md) {
            if let glyph { Glyph(text: glyph, size: T.body, family: theme.font, color: theme.dim) }
            Text(title).font(theme.mono(T.bodySmall)).foregroundStyle(theme.fg)
        }
        .padding(.horizontal, T.lg)
        .padding(.vertical, T.sm + 1)
        .background(RoundedRectangle(cornerRadius: theme.radius)
            .fill(hot(target) ? theme.hoverFill : theme.normalFill)
            .overlay(RoundedRectangle(cornerRadius: theme.radius)
                .strokeBorder(hot(target) ? theme.fg.opacity(0.5) : theme.normalBorder.opacity(0.5), lineWidth: 1)))
        .contentShape(Rectangle())
        .onHover { if $0 { cursor = target } }
        .onTapGesture(perform: action)
    }

    // ------------------------------------------------------------ actions

    private func activate(_ t: Target) {
        switch t {
        case .power: store.perform(store.status.needsLogin ? .login : .power)
        case .dns: store.perform(.dns)
        case .routes: store.perform(.routes)
        case .shields: store.perform(.shields)
        case .lan: store.perform(.lan)
        case .exit(let id):
            if id == (store.currentExit?.id ?? "") { return }
            if !id.isEmpty, store.status.peers.first(where: { $0.id == id })?.online != true { return }
            store.perform(.exit(id))
        case .peer(let id):
            if let p = store.status.peers.first(where: { $0.id == id }) { store.copy(p.ipv4, key: "peer." + id) }
        case .admin:
            store.open("https://login.tailscale.com/admin/machines")
            onClose()
        case .app:
            NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Tailscale.app"))
            onClose()
        }
    }

    private func move(_ delta: Int) {
        let list = targets
        guard !list.isEmpty else { return }
        guard let c = cursor, let i = list.firstIndex(of: c) else {
            cursor = delta > 0 ? list.first : list.last
            return
        }
        cursor = list[min(max(i + delta, 0), list.count - 1)]
    }
}

// MARK: - keys

struct KeyCatcher: NSViewRepresentable {
    let onMove: (Int) -> Void
    let onActivate: () -> Void
    let onClose: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { context.coordinator.install(self); return NSView() }
    func updateNSView(_ view: NSView, context: Context) { context.coordinator.owner = self }

    final class Coordinator {
        var owner: KeyCatcher?
        private var monitor: Any?

        func install(_ owner: KeyCatcher) {
            self.owner = owner
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let o = self?.owner else { return e }
                switch e.keyCode {
                case 53: o.onClose(); return nil
                case 126, 123: o.onMove(-1); return nil
                case 125, 124, 48: o.onMove(1); return nil
                case 36, 76, 49: o.onActivate(); return nil
                default: break
                }
                switch e.charactersIgnoringModifiers?.lowercased() {
                case "k", "h": o.onMove(-1); return nil
                case "j", "l": o.onMove(1); return nil
                case "q": o.onClose(); return nil
                default: return e
                }
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

// MARK: - window

final class PanelWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class Controller: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let opts: Options
    private let store: TailscaleStore
    private var window: PanelWindow?
    private let previous = NSWorkspace.shared.frontmostApplication
    private let screen: NSScreen?

    @MainActor init(opts: Options) {
        self.opts = opts
        store = TailscaleStore(cli: opts.tailscale)
        screen = opts.displayID.flatMap { id in
            NSScreen.screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
            }
        } ?? NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
    }

    @MainActor func applicationDidFinishLaunching(_ n: Notification) {
        let theme = Theme(palette: opts.palette, font: opts.font, radius: opts.radius)
        let root = PanelView(store: store, theme: theme) { NSApp.terminate(nil) }.frame(width: opts.width)
        let host = NSHostingController(rootView: AnyView(root))
        host.sizingOptions = [.preferredContentSize]
        let w = PanelWindow(contentRect: NSRect(x: 0, y: 0, width: opts.width, height: 300),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.contentViewController = host
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = true
        w.level = .popUpMenu
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        w.delegate = self
        w.isMovable = false
        if let cv = w.contentView {
            cv.wantsLayer = true
            cv.layer?.cornerRadius = opts.radius
            cv.layer?.masksToBounds = true
            cv.layer?.borderWidth = 1
            cv.layer?.borderColor = opts.palette.border.cgColor
        }
        window = w
        position(w)
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Hang from the anchor's top-right; re-placed on every resize because the
    /// card grows once status lands and it is anchored by its top edge.
    private func position(_ w: NSWindow) {
        guard let screen else { return }
        let f = screen.frame, size = w.frame.size, margin: CGFloat = 6
        let x = min(max(f.minX + margin, (opts.anchorX ?? f.maxX - margin) - size.width), f.maxX - size.width - margin)
        let y = max(f.minY + margin, f.maxY - (opts.anchorY ?? 46) - size.height)
        w.setFrameOrigin(NSPoint(x: x, y: y))
    }

    func windowDidResize(_ n: Notification) { if let w = window { position(w) } }

    func windowDidResignKey(_ n: Notification) {
        guard opts.exitOnBlur else { return }
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ n: Notification) {
        guard NSApp.isActive, let previous, previous != NSRunningApplication.current else { return }
        previous.activate()
    }
}

// MARK: - entry

func renderIcons(_ argv: [String]) -> Int32 {
    var dir = "", side: CGFloat = 16, canvas = CGSize(width: 32, height: 30)
    var specs: [(String, NSColor, Bool)] = []
    var i = 0
    while i < argv.count {
        let next = i + 1 < argv.count ? argv[i + 1] : ""
        switch argv[i] {
        case "--render-icons": dir = (next as NSString).expandingTildeInPath; i += 2
        case "--size": side = CGFloat(Double(next) ?? 16); i += 2
        case "--canvas":
            let parts = next.split(separator: "x").compactMap { Double($0) }
            if parts.count == 2 { canvas = CGSize(width: parts[0], height: parts[1]) }
            i += 2
        default:
            let kv = argv[i].split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 {
                let bits = kv[1].split(separator: ":").map(String.init)
                if let color = NSColor(hex: bits[0]) { specs.append((kv[0], color, bits.contains("dim"))) }
            }
            i += 1
        }
    }
    guard !dir.isEmpty, !specs.isEmpty else {
        FileHandle.standardError.write("usage: --render-icons <dir> --size <pt> --canvas <w>x<h> name=0xcolor[:dim]...\n".data(using: .utf8)!)
        return 2
    }
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    var ok = true
    for (name, color, dim) in specs {
        let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".png")
        ok = Logo.writePNG(to: url, side: side, canvas: canvas, color: color, allDim: dim) && ok
    }
    print(ok ? "ok" : "failed")
    return ok ? 0 : 1
}

func selfTest() {
    let fixture = """
    {"Version":"1.104.4-t938213198","BackendState":"Running","AuthURL":"",
     "TailscaleIPs":["100.108.221.82","fd7a::1"],"MagicDNSSuffix":"tail.ts.net",
     "CurrentTailnet":{"Name":"me@example.com","MagicDNSSuffix":"tail.ts.net"},
     "Health":[],
     "Self":{"HostName":"Mac","DNSName":"mac.tail.ts.net.","KeyExpiry":"2027-04-27T22:18:20Z"},
     "Peer":{"k1":{"ID":"n1","HostName":"localhost","DNSName":"iphone-14.tail.ts.net.","OS":"iOS",
                   "TailscaleIPs":["100.78.108.31","fd7a::2"],"Online":true,"Active":true,"CurAddr":"1.2.3.4:41641",
                   "Relay":"sea","LastSeen":"0001-01-01T00:00:00Z","ExitNodeOption":false,"ExitNode":false,
                   "RxBytes":2048,"TxBytes":1024},
             "k2":{"ID":"n2","HostName":"arch","DNSName":"arch.tail.ts.net.","OS":"linux",
                   "TailscaleIPs":["100.67.63.99"],"Online":false,"LastSeen":"2026-10-30T12:00:00Z",
                   "ExitNodeOption":true,"ExitNode":true}}}
    """
    guard let s = Parse.status(fixture.data(using: .utf8)!) else { fatalError("status did not parse") }
    precondition(s.running && s.ipv4 == "100.108.221.82" && s.fqdn == "mac.tail.ts.net" && s.version == "1.104.4")
    precondition(s.tailnet == "me@example.com" && s.keyExpiry != nil)
    let phone = s.peers.first { $0.id == "n1" }!
    precondition(phone.name == "iphone-14" && phone.direct && phone.online && phone.lastSeen == nil && phone.rx == 2048)
    let arch = s.peers.first { $0.id == "n2" }!
    precondition(!arch.online && arch.exitNode && arch.exitOption && arch.lastSeen != nil && arch.ipv4 == "100.67.63.99")
    let p = Parse.prefs(#"{"CorpDNS":false,"RouteAll":true,"ShieldsUp":true,"ExitNodeID":"n2","ExitNodeAllowLANAccess":true,"WantRunning":true}"#.data(using: .utf8)!)!
    precondition(!p.corpDNS && p.routeAll && p.shieldsUp && p.exitNodeID == "n2" && p.allowLAN && p.wantRunning)
    let now = Date(timeIntervalSince1970: 1_000_000)
    precondition(Fmt.ago(now.addingTimeInterval(-90), now: now) == "seen 1m ago")
    precondition(Fmt.ago(now.addingTimeInterval(-3 * 86_400), now: now) == "seen 3d ago")
    precondition(Fmt.expiry(now.addingTimeInterval(10 * 86_400 + 5), now: now) == "in 10 days")
    precondition(Fmt.expiry(nil) == "Never" && Fmt.bytes(1536) == "1.5 KB" && Fmt.bytes(12) == "12 B")
    print("Tailscale panel tests passed: status/prefs parsing, peer labels, time and byte formatting.")
}

let argv = Array(CommandLine.arguments.dropFirst())
if argv.contains("--self-test") {
    selfTest()
} else if argv.contains("--render-icons") {
    exit(renderIcons(argv))
} else {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let controller = MainActor.assumeIsolated { Controller(opts: Options.parse(argv)) }
    app.delegate = controller
    app.run()
}
