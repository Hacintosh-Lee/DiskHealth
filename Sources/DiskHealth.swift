import SwiftUI
import AppKit
import ServiceManagement

// MARK: - Model

struct Disk: Identifiable, Hashable {
    let id: String              // disk0
    let name: String            // APPLE SSD AP2048Z
    let isInternal: Bool
    let size: Int64
    let used: Int64
    let smartStatus: String     // Verified / Failing / Not Supported
    let percentUsed: Int?       // NVMe "Percentage Used"
    let spare: Int?
    let spareThreshold: Int?
    let written: Int64?         // bytes
    let read: Int64?            // bytes
    let powerOnHours: Int?
    let powerCycles: Int?
    let unsafeShutdowns: Int?
    let temperature: Int?       // °C
    let mediaErrors: Int?

    var lifeLeft: Int? { percentUsed.map { max(0, 100 - $0) } }

    /// Bytes written per power-on hour.
    var writeRate: Double? {
        guard let w = written, let h = powerOnHours, h > 0 else { return nil }
        return Double(w) / Double(h)
    }

    enum Health { case good, watch, replace, unknown }

    var health: Health {
        if smartStatus == "Failing" { return .replace }
        if let s = spare, let t = spareThreshold, s < t { return .replace }
        if let l = lifeLeft, l < 10 { return .replace }
        if let l = lifeLeft, l < 30 { return .watch }
        if (mediaErrors ?? 0) > 0 { return .watch }
        if smartStatus == "Verified" || lifeLeft != nil { return .good }
        return .unknown
    }

    var summary: String {
        switch health {
        case .good: "你的硬盘很健康，可以放心用。"
        case .watch: "硬盘还能用，但建议做好备份。"
        case .replace: "硬盘接近寿命或出现故障，请尽快备份并更换。"
        case .unknown: "这块硬盘不提供健康数据。"
        }
    }
}

extension Disk.Health {
    var label: String {
        switch self {
        case .good: "良好"
        case .watch: "留意"
        case .replace: "建议更换"
        case .unknown: "无健康数据"
        }
    }
    var color: Color {
        switch self {
        case .good: .green
        case .watch: .orange
        case .replace: .red
        case .unknown: .secondary
        }
    }
}

// MARK: - Reading (diskutil only, no extra tools)

enum DiskReader {
    static func plist(_ args: [String]) -> [String: Any]? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    static func num(_ v: Any?) -> Int64? { (v as? NSNumber)?.int64Value }

