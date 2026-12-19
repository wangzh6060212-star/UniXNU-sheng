// UniXNU-sheng 9da7713 / 2b312fb. The only persistent data in this layer is code.
// No account queries, template access, password collection, monitoring job or logs.
import Foundation
#if os(macOS)
import Darwin
#endif

enum DeviceSetting: String, CaseIterable {
    case chargeLimit, keyboardBacklight, powerMode

    var title: String {
        switch self {
        case .chargeLimit: return "充电上限"
        case .keyboardBacklight: return "键盘背光"
        case .powerMode: return "性能模式"
        }
    }

    var notice: String {
        switch self {
        case .chargeLimit:
            return "可设 60%–95%，选「不限充」关闭手动限充。重启后恢复启动设置。回读只确认设定值，实际充电状态由驱动报告。"
        case .keyboardBacklight:
            return "选「关闭」熄灭背光。兼容键盘盖空闲 30 秒后会熄灯，按键可唤醒。重新连接后请核对亮度，重启后恢复启动设置。"
        case .powerMode:
            return "手动设置会覆盖系统的动态模式切换。选回自动档仍保留本次手动覆盖，重启后才恢复系统接管。"
        }
    }

    func isValid(_ value: Int) -> Bool {
        switch self {
        case .chargeLimit: return value == 0 || (60...95).contains(value)
        case .keyboardBacklight: return (0...100).contains(value)
        case .powerMode: return (0...2).contains(value)
        }
    }

    var sysctlName: String {
        switch self {
        case .chargeLimit: return "kern.unixnu_charge_limit"
        case .keyboardBacklight: return "kern.unixnu_kb_backlight"
        case .powerMode: return "kern.unixnu_power_mode"
        }
    }

    func valueText(_ value: Int) -> String {
        guard isValid(value) else { return "—" }
        switch self {
        case .chargeLimit: return value == 0 ? "关闭手动限充" : "\(value)%"
        case .keyboardBacklight: return value == 0 ? "关闭背光" : "\(value)%"
        case .powerMode: return ["自动档", "低功耗", "高性能"][value]
        }
    }
}

struct DeviceSnapshot {
    var isSupported = false
    var batteryPercent, cycleCount, batteryMV, batteryMA: Int?
    var batteryCelsius, cpuCelsius, gpuCelsius: Double?
    var charging, pluggedIn, full, panelOff, limitActive, limitFault: Bool?
    var chargeLimit, keyboardBacklight, powerMode: Int?
    var gpuBusy, gpuLevel, gpuMHz, cpuBusy: Int?
    var cpuMHz: [Int] = []
    var sleeps, wakes, sleepRequests, powerWakes, lidWakes: Int?
    var buttonReports, buttonIRQs, sleepStage, buttonStage: Int?
    var screenSleeps, screenWakes, screenWakeMS, screenError: Int?
    var touchError, touchWakeReloads: Int?
    var fingerprintStage, fingerprintError, fingerprintQSEE: Int?
    var fingerprintLockEnabled: Bool?
    var dpSummary, dpAdvice: String?

    subscript(_ setting: DeviceSetting) -> Int? {
        switch setting {
        case .chargeLimit: return chargeLimit
        case .keyboardBacklight: return keyboardBacklight
        case .powerMode: return powerMode
        }
    }

    var chargingText: String {
        if full == true { return "已充满" }
        if charging == true { return "充电中" }
        if pluggedIn == true {
            if limitActive == true && limitFault != true { return "已暂停充电" }
            return charging == false ? "已接电，未充电" : "已接电"
        }
        return pluggedIn == false ? "使用电池" : "—"
    }

    var cpuFrequencyText: String {
        guard cpuMHz.count == 3 else { return "—" }
        return cpuMHz.map { String($0) }.joined(separator: " / ") + " MHz"
    }

    var fingerprintText: String {
        guard let stage = fingerprintStage else { return "—" }
        if fingerprintQSEE == 4 { return "缺少指纹固件" }
        if stage < 0 || (fingerprintError ?? 0) != 0 || (fingerprintQSEE ?? 0) < 0 {
            return "驱动报错"
        }
        if stage == 0 { return "传感器未上电" }
        if stage == 4 { return fingerprintQSEE == 7 ? "传感器已初始化" : "驱动已就绪" }
        return "初始化中"
    }
}

