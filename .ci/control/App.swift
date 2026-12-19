import AppKit
import CoreGraphics
import SwiftUI
import Combine
import Foundation

private enum CenterPage: String, CaseIterable, Identifiable {
    case home = "设备概览"
    case power = "充电与键盘"
    case performance = "性能监测"
    case unlock = "睡眠与指纹"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .home: return "square.grid.2x2"
        case .power: return "bolt.batteryblock"
        case .performance: return "speedometer"
        case .unlock: return "lock.shield"
        }
    }
}

private let missing = "—"
private let teal = Color(nsColor: .systemTeal)
private let panelColor = Color(nsColor: .controlBackgroundColor)
private let borderColor = Color(nsColor: .separatorColor).opacity(0.42)

private func value(_ n: Int?, _ unit: String = "") -> String {
    n.map { "\($0)\(unit)" } ?? missing
}

private func degrees(_ n: Double?) -> String {
    guard let n = n, n.isFinite else { return missing }
    return String(format: "%.1f °C", n)
}

private func yesNo(_ b: Bool?) -> String {
    b.map { $0 ? "是" : "否" } ?? missing
}

private func modeText(_ setting: DeviceSetting, _ number: Int?) -> String {
    guard let n = number else { return missing }
    switch setting {
    case .chargeLimit: return n == 0 ? "不限充" : "\(n)%"
    case .keyboardBacklight: return n == 0 ? "关闭" : "\(n)%"
    case .powerMode:
        switch n {
        case 0: return "自动档"
        case 1: return "低功耗"
        case 2: return "高性能"
        default: return "未知档位 \(n)"
        }
    }
}

private func lockText(_ enabled: Bool?) -> String {
    enabled.map { $0 ? "已启用" : "原生锁屏" } ?? "未确认"
}

private enum RequestedChange: Identifiable {
    case number(DeviceSetting, Int, Int)
    case lock(Bool)

    var id: String {
        switch self {
        case let .number(s, _, n): return "\(s.rawValue)-\(n)"
        case let .lock(enable): return enable ? "enable" : "restore"
        }
    }

    var title: String {
        switch self {
        case let .number(s, _, _): return "更改\(s.title)"
        case let .lock(enable): return enable ? "开启指纹锁屏" : "恢复原生锁屏"
        }
    }

    var startsLock: Bool {
        if case .lock(true) = self { return true }
        return false
    }
}

private struct Feedback {
    enum Style { case verified, caution, failed, copied }
    let style: Style
    let title: String
    let message: String
}

private final class CenterModel: ObservableObject {
    @Published private(set) var snapshot = DeviceSnapshot()
    @Published private(set) var updated: Date?
    @Published private(set) var reading = false
    @Published private(set) var applying = false
    @Published var feedback: Feedback?
    private let worker = DispatchQueue(label: "ShengControl.device", qos: .userInitiated)

    // Only one device transaction runs at a time. Older readings cannot
    // overwrite the post-authorization sample.
    func refresh() {
        guard !reading, !applying else { return }
        reading = true
        worker.async {
            let next = readDeviceSnapshot()
            DispatchQueue.main.async {
                self.snapshot = next
                self.updated = Date()
                self.reading = false
            }
        }
    }

    func apply(_ change: RequestedChange) {
        guard !applying else { return }
        applying = true
        feedback = nil
        worker.async {
            let outcome = Self.perform(change)
            DispatchQueue.main.async {
                self.snapshot = outcome.0
                self.updated = Date()
                self.feedback = outcome.1
                self.applying = false
            }
        }
    }