    static func load() -> [Disk] {
        guard let list = plist(["list", "-plist", "physical"]),
              let ids = list["WholeDisks"] as? [String] else { return [] }
        let entries = list["AllDisksAndPartitions"] as? [[String: Any]] ?? []
        let containers = plist(["apfs", "list", "-plist"])?["Containers"] as? [[String: Any]] ?? []

        return ids.compactMap { id -> Disk? in
            guard let info = plist(["info", "-plist", id]),
                  (info["BusProtocol"] as? String) != "Disk Image",
                  let size = num(info["Size"]), size > 0 else { return nil }

            // Used space: APFS containers on this disk, plus any other mounted volumes.
            let entry = entries.first { $0["DeviceIdentifier"] as? String == id } ?? [:]
            var slices = entry["Partitions"] as? [[String: Any]] ?? []
            if slices.isEmpty { slices = [entry] }
            var used: Int64 = 0
            for slice in slices {
                let sid = slice["DeviceIdentifier"] as? String ?? ""
                let apfs = containers.first { c in
                    (c["PhysicalStores"] as? [[String: Any]] ?? []).contains { $0["DeviceIdentifier"] as? String == sid }
                }
                if let c = apfs {
                    used += (num(c["CapacityCeiling"]) ?? 0) - (num(c["CapacityFree"]) ?? 0)
                } else if let mp = slice["MountPoint"] as? String,
                          let fs = try? FileManager.default.attributesOfFileSystem(forPath: mp) {
                    used += (num(fs[.systemSize]) ?? 0) - (num(fs[.systemFreeSize]) ?? 0)
                }
            }

            let s = info["SMARTDeviceSpecificKeysMayVaryNotGuaranteed"] as? [String: Any] ?? [:]
            func i(_ k: String) -> Int? { num(s[k]).map(Int.init) }

            return Disk(
                id: id,
                name: (info["MediaName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id,
                isInternal: info["Internal"] as? Bool ?? false,
                size: size,
                used: min(max(used, 0), size),
                smartStatus: info["SMARTStatus"] as? String ?? "",
                percentUsed: i("PERCENTAGE_USED"),
                spare: i("AVAILABLE_SPARE"),
                spareThreshold: i("AVAILABLE_SPARE_THRESHOLD"),
                written: num(s["DATA_UNITS_WRITTEN_0"]).map { $0 * 512_000 },
                read: num(s["DATA_UNITS_READ_0"]).map { $0 * 512_000 },
                powerOnHours: i("POWER_ON_HOURS_0"),
                powerCycles: i("POWER_CYCLES_0"),
                unsafeShutdowns: i("UNSAFE_SHUTDOWNS_0"),
                temperature: i("TEMPERATURE").map { $0 > 200 ? $0 - 273 : $0 },
                mediaErrors: i("MEDIA_ERRORS_0")
            )
        }
    }
}

// MARK: - Store

@MainActor
final class Store: ObservableObject {
    @Published var disks: [Disk] = []
    @Published var selected: String?
    @Published var loaded = false
    private var timer: Timer?

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    var current: Disk? { disks.first { $0.id == selected } ?? disks.first }

    func refresh() {
        Task.detached(priority: .userInitiated) {
            let result = DiskReader.load()
            await MainActor.run {
                self.disks = result
                if self.selected == nil || !result.contains(where: { $0.id == self.selected }) {
                    self.selected = result.first?.id
                }
                self.loaded = true
            }
        }
    }
}

// MARK: - Formatting

func bytes(_ v: Int64) -> String {
    let f = ByteCountFormatter()
    f.countStyle = .file
    return f.string(fromByteCount: v)
}

func duration(hours h: Int) -> String {
    if h < 48 { return "\(h) 小时" }
    let d = h / 24
    if d < 365 { return "\(d) 天" }
    return String(format: "%.1f 年", Double(d) / 365)
}

// MARK: - Detail rows (value + how to read it)

struct Detail: Identifiable {
    let id = UUID()
    let title: String
    let value: String
    let note: String
    var warn = false
}

extension Disk {
    var details: [Detail] {
        var r: [Detail] = []
        if let p = percentUsed {
            r.append(Detail(title: "已用寿命", value: "\(p)%",
                            note: p == 0 ? "寿命消耗还不到 1%" : "已消耗 \(p)%，按 100% 设计寿命计",
                            warn: p >= 70))
        }
        if let s = spare {
            let t = spareThreshold ?? 0
            r.append(Detail(title: "可用备用块", value: "\(s)%",
                            note: s >= 100 ? "备用块一块都没用" : (s < t ? "已低于 \(t)% 阈值" : "已启用部分备用块"),
                            warn: s < t))
        }
        if let e = mediaErrors {
            r.append(Detail(title: "介质错误", value: "\(e)",
                            note: e == 0 ? "没有坏块或数据错误" : "出现过坏块或数据错误",
                            warn: e > 0))
        }
        if smartStatus == "Verified" || smartStatus == "Failing" {
            let ok = smartStatus == "Verified"
            r.append(Detail(title: "严重警告", value: ok ? "无" : "有",
                            note: ok ? "SMART 自检通过" : "SMART 自检未通过",
                            warn: !ok))
        }
        if let t = temperature {
            r.append(Detail(title: "温度", value: "\(t) °C",
                            note: t <= 60 ? "正常（使用中 40–60 °C 都属正常）" : (t <= 70 ? "偏热，注意散热" : "过热"),
                            warn: t > 70))
        }
        if let u = unsafeShutdowns {
            r.append(Detail(title: "异常关机", value: "\(u) 次",
                            note: u < 100 ? "强制关机或死机导致，不多，没有影响" : "次数较多，尽量避免强制关机",
                            warn: u >= 100))
        }
        if let w = written {
            let rate = writeRate ?? 0
            let high = rate > 10e9
            let perHour = rate >= 1e9 ? String(format: "%.0f GB", rate / 1e9) : String(format: "%.1f GB", rate / 1e9)
            r.append(Detail(title: "已写入", value: bytes(w),
                            note: high ? "平均每小时 \(perHour)，偏高（剪视频、内存交换等）" : "平均每小时 \(perHour)，正常",
                            warn: high))
        }
        if let rd = read {
            r.append(Detail(title: "已读取", value: bytes(rd), note: "读取不消耗寿命"))
        }
        if let h = powerOnHours {
            r.append(Detail(title: "通电时间", value: duration(hours: h),
                            note: powerCycles.map { "共开机 \($0) 次" } ?? ""))
        }
        return r
    }
}

// MARK: - Views

struct LifeRing: View {
    let value: Int?
    let color: Color
    @State private var shown = 0.0

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 11)
            Circle()
                .trim(from: 0, to: shown)
                .stroke(color.gradient, style: StrokeStyle(lineWidth: 11, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text(value.map { "\($0)" } ?? "—")
                        .font(.system(size: 40, weight: .semibold, design: .rounded))
                        .contentTransition(.numericText())
                    if value != nil {
                        Text("%")
                            .font(.system(size: 17, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                }
                Text("剩余寿命")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 136, height: 136)
        .onAppear { animate() }
        .onChange(of: value) { animate() }
    }

    private func animate() {
        shown = 0
        withAnimation(.spring(duration: 0.9)) { shown = Double(value ?? 0) / 100 }
    }
}

struct UsageBar: View {
    let used: Int64
    let total: Int64

    var body: some View {
        let ratio = total > 0 ? Double(used) / Double(total) : 0
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text("已用 \(bytes(used))").fontWeight(.medium)
                Spacer()
                Text("可用 \(bytes(total - used))").foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule()
                        .fill(ratio > 0.9 ? Color.orange.gradient : Color.accentColor.gradient)
                        .frame(width: max(6, geo.size.width * ratio))
                }
            }
            .frame(height: 6)
        }
    }
}