// Field names are defined in BootDiagExport.c, ShengBattery.cpp, ShengBattmgr.h,
// CpuFreqProbe.cpp, ThermalProbe.h, ShengDisplayStandby.h and ShengFingerprint.h.
// Keep diagnostic text local to parsing. Only explicit numeric fields reach the UI.
private struct Fields {
    private var values: [String: String] = [:]
    init(_ line: String) {
        for token in line.split(whereSeparator: { $0.isWhitespace }) {
            let parts = token.split(separator: "=", maxSplits: 1)
            if parts.count == 2 { values[String(parts[0])] = String(parts[1]) }
        }
    }
    subscript(_ key: String) -> String? { values[key] }
    func int(_ key: String, _ range: ClosedRange<Int> = Int.min...Int.max) -> Int? {
        guard let s = values[key], let n = Int(s), range.contains(n) else { return nil }
        return n
    }
    func count(_ key: String) -> Int? { int(key, 0...Int(UInt32.max)) }
    func hex(_ key: String) -> UInt32? {
        guard let s = values[key] else { return nil }
        return UInt32(s.hasPrefix("0x") ? String(s.dropFirst(2)) : s, radix: 16)
    }
    func flag(_ key: String) -> Bool? { int(key, 0...1).map { $0 == 1 } }
}

enum ShengParser {
    private static func row(_ prefix: String, in lines: [String]) -> Fields {
        Fields(lines.first { $0.hasPrefix(prefix) } ?? "")
    }

    // Require sheng-specific power diagnostics before offering any settings.
    static func recognizes(_ pm: String) -> Bool {
        let fields = Fields(pm)
        return fields.int("mode", 0...2) != nil && fields.hex("mask") != nil &&
            fields.int("stage") != nil && fields.flag("panel_off") != nil &&
            fields.int("charge_limit") != nil && fields.int("kb_bl") != nil
    }

    static func snapshot(pm: String, charger: String, display: String, cpu: String, fp: String,
                         settings: [DeviceSetting: Int], policy: Data? = nil, dp: String = "") -> DeviceSnapshot {
        var s = DeviceSnapshot()
        guard recognizes(pm) else { return s }
        s.isSupported = true
        s.panelOff = Fields(pm).flag("panel_off")
        func valid(_ key: DeviceSetting) -> Int? {
            guard let value = settings[key], key.isValid(value) else { return nil }
            return value
        }
        // A PM summary exists even when an individual read/write control is absent.
        s.chargeLimit = valid(.chargeLimit)
        s.keyboardBacklight = valid(.keyboardBacklight)
        s.powerMode = valid(.powerMode)
        parseBattery(charger.components(separatedBy: .newlines), into: &s)
        parseDisplay(display.components(separatedBy: .newlines), into: &s)
        parseCPU(cpu.components(separatedBy: .newlines), into: &s)
        parseDisplayPort(dp, into: &s)
        let sensor = Fields(fp)
        if sensor["sensor"] == "fpc1020" {
            s.fingerprintStage = sensor.int("stage")
            s.fingerprintQSEE = sensor.int("qsee")
            let channelError = sensor.int("qerr")
            s.fingerprintError = (channelError ?? 0) != 0 ? channelError : (sensor.int("err") ?? channelError)
            s.fingerprintLockEnabled = lockPolicy(policy)
        }
        return s
    }