    private static func perform(_ change: RequestedChange) -> (DeviceSnapshot, Feedback) {
        let before = readDeviceSnapshot()
        guard before.isSupported else {
            return (before, Feedback(style: .failed, title: "未更改设置", message: "当前无法确认平板驱动状态，请刷新后重试。"))
        }
        do {
            switch change {
            case let .number(setting, previous, target):
                guard setting.isValid(target), before[setting] == previous else {
                    return (before, Feedback(style: .caution, title: "设置已变化或暂不可用", message: "本次没有写入。请核对当前读数，再选择需要的值。"))
                }
                let response = try applyDeviceSetting(setting, value: target)
                let after = readDeviceSnapshot()
                let actual = after[setting]
                let match = actual == target
                let details = "期望 \(modeText(setting, target))，回读 \(modeText(setting, actual))。"
                return (after, Feedback(style: match ? .verified : .caution,
                    title: match ? "\(setting.title)已确认" : "设置结果未确认",
                    message: details + (response.isEmpty ? "" : "\n" + response)))
            case let .lock(enable):
                let response = try setFingerprintLock(enabled: enable)
                let after = readDeviceSnapshot()
                let match = after.fingerprintLockEnabled == enable
                let note = match ? "回读结果为\(lockText(enable))。" : "未能独立确认当前策略。请保持桌面解锁，检查状态或恢复原生锁屏。"
                return (after, Feedback(style: match ? .verified : .caution,
                    title: match ? "\(change.title)已确认" : "锁屏策略需要核对",
                    message: note + (response.isEmpty ? "" : "\n" + response)))
            }
        } catch {
            let after = readDeviceSnapshot()
            let state: String
            switch change {
            case let .number(s, _, _): state = "\(s.title)回读为\(modeText(s, after[s]))。"
            case .lock: state = "锁屏策略回读为\(lockText(after.fingerprintLockEnabled))。未确认密码输入方式前请勿锁屏。"
            }
            return (after, Feedback(style: .failed, title: "操作未完成", message: error.localizedDescription + "\n" + state))
        }
    }

    func copyBrief() {
        let d = snapshot
        let stamp = updated?.formatted(date: .numeric, time: .standard) ?? missing
        // Strict allowlist. Never copy raw process output, account names,
        // authentication errors, device IDs or biometric material.
        let lines = [
            "小米平板 6S Pro · sheng   \(stamp)",
            "驱动已识别 \(yesNo(d.isSupported))",
            "电量 \(value(d.batteryPercent, "%"))  充电 \(yesNo(d.charging))  接电 \(yesNo(d.pluggedIn))  满电 \(yesNo(d.full))",
            "电池 \(degrees(d.batteryCelsius))  \(value(d.batteryMV, " mV"))  \(value(d.batteryMA, " mA"))  循环 \(value(d.cycleCount))",
            "充电上限 \(modeText(.chargeLimit, d.chargeLimit))  限制生效 \(yesNo(d.limitActive))  限制异常 \(yesNo(d.limitFault))",
            "键盘背光 \(modeText(.keyboardBacklight, d.keyboardBacklight))  性能 \(modeText(.powerMode, d.powerMode))",
            "CPU \(value(d.cpuBusy, "%"))  \(degrees(d.cpuCelsius))  频率 \(d.cpuMHz.isEmpty ? missing : d.cpuMHz.map { String($0) }.joined(separator: "/") + " MHz")",
            "GPU \(value(d.gpuBusy, "%"))  \(degrees(d.gpuCelsius))  档位 \(value(d.gpuLevel))  档位频率 \(value(d.gpuMHz, " MHz"))",
            "USB-C 视频输出  \(d.dpSummary ?? missing)",
            "睡眠 \(value(d.sleeps))  唤醒 \(value(d.wakes))  睡眠请求 \(value(d.sleepRequests))  睡眠阶段 \(value(d.sleepStage))",
            "按键唤醒 \(value(d.powerWakes))  开盖唤醒 \(value(d.lidWakes))  按键上报 \(value(d.buttonReports))  中断 \(value(d.buttonIRQs))  按键阶段 \(value(d.buttonStage))",
            "屏幕休眠 \(value(d.screenSleeps))  亮屏 \(value(d.screenWakes))  面板关闭 \(yesNo(d.panelOff))  触控错误码 \(value(d.touchError))",
            "亮屏耗时 \(value(d.screenWakeMS, " ms"))  屏幕错误码 \(value(d.screenError))  触控重载 \(value(d.touchWakeReloads))",
            "指纹阶段 \(value(d.fingerprintStage))  固件状态 \(value(d.fingerprintQSEE))  错误码 \(value(d.fingerprintError))  锁屏规则 \(lockText(d.fingerprintLockEnabled))"
        ]
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let ok = pasteboard.setString(lines.joined(separator: "\n"), forType: .string)
        feedback = Feedback(style: ok ? .copied : .failed, title: ok ? "已复制诊断简报" : "复制失败",
                            message: ok ? "仅包含设备状态和读数，不含账户、序列号或指纹数据。" : "暂时无法使用剪贴板。")
    }
}