struct DetailRow: View {
    let d: Detail
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(d.title)
                Spacer()
                Text(d.value)
                    .monospacedDigit()
                    .foregroundStyle(d.warn ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
            }
            if !d.note.isEmpty {
                Text(d.note)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(d.warn ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            }
        }
        .padding(.vertical, 7)
    }
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.background.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator.opacity(0.5), lineWidth: 0.5))
    }
}

struct DiskView: View {
    let disk: Disk

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 10) {
                LifeRing(value: disk.lifeLeft, color: disk.health.color)
                HStack(spacing: 6) {
                    Circle().fill(disk.health.color).frame(width: 7, height: 7)
                    Text(disk.summary).font(.callout.weight(.medium))
                }
            }

            Card { UsageBar(used: disk.used, total: disk.size) }

            let rows = disk.details
            if !rows.isEmpty {
                Card {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                        if i > 0 { Divider() }
                        DetailRow(d: r)
                    }
                }
            }
        }
    }
}

struct PanelView: View {
    @ObservedObject var store: Store
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(spacing: 14) {
            header
            if let d = store.current {
                DiskView(disk: d)
            } else if store.loaded {
                ContentUnavailableView("没有找到硬盘", systemImage: "internaldrive")
            } else {
                ProgressView().frame(height: 300)
            }
            footer
        }
        .padding(16)
        .frame(width: 340)
        .onAppear { store.refresh() }
    }

    @ViewBuilder private var header: some View {
        if let d = store.current {
            if store.disks.count > 1 {
                Menu {
                    Picker("", selection: $store.selected) {
                        ForEach(store.disks) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .pickerStyle(.inline)
                } label: { title(d) }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .fixedSize()
            } else {
                title(d)
            }
        }
    }

    private func title(_ d: Disk) -> some View {
        VStack(spacing: 1) {
            Text(d.name).font(.headline)
            Text("\(d.isInternal ? "内置" : "外置") · \(bytes(d.size))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        HStack {
            Toggle("登录时打开", isOn: $launchAtLogin)
                .toggleStyle(.checkbox)
                .onChange(of: launchAtLogin) { _, on in
                    do {
                        if on { try SMAppService.mainApp.register() }
                        else { try SMAppService.mainApp.unregister() }
                    } catch {
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }
                }
            Spacer()
            Button("退出") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

// MARK: - App (menu bar only)

@main
struct DiskHealthApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        MenuBarExtra {
            PanelView(store: store)
        } label: {
            Image(systemName: icon)
        }
        .menuBarExtraStyle(.window)
    }

    private var icon: String {
        switch store.current?.health {
        case .watch?, .replace?: "exclamationmark.triangle"
        default: "internaldrive"
        }
    }
}