    // ShengDpCore.h sheng_dp_format_status, followed by ShengDp.cpp's optional ext row.
    // Ignore EDID identity, advertised modes and raw registers. A 2048-byte kernel
    // report can truncate before ext, so absence of that row never proves disconnect.
    private static func parseDisplayPort(_ report: String, into s: inout DeviceSnapshot) {
        let lines = report.split(separator: "\n")
        guard let header = lines.first, header.hasPrefix("dp en=") else { return }
        let words = header.split(separator: " ")
        guard words.count >= 8, words[2].hasPrefix("stage="),
              let stage = UInt8(words[2].dropFirst(6)), stage <= 7,
              words[4] == "active=0" || words[4] == "active=1",
              words[7] == "hpd=0" || words[7] == "hpd=1" else { return }
        func show(_ summary: String, _ advice: String) {
            s.dpSummary = summary
            s.dpAdvice = advice
        }
        switch words[1] {
        case "en=0(lvl=0)":
            show("外接显示未启用", "驱动未启动。外接桌面需要支持 dp=3 的启动配置，控制中心只读取状态。")
            return
        case "en=1(lvl=1)", "en=1(lvl=2)":
            show("外接显示测试模式", "当前仅用于探测或测试图案。输出 macOS 桌面需要 dp=3。")
            return
        case "en=1(lvl=3)": break
        default: return
        }
        guard words[4] == "active=1", words[7] == "hpd=1" else {
            show("等待连接外接屏", "请使用支持视频输出的 USB-C 线或转接器，确认显示器已开机并选对输入源。")
            return
        }
        guard let link = lines.first(where: { $0.hasPrefix("link trained=") }) else {
            show("已检测到连接", "链路状态暂不完整，请稍后刷新。")
            return
        }
        let tokens = link.split(separator: " ")
        if tokens.contains("tpg=1") {
            show("输出测试图案", "当前为测试信号，未确认桌面输出。")
            return
        }
        guard link.hasPrefix("link trained=1("), stage >= 6 else {
            show("视频链路未就绪", "请稍后刷新。若仍无画面，可绕过扩展坞直连显示器。")
            return
        }
        guard stage == 7, tokens.contains(where: { $0.hasPrefix("ready=1(") }),
              tokens.contains("tpg=0"), lines.contains(where: { $0.hasPrefix("dpu active=1 ") }) else {
            show("链路已建立", "尚未确认桌面输出。请在「系统设置」的「显示器」中检查外接屏。")
            return
        }
        var summary = "视频输出已就绪"
        if let ext = lines.first(where: { $0.hasPrefix("ext conn=1 ") }) {
            let parts = ext.split(separator: " ")
            if parts.count >= 4, parts[3].hasPrefix("val=") {
                let mode = parts[2].split(separator: "@", omittingEmptySubsequences: false)
                let size = mode[0].split(separator: "x", omittingEmptySubsequences: false)
                if mode.count == 2, size.count == 2, let width = UInt16(size[0]),
                   let height = UInt16(size[1]), let hz = UInt16(mode[1]),
                   (1...16384).contains(width), (1...16384).contains(height), (1...500).contains(hz) {
                    summary = "输出中 · \(width)×\(height) \(hz) Hz"
                }
            }
        }
        show(summary, "可在「系统设置」的「显示器」中调整排列或镜像。")
    }

    private static func parseBattery(_ lines: [String], into s: inout DeviceSnapshot) {
        let b = row("battery: ", in: lines)
        let raw = row("battery-raw: ", in: lines)
        let c = row("charger: ", in: lines)
        guard b.int("st") == 4, let flags = b.hex("fl"), flags & 1 != 0 else { return }
        let mask = raw.hex("valid")
        func valid(_ bit: Int) -> Bool { mask.map { ($0 & (1 << bit)) != 0 } ?? true }
        if valid(2) || (13...16).allSatisfy(valid) {
            s.batteryPercent = b.int("pct", 0...100)
        }
        // "cyc" counts driver refreshes. "cycles" is the battery's cycle count.
        if valid(19) { s.cycleCount = b.count("cycles") }
        if valid(3) { s.batteryMV = b.int("mv", 1...25000) }
        if valid(4) { s.batteryMA = b.int("ma", -100000...100000) }
        if valid(5), let temp = b.int("temp", -4000...9000),
           raw["temp"] == nil || raw.int("temp", -4000...9000) != nil {
            s.batteryCelsius = Double(temp) / 100.0
        }
        s.pluggedIn = flags & 2 != 0
        s.charging = flags & 4 != 0
        s.full = flags & 8 != 0
        if let auth = c.hex("auth") {
            s.limitActive = auth & (1 << 24) != 0
            s.limitFault = auth & (1 << 25) != 0
        }
    }