private struct TouchStyle: ButtonStyle {
    var active = false
    var prominent = false
    var accent = Color.accentColor
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return configuration.label
            .font(.system(size: 14, weight: .medium))
            .padding(.horizontal, 13)
            .frame(minHeight: 44)
            .foregroundColor(prominent ? .white : (active ? accent : .primary))
            .background(shape.fill(prominent ? accent : (active ? accent.opacity(0.13) : Color.primary.opacity(0.055))))
            .overlay(shape.stroke(active && !prominent ? accent.opacity(0.55) : Color.clear, lineWidth: 1))
            .contentShape(shape)
            .opacity(!enabled ? 0.42 : configuration.isPressed ? 0.67 : 1)
    }
}

private struct Card<Content: View>: View {
    let title: String
    let symbol: String
    let content: Content
    init(_ title: String, _ symbol: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 9) {
                Image(systemName: symbol).foregroundStyle(Color.accentColor).frame(width: 21)
                Text(title).fontWeight(.semibold)
            }.font(.system(size: 17))
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(19)
        .background(RoundedRectangle(cornerRadius: 17, style: .continuous).fill(panelColor))
        .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(borderColor))
    }
}

private struct Metric: View {
    let name: String
    let reading: String
    init(_ name: String, _ reading: String) {
        self.name = name
        self.reading = reading
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name).font(.system(size: 13)).foregroundStyle(.secondary)
            Text(reading).font(.system(size: 17, weight: .semibold, design: .rounded))
                .monospacedDigit().lineLimit(2).minimumScaleFactor(0.78)
        }.frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct Note: View {
    let message: String
    var warning = false
    init(_ message: String, warning: Bool = false) {
        self.message = message
        self.warning = warning
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: warning ? "exclamationmark.triangle.fill" : "info.circle")
                .foregroundColor(warning ? .orange : .secondary)
            Text(message).font(.system(size: 14))
                .foregroundColor(warning ? .primary : .secondary)
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct LoadBar: View {
    let name: String
    let usage: Int?
    let temperature: Double?
    let color: Color
    var body: some View {
        VStack(spacing: 7) {
            HStack {
                Text(name).fontWeight(.semibold)
                Text(value(usage, "%")).fontWeight(.semibold).monospacedDigit()
                Spacer()
                Text(degrees(temperature)).foregroundStyle(.secondary).monospacedDigit()
            }.font(.system(size: 15))
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule().fill(color)
                        .frame(width: geo.size.width * CGFloat(min(100, max(0, usage ?? 0))) / 100)
                }
            }.frame(height: 9).accessibilityHidden(true)
        }.accessibilityElement(children: .combine)
    }
}

private struct BatterySummary: View {
    let d: DeviceSnapshot
    var body: some View {
        let level = d.batteryPercent ?? 0
        let color: Color = d.charging == true ? .green : (level <= 20 ? .orange : teal)
        HStack(spacing: 22) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.07), lineWidth: 10)
                Circle().trim(from: 0, to: CGFloat(min(100, max(0, level))) / 100)
                    .stroke(color, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(value(d.batteryPercent, "%"))
                    .font(.system(size: 29, weight: .semibold, design: .rounded))
                    .monospacedDigit().minimumScaleFactor(0.8)
            }.frame(width: 105, height: 105).padding(6)
            .accessibilityLabel("电量 \(value(d.batteryPercent, "%"))")
            VStack(alignment: .leading, spacing: 16) {
                Text(d.chargingText).font(.system(size: 20, weight: .semibold))
                HStack(spacing: 10) {
                    Metric("电池温度", degrees(d.batteryCelsius))
                    Metric("充电上限", modeText(.chargeLimit, d.chargeLimit))
                    Metric("循环次数", value(d.cycleCount))
                }
            }
        }
    }
}

private struct ResultLine: View {
    let feedback: Feedback
    let dismiss: () -> Void
    var body: some View {
        let error = feedback.style == .failed
        let warning = feedback.style == .caution
        let icon = error ? "xmark.circle.fill" : warning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
        let color: Color = error ? .red : warning ? .orange : .green
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(color).font(.title2).padding(.top, 3)
            VStack(alignment: .leading, spacing: 5) {
                Text(feedback.title).font(.headline)
                Text(feedback.message).font(.system(size: 14)).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) { Image(systemName: "xmark").accessibilityLabel("关闭提示") }.buttonStyle(TouchStyle())
        }.padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(color.opacity(0.11)))
    }
}