    private static func parseCPU(_ lines: [String], into s: inout DeviceSnapshot) {
        let header = row("version=", in: lines)
        guard header.flag("available") == true else { return }
        let mhz: [Int] = (0...2).compactMap { i in
            let d = row("d\(i) ", in: lines)
            guard d.flag("ready") == true, let khz = d.int("state_khz", 1000...10000000) else { return nil }
            return (khz + 500) / 1000
        }
        if mhz.count == 3 { s.cpuMHz = mhz }
        guard header.flag("busy_valid") == true,
              let values = row("cpu_busy_pm=", in: lines)["cpu_busy_pm"] else { return }
        let parts = values.split(separator: ",", omittingEmptySubsequences: false)
        let busy = parts.compactMap { Int($0) }
        guard parts.count == 8, busy.count == 8, busy.allSatisfy({ (0...1000).contains($0) }) else { return }
        s.cpuBusy = (busy.reduce(0, +) + 40) / 80 // mean of 8 per-mille readings, rounded to percent
    }

    private static func parseDisplay(_ lines: [String], into s: inout DeviceSnapshot) {
        let sleep = row("[sleep] ", in: lines)
        s.sleepStage = sleep.int("stage")
        s.sleepRequests = sleep.count("will")
        s.sleeps = sleep.count("sleeps")
        s.wakes = sleep.count("woke")
        s.powerWakes = sleep.count("pwr")
        s.lidWakes = sleep.count("lid")
        s.buttonStage = sleep.int("btn_stage")
        s.buttonIRQs = sleep.count("btn_irqs")
        s.buttonReports = sleep.count("btn_rpts")
        let screen = row("[disp pm] ", in: lines)
        s.screenSleeps = screen.count("slp")
        s.screenWakes = screen.count("wk")
        s.screenWakeMS = screen.count("wk_ms")
        s.screenError = screen.int("err")
        let touch = row("[touch] ", in: lines)
        s.touchError = touch.int("err")
        if let parts = touch["wake"]?.split(separator: "/"), parts.count == 4,
           let count = UInt32(parts[3]) { s.touchWakeReloads = Int(count) }
        let gpu = row("[gpu dcvs] ", in: lines)
        if let text = gpu["busy"], text.hasSuffix("%"), let n = Int(text.dropLast()),
           (0...100).contains(n) { s.gpuBusy = n }
        let clocks = [0, 220, 295, 348, 401, 475, 550, 615, 680] // GpuPowerProbe.cpp kGpuMHz
        s.gpuLevel = gpu.int("level", 1...8)
        if let level = s.gpuLevel { s.gpuMHz = clocks[level] }
        guard let line = lines.first(where: { $0.hasPrefix("[thermal] ") }) else { return }
        let words = line.split(whereSeparator: { $0.isWhitespace })
        func current(_ name: Substring) -> Double? {
            guard let i = words.firstIndex(of: name), i + 1 < words.count,
                  let first = words[i + 1].split(separator: "/", omittingEmptySubsequences: false).first,
                  let t = Double(first), t.isFinite, (-50.0...160.0).contains(t) else { return nil }
            return t
        }
        // Each group is current/peak in Celsius. Show the hottest current CPU cluster.
        s.cpuCelsius = ["cpu0-2", "cpu3-6", "cpu7"].compactMap { current(Substring($0)) }.max()
        s.gpuCelsius = current("gpu")
    }

    // Only the active screensaver rule. This makes no claim of a successful unlock.
    static func lockPolicy(_ data: Data?) -> Bool? {
        guard let data = data, data.count <= 65536,
              let parsed = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let root = parsed as? [String: Any], root["class"] as? String == "rule" else { return nil }
        let rules = root["rule"] as? [String] ?? (root["rule"] as? String).map { [$0] } ?? []
        if rules == ["use-login-window-ui"] { return false }
        guard rules == ["org.unixnu.sheng-fingerprint.unlock", "org.unixnu.sheng-fingerprint.password-fallback"],
              root["k-of-n"] as? Int == 1 else { return nil }
        return true
    }
}

enum SettingError: Error, LocalizedError, Equatable {
    case invalid, unsupported, cancelled, notApplied, unverified
    var errorDescription: String? {
        switch self {
        case .invalid: return "数值超出允许范围，未提交更改。"
        case .unsupported: return "当前系统未提供这项控制，未提交更改。"
        case .cancelled: return "已取消系统授权。"
        case .notApplied: return "系统未能完成设置。请刷新查看当前值。"
        case .unverified: return "未能确认设置值。请刷新查看当前值，避免重复操作。"
        }
    }
}