private struct Confirmation: View {
    let change: RequestedChange
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Label(change.title, systemImage: change.startsLock ? "lock.trianglebadge.exclamationmark" : "checkmark.shield")
                .font(.system(size: 21, weight: .semibold))
            switch change {
            case let .number(setting, old, new):
                HStack(spacing: 18) {
                    Metric("当前值", modeText(setting, old))
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    Metric("新设置", modeText(setting, new))
                }.padding(15).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                Note(setting.notice)
            case .lock(true):
                Text("请先确认锁屏后能输入账户密码。").font(.headline)
                Note("黑底锁屏可能没有屏幕键盘。若指纹识别失败且没有可用键盘，你可能无法返回桌面。没有可靠的密码输入方式时，请取消。", warning: true)
                Text("该设置会在重启后继续生效。首次登录仍需密码。这里只会修改策略，不会自动锁屏，也不会录入或删除指纹。")
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            case .lock(false):
                Text("将恢复系统原生锁屏并取消下次启动时的指纹锁屏。已录入的指纹会保留。此操作不会自动锁屏。")
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
            Text("系统可能会要求管理员授权。").foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(TouchStyle())
                Button(change.startsLock ? "确认开启" : "确认应用") {
                    dismiss()
                    confirm()
                }.buttonStyle(TouchStyle(prominent: true, accent: change.startsLock ? .red : .accentColor))
            }
        }.padding(26).frame(width: 460)
    }
}

private struct SettingControl: View {
    let setting: DeviceSetting
    let current: Int?
    let enabled: Bool
    let request: (RequestedChange) -> Void
    @State private var draft: Int? = nil

    private var options: [Int] {
        switch setting {
        case .chargeLimit: return [0, 60, 75, 80, 90, 95]
        case .keyboardBacklight: return [0, 25, 50, 75, 100]
        case .powerMode: return [0, 1, 2]
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let n = current, setting.isValid(n) {
                let target = draft ?? n
                HStack {
                    Text("当前").foregroundStyle(.secondary)
                    Text(modeText(setting, n)).fontWeight(.semibold)
                    Spacer()
                    if draft != nil && target != n {
                        Text("待应用  \(modeText(setting, target))").foregroundStyle(Color.accentColor)
                    }
                }.font(.system(size: 15)).monospacedDigit()
                HStack(spacing: 7) {
                    ForEach(options, id: \.self) { option in
                        Button {
                            draft = option
                        } label: {
                            Text(modeText(setting, option)).lineLimit(1).minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(TouchStyle(active: target == option))
                        .accessibilityValue(target == option ? "已选" : "")
                    }
                }
                HStack(spacing: 9) {
                    if setting != .powerMode {
                        let lower = setting == .chargeLimit ? 60 : 0
                        let upper = setting == .chargeLimit ? 95 : 100
                        Button {
                            draft = max(lower, target - 1)
                        } label: {
                            Image(systemName: "minus").frame(width: 18).accessibilityLabel("降低百分之一")
                        }.buttonStyle(TouchStyle()).disabled(target <= lower)
                        Text(modeText(setting, target)).font(.system(size: 17, weight: .medium)).monospacedDigit()
                            .frame(minWidth: 60)
                        Button {
                            draft = max(lower, min(upper, target + 1))
                        } label: {
                            Image(systemName: "plus").frame(width: 18).accessibilityLabel("提高百分之一")
                        }.buttonStyle(TouchStyle()).disabled(target >= upper)
                    }
                    Spacer()
                    if target != n {
                        Button("重置") { draft = nil }.buttonStyle(TouchStyle())
                    }
                    Button("应用设置") { request(.number(setting, n, target)) }
                        .buttonStyle(TouchStyle(prominent: true))
                        .disabled(!enabled || target == n || !setting.isValid(target))
                }
                Note(setting.notice, warning: setting == .powerMode)
            } else {
                Note(setting == .keyboardBacklight ? "没有读到背光设置。请确认键盘盖已连接并支持背光，再刷新。" : "驱动没有返回有效设置，暂时无法调整。")
            }
        }
        .disabled(!enabled)
        .onChange(of: current) { _, _ in draft = nil }
    }
}

private struct DisplayCard: View {
    let updated: Date?
    let dpSummary: String?
    let dpAdvice: String?
    private struct ScreenInfo: Identifiable {
        let id: Int
        let external: Bool?
        let mode: String
    }
    @State private var screens: [ScreenInfo] = []

    private func reload() {
        screens = NSScreen.screens.enumerated().map { index, screen in
            let key = NSDeviceDescriptionKey("NSScreenNumber")
            guard let number = screen.deviceDescription[key] as? NSNumber else {
                return ScreenInfo(id: index, external: nil, mode: missing)
            }
            let displayID = CGDirectDisplayID(number.uint32Value)
            let external = CGDisplayIsBuiltin(displayID) == 0
            var fields: [String] = []
            if let mode = CGDisplayCopyDisplayMode(displayID) {
                if mode.pixelWidth > 0 && mode.pixelHeight > 0 {
                    fields.append("\(mode.pixelWidth) × \(mode.pixelHeight)")
                }
                let hz = mode.refreshRate
                if hz.isFinite && hz > 0 {
                    fields.append(hz.formatted(.number.precision(.fractionLength(0...2))) + " Hz")
                }
            }
            return ScreenInfo(id: index, external: external, mode: fields.isEmpty ? missing : fields.joined(separator: " · "))
        }
    }

    var body: some View {
        Card("外接显示器", "display") {
            let count = screens.filter { $0.external == true }.count
            Text(count > 0 ? "系统识别到 \(count) 台外接显示器" : "系统未单独列出外接显示器")
                .font(.system(size: 15, weight: .semibold))
            ForEach(screens) { screen in
                HStack {
                    Text(screen.external.map { $0 ? "外接屏" : "内置屏" } ?? "显示器")
                    Spacer()
                    Text(screen.mode).monospacedDigit().foregroundStyle(.secondary)
                }.font(.system(size: 14))
            }
            Text("镜像时可能只显示一个逻辑桌面。刷新率来自系统显示模式。")
                .font(.system(size: 13)).foregroundStyle(.secondary)
            Divider()
            if let status = dpSummary {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("USB-C 视频输出").foregroundStyle(.secondary)
                    Spacer()
                    Text(status).fontWeight(.medium).monospacedDigit()
                }.font(.system(size: 14))
            }
            if let hint = dpAdvice { Note(hint) }
            Note("用支持视频的 USB-C 线或 USB-C 转 DP / HDMI 转接器连接。显示器选对应的输入源，先试 1080p、60 Hz。在「系统设置 → 显示器 → 用作」选择扩展或镜像。")
        }
        .onChange(of: updated, initial: true) { _, _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)) { _ in reload() }
    }
}