// Keep validation, authorization and verification separate so tests never need admin access.
enum SettingWriter {
    static func appleScript(_ setting: DeviceSetting, _ value: Int) throws -> String {
        guard setting.isValid(value) else { throw SettingError.invalid }
        // No shell variables, free-form arguments, user paths, credential prompts or scripts on disk.
        return """
        try
            do shell script "/usr/sbin/sysctl -w \(setting.sysctlName)=\(value)" with administrator privileges
            return "APPLIED"
        on error number -128
            return "CANCELLED"
        end try
        """
    }

    static func apply(_ setting: DeviceSetting, _ value: Int, read: () -> Int?,
                      authorize: (String) throws -> Void) throws -> String {
        let script = try appleScript(setting, value)
        guard let old = read(), setting.isValid(old) else { throw SettingError.unsupported }
        guard old != value else { return "\(setting.title)已为\(setting.valueText(value))，未重复写入。" }
        try authorize(script)
        guard read() == value else { throw SettingError.unverified }
        return "\(setting.title)已设为\(setting.valueText(value))，已核对驱动设定值。"
    }
}

#if os(macOS)
private enum DeviceIO {
    // sysctlbyname reads one bounded field without enumerating unrelated system data.
    static func text(_ name: String) -> String {
        var bytes = [UInt8](repeating: 0, count: 16384)
        var size = bytes.count
        let rc = bytes.withUnsafeMutableBytes { raw in
            sysctlbyname(name, raw.baseAddress, &size, nil, 0)
        }
        guard rc == 0, size > 0, size <= bytes.count else { return "" }
        return String(decoding: bytes.prefix(size).prefix(while: { $0 != 0 }), as: UTF8.self)
    }

    static func number(_ setting: DeviceSetting) -> Int? {
        var raw: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(setting.sysctlName, &raw, &size, nil, 0) == 0,
              size == MemoryLayout<Int32>.size, setting.isValid(Int(raw)) else { return nil }
        return Int(raw)
    }

    private static func output(_ path: String, _ args: [String]) -> Data? {
        let process = Process(), out = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = out
        do { try process.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, data.count <= 65536 else { return nil }
        return data
    }

    static func policy() -> Data? {
        output("/usr/bin/security", ["authorizationdb", "read", "system.login.screensaver"])
    }

    static func authorize(_ script: String) throws {
        guard let bytes = output("/usr/bin/osascript", ["-e", script]) else { throw SettingError.notApplied }
        switch String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) {
        case "APPLIED": return
        case "CANCELLED": throw SettingError.cancelled
        default: throw SettingError.notApplied
        }
    }
}
#endif

// Synchronous. Call from the UI's serial background queue.
func readDeviceSnapshot() -> DeviceSnapshot {
    #if os(macOS) && arch(arm64)
    let pm = DeviceIO.text("kern.unixnu_pm_settings")
    guard ShengParser.recognizes(pm) else { return DeviceSnapshot() }
    var values: [DeviceSetting: Int] = [:]
    for key in DeviceSetting.allCases { values[key] = DeviceIO.number(key) }
    let fp = DeviceIO.text("kern.unixnu_fingerprint")
    return ShengParser.snapshot(pm: pm, charger: DeviceIO.text("kern.unixnu_charger_diag"),
                               display: DeviceIO.text("kern.unixnu_disp_diag"),
                               cpu: DeviceIO.text("kern.unixnu_cpufreq"), fp: fp, settings: values,
                               policy: fp.hasPrefix("sensor=fpc1020 ") ? DeviceIO.policy() : nil,
                               dp: DeviceIO.text("kern.unixnu_dp_status"))
    #else
    return DeviceSnapshot()
    #endif
}

func applyDeviceSetting(_ setting: DeviceSetting, value: Int) throws -> String {
    #if os(macOS) && arch(arm64)
    guard ShengParser.recognizes(DeviceIO.text("kern.unixnu_pm_settings")) else { throw SettingError.unsupported }
    return try SettingWriter.apply(setting, value, read: { DeviceIO.number(setting) }, authorize: DeviceIO.authorize)
    #else
    throw SettingError.unsupported
    #endif
}