private struct ControlWindow: View {
    @StateObject private var model = CenterModel()
    @State private var page = CenterPage.home
    @State private var change: RequestedChange?
    @State private var autoRead = true
    @Environment(\.scenePhase) private var phase
    private let timer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()
    private var d: DeviceSnapshot { model.snapshot }
    private var available: Bool { d.isSupported && !model.applying }
    private var columns: [GridItem] { Array(repeating: GridItem(.flexible(), spacing: 16), count: 3) }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                header
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 15) {
                            Color.clear.frame(height: 0).id("top")
                            if model.applying {
                                HStack {
                                    ProgressView().controlSize(.small)
                                    Text("正在处理更改并回读状态，请等待授权完成。")
                                    Spacer()
                                }.padding(14)
                            } else if let feedback = model.feedback {
                                ResultLine(feedback: feedback) { model.feedback = nil }
                            }
                            if model.updated == nil {
                                ProgressView("正在读取设备状态…").padding(.top, 85)
                            } else {
                                if !d.isSupported {
                                    Note("未识别到适配的 UniXNU 平板驱动。设置已停用，请确认系统版本后重试。", warning: true)
                                }
                                switch page {
                                case .home: dashboard
                                case .power: power
                                case .performance: performance
                                case .unlock: unlock
                                }
                                Text("“—”表示暂时没有读数。所有变化都需要确认后才会应用。")
                                    .font(.system(size: 13)).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }.frame(maxWidth: 880).padding(.horizontal, 21).padding(.bottom, 25)
                        .frame(maxWidth: .infinity)
                    }
                    .onChange(of: page) { _, _ in proxy.scrollTo("top", anchor: .top) }
                    .onChange(of: model.applying) { _, _ in proxy.scrollTo("top", anchor: .top) }
                    .onChange(of: model.feedback?.title) { _, new in
                        if new != nil { proxy.scrollTo("top", anchor: .top) }
                    }
                }
            }.background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 750, minHeight: 485)
        .sheet(item: $change) { item in
            Confirmation(change: item) { model.apply(item) }
        }
        .onAppear { model.refresh() }
        .onChange(of: phase) { _, next in
            if next == .active && autoRead && change == nil { model.refresh() }
        }
        .onReceive(timer) { _ in
            if phase == .active && autoRead && change == nil { model.refresh() }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 11) {
                Image(systemName: "ipad.landscape").font(.system(size: 23, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text("小米平板 6S Pro").font(.system(size: 15, weight: .semibold))
                    Text("UniXNU · sheng").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }.padding(.vertical, 18).padding(.leading, 6)
            ForEach(CenterPage.allCases) { item in
                Button { page = item } label: {
                    HStack(spacing: 11) {
                        Image(systemName: item.symbol).font(.system(size: 17)).frame(width: 22)
                        Text(item.rawValue).font(.system(size: 15, weight: page == item ? .semibold : .regular))
                        Spacer()
                    }.frame(minHeight: 49)
                }
                .buttonStyle(TouchStyle(active: page == item))
            }
            Spacer(minLength: 8)
            Button { model.copyBrief() } label: {
                Label("复制诊断简报", systemImage: "doc.on.doc").frame(maxWidth: .infinity)
            }
            .buttonStyle(TouchStyle()).disabled(model.updated == nil || model.applying)
            Text("仅复制设备状态与读数").font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 13).padding(.bottom, 18).frame(width: 190)
        .background(.regularMaterial)
    }

    private var header: some View {
        HStack(spacing: 15) {
            VStack(alignment: .leading, spacing: 3) {
                Text(page.rawValue).font(.system(size: 24, weight: .semibold))
                if let time = model.updated {
                    Text("更新于 \(time.formatted(date: .omitted, time: .standard))")
                        .font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Spacer()
            Toggle("自动刷新", isOn: $autoRead).toggleStyle(.switch)
                .help("窗口处于前台时每 5 秒读取一次")
            Button { model.refresh() } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }.buttonStyle(TouchStyle()).disabled(model.reading || model.applying)
        }.padding(.horizontal, 22).frame(height: 78)
    }

    @ViewBuilder private var dashboard: some View {
        Card("电池状态", "battery.75") {
            BatterySummary(d: d)
            if d.limitFault == true { Note("充电控制报告异常，请核对实际充电状态。", warning: true) }
        }
        Card("实时负载", "waveform.path.ecg") {
            LoadBar(name: "CPU", usage: d.cpuBusy, temperature: d.cpuCelsius, color: .blue)
            LoadBar(name: "GPU", usage: d.gpuBusy, temperature: d.gpuCelsius, color: teal)
            Divider()
            HStack {
                Metric("性能模式", modeText(.powerMode, d.powerMode))
                Metric("GPU 档位", value(d.gpuLevel))
                Metric("电池电流", value(d.batteryMA, " mA"))
            }
        }
        DisplayCard(updated: model.updated, dpSummary: d.dpSummary, dpAdvice: d.dpAdvice)
        Card("常用设置", "slider.horizontal.3") {
            quick("键盘盖背光", modeText(.keyboardBacklight, d.keyboardBacklight), .power)
            quick("指纹锁屏", lockText(d.fingerprintLockEnabled), .unlock)
        }
    }

    private func quick(_ name: String, _ detail: String, _ destination: CenterPage) -> some View {
        Button { page = destination } label: {
            HStack {
                Text(name)
                Spacer()
                Text(detail).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
        }.buttonStyle(TouchStyle())
    }

    private func control(_ setting: DeviceSetting) -> some View {
        SettingControl(setting: setting, current: d[setting], enabled: available) { change = $0 }
    }

    @ViewBuilder private var power: some View {
        Card("充电上限", "battery.75") {
            control(.chargeLimit)
            if d.limitFault == true { Note("驱动报告充电限制异常，请确认设备是否仍在充电。", warning: true) }
        }
        Card("键盘盖背光", "keyboard") {
            control(.keyboardBacklight)
        }
        Card("电池详情", "bolt.fill") {
            BatterySummary(d: d)
            Divider()
            LazyVGrid(columns: columns, alignment: .leading, spacing: 15) {
                Metric("电压", value(d.batteryMV, " mV"))
                Metric("电流", value(d.batteryMA, " mA"))
                Metric("已接电源", yesNo(d.pluggedIn))
                Metric("正在充电", yesNo(d.charging))
                Metric("已充满", yesNo(d.full))
                Metric("正在限制充电", yesNo(d.limitActive))
            }
        }
    }

    @ViewBuilder private var performance: some View {
        Card("性能模式", "speedometer") { control(.powerMode) }
        Card("处理器", "cpu") {
            LoadBar(name: "CPU 平均负载", usage: d.cpuBusy, temperature: d.cpuCelsius, color: .blue)
            Divider()
            if d.cpuMHz.count == 3 {
                HStack {
                    Metric("节能核 · A510", value(d.cpuMHz[0], " MHz"))
                    Metric("性能核 · A715 / A710", value(d.cpuMHz[1], " MHz"))
                    Metric("超大核 · X3", value(d.cpuMHz[2], " MHz"))
                }
            } else {
                Metric("CPU 频率", d.cpuFrequencyText)
            }
            Note("CPU 温度显示各核心簇中的最高读数。")
        }
        Card("图形处理器", "memorychip") {
            LoadBar(name: "GPU 负载", usage: d.gpuBusy, temperature: d.gpuCelsius, color: teal)
            HStack {
                Metric("动态调频档位", value(d.gpuLevel))
                Metric("档位对应频率", value(d.gpuMHz, " MHz"))
                Metric("电池温度", degrees(d.batteryCelsius))
            }
        }
    }

    @ViewBuilder private var unlock: some View {
        Card("指纹锁屏", "touchid") {
            HStack {
                Metric("当前策略", lockText(d.fingerprintLockEnabled))
                Metric("指纹服务", d.fingerprintText)
            }
            Note("黑底锁屏可能没有屏幕键盘。没有可靠的密码输入方式时，建议保留原生锁屏。", warning: true)
            HStack(spacing: 12) {
                Button { change = .lock(true) } label: {
                    Text("开启指纹锁屏").frame(maxWidth: .infinity)
                }.buttonStyle(TouchStyle())
                Button { change = .lock(false) } label: {
                    Text("恢复原生锁屏").frame(maxWidth: .infinity)
                }.buttonStyle(TouchStyle())
            }.disabled(!available)
            Text("操作不会自动锁屏。当前策略只反映授权规则，无法验证指纹识别结果。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Metric("指纹服务阶段", value(d.fingerprintStage))
                Metric("指纹固件状态", value(d.fingerprintQSEE))
                Metric("指纹错误码", value(d.fingerprintError))
            }
        }
        Card("睡眠与唤醒", "moon") {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                Metric("系统睡眠", value(d.sleeps))
                Metric("系统唤醒", value(d.wakes))
                Metric("睡眠请求", value(d.sleepRequests))
                Metric("电源键唤醒", value(d.powerWakes))
                Metric("开盖唤醒", value(d.lidWakes))
                Metric("睡眠阶段", value(d.sleepStage))
                Metric("屏幕休眠", value(d.screenSleeps))
                Metric("屏幕唤醒", value(d.screenWakes))
                Metric("屏幕状态", d.panelOff.map { $0 ? "已熄屏" : "已亮屏" } ?? missing)
                Metric("亮屏耗时", value(d.screenWakeMS, " ms"))
                Metric("屏幕错误码", value(d.screenError))
            }
        }
        Card("按键与触控", "hand.tap") {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                Metric("按键上报", value(d.buttonReports))
                Metric("按键中断", value(d.buttonIRQs))
                Metric("按键阶段", value(d.buttonStage))
                Metric("触控错误码", value(d.touchError))
                Metric("唤醒触控重载", value(d.touchWakeReloads))
            }
            Note("按键统计包括电源键和音量键。此页只读取睡眠与按键状态，不会触发休眠。")
        }
    }
}

private final class ControlDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct ShengControlApp: App {
    @NSApplicationDelegateAdaptor(ControlDelegate.self) private var delegate
    var body: some Scene {
        Window("小米平板控制中心", id: "main") {
            ControlWindow().tint(.blue)
        }
        .defaultSize(width: 950, height: 710)
        .windowResizability(.contentMinSize)
    }
}
