// Build with Backend.swift as a separate executable. No device access or authorization.
import Foundation

@main
struct BackendTests {
    private static var checks = 0
    static func check(_ value: @autoclosure () -> Bool, _ name: String) {
        checks += 1
        if !value() { fatalError("Backend check failed: \(name)") }
    }

    static func expect(_ expected: SettingError, _ body: () throws -> Void) {
        do {
            try body()
            fatalError("Unexpected success")
        } catch let actual as SettingError {
            check(actual == expected, "error must describe the actual failure")
        } catch {
            fatalError("Unexpected error type")
        }
    }

    static func plist(_ object: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
    }

    static func main() throws {
        // Synthetic strings mirror the kernel's exact row names, masks and units.
        let pm = "mode=1 mask=0x1000e charge_limit=80 kb_bl=34 led=0 ac=1 panel_off=0 sleep=0 stage=2 cb=6"
        let charger = """
        battery: st=4 pct=81 mv=8030 ma=-212 temp=3165 fl=13 cyc=499 ans=5 to=0 ntf=3 usb=0 full=9800 design=10000 cycles=29 drop=0 refuse=0
        battery-raw: cap=8100 g1=4000/4900 g2=4000/4900 temp=3165 cur=212000 valid=ffffffff lastto=-1
        charger: on=1 type=2 adap=0 real=3 auth=1550000 lim=0 res=0
        charger-auth: state=3 attach=0 result=0
        """
        let disp = """
        [gpu dcvs] level=5 changes=100 failed=0 busy=68% touch=2 wake=0
        [thermal] n=330 cpu0-2 42.7/72.1 cpu3-6 50.2/61.0 cpu7 49.3/88.1 cpuss 57.5/84.0 gpu 41.9/69.3 modem -/-
        [thermal lmh] d0 1200/1300 MHz en1
        [sleep] stage=2 sleeps=27 lid=4 pwr=19 will=26 woke=25 btn_stage=3 btn_irqs=501 btn_rpts=283
        [sleep psci] state=0x40000004 att=37 pd=30 inl=7 err=45 rc=0
        [disp pm] fsm=1 gated=0 slp=10 wk=9 dcs=3/0 err=-3 wk_ms=62
        [touch] st=4 fr=1000 err=0 irq=99/82/0 wake=10/9/1/3 rc=0 fw=0x13
        """
        let cpu = """
        version=1 available=1 sequence=79 sample_ns=640000000 age_ns=123456 interval_ns=40000000 mode=2 busy_valid=1
        d0 cpus=0-2 cores=A510/E mapped=1 enabled=1 ready=1 state_khz=499200 vote_khz=900000 busy_pm=401
        d1 cpus=3-6 cores=A715+A710/M mapped=1 enabled=1 ready=1 state_khz=1209600 vote_khz=2500000 busy_pm=242
        d2 cpus=7 cores=X3/P mapped=1 enabled=1 ready=1 state_khz=2208000 vote_khz=2600000 busy_pm=200
        l3 mapped=1 enabled=1 vote_khz=500000
        cpu_busy_pm=100,300,500,700,200,400,600,800
        """
        let fp = "sensor=fpc1020 rail=pm(3300mV) rst=1 irq=1 stage=4 powered=1 resets=0 err=0 qsee=7 fw=1234 qerr=0"
        let values: [DeviceSetting: Int] = [.powerMode: 1, .keyboardBacklight: 34, .chargeLimit: 80]
        let rules = ["org.unixnu.sheng-fingerprint.unlock", "org.unixnu.sheng-fingerprint.password-fallback"]
        let active = try plist(["class": "rule", "rule": rules, "k-of-n": 1])
        let s = ShengParser.snapshot(pm: pm, charger: charger, display: disp, cpu: cpu, fp: fp,
                                     settings: values, policy: active)
        check(s.isSupported && s.panelOff == false, "detect PM")
        check(s.batteryPercent == 81 && s.cycleCount == 29, "cycles versus cyc")
        check(s.batteryMV == 8030 && s.batteryMA == -212, "battery units and polarity")
        check(s.batteryCelsius == 31.65, "battery hundredths")
        check(s.pluggedIn == true && s.charging == false && s.full == false, "battery flags in hex")
        check(s.limitActive == true && s.limitFault == false && s.chargingText == "已暂停充电", "charger flags")
        check(s[.powerMode] == 1 && s[.keyboardBacklight] == 34 && s[.chargeLimit] == 80, "control values")
        check(s.cpuCelsius == 50.2 && s.gpuCelsius == 41.9, "current temperatures versus peak")
        check(s.cpuMHz == [499, 1210, 2208] && s.cpuBusy == 45, "domain rates and average")
        check(s.cpuFrequencyText == "499 / 1210 / 2208 MHz", "display rates")
        check(s.gpuBusy == 68 && s.gpuLevel == 5 && s.gpuMHz == 475, "GPU DCVS")
        check(s.sleeps == 27 && s.wakes == 25 && s.sleepRequests == 26, "sleep counters")
        check(s.buttonIRQs == 501 && s.buttonReports == 283 && s.buttonStage == 3, "button reports")
        check(s.lidWakes == 4 && s.powerWakes == 19 && s.sleepStage == 2, "wake sources")
        check(s.screenSleeps == 10 && s.screenWakes == 9 && s.screenWakeMS == 62, "screen standby")
        check(s.screenError == -3 && s.touchError == 0 && s.touchWakeReloads == 3, "error isolation")
        check(s.fingerprintStage == 4 && s.fingerprintQSEE == 7 && s.fingerprintError == 0, "sensor")
        check(s.fingerprintLockEnabled == true && s.fingerprintText == "传感器已初始化", "sensor and rule")

        let stockScalar = try plist(["class": "rule", "rule": "use-login-window-ui"])
        let stockList = try plist(["class": "rule", "rule": ["use-login-window-ui"]])
        let custom = try plist(["class": "rule", "rule": ["third-party"]])
        let changed = try plist(["class": "rule", "rule": rules, "k-of-n": 2])
        check(ShengParser.lockPolicy(stockScalar) == false && ShengParser.lockPolicy(stockList) == false, "stock lock")
        check(ShengParser.lockPolicy(changed) == nil && ShengParser.lockPolicy(custom) == nil, "custom lock")
        check(ShengParser.lockPolicy(Data([0xff, 0x00])) == nil, "invalid lock plist")

        let unknown = ShengParser.snapshot(pm: "", charger: charger, display: disp, cpu: cpu, fp: fp,
                                           settings: values, policy: active)
        check(!unknown.isSupported && unknown.powerMode == nil && unknown.batteryPercent == nil, "wrong device")
        let broken = ShengParser.snapshot(pm: pm, charger: "battery: st=4 pct=0 fl=1 temp=0 cycles=0\nbattery-raw: valid=0 temp=-999999",
            display: "[thermal] n=55 cpu7 -/40.0 gpu nan/70.0\n[gpu dcvs] level=93 busy=4294967295%",
            cpu: "version=1 available=1 busy_valid=1\ncpu_busy_pm=1,2,3,4,5,6,7,invalid",
            fp: "sensor=fpc1020 stage=4 err=0 qsee=4 qerr=-2", settings: [.powerMode: 123, .chargeLimit: 59])
        check(broken.isSupported && broken.keyboardBacklight == nil && broken.powerMode == nil && broken.chargeLimit == nil,
              "PM defaults never enable unavailable settings")
        check(broken.batteryCelsius == nil && broken.cycleCount == nil && broken.batteryPercent == nil, "missing validity bits")
        check(broken.cpuBusy == nil && broken.cpuMHz.isEmpty && broken.gpuBusy == nil && broken.gpuMHz == nil, "invalid GPU/CPU")
        check(broken.cpuCelsius == nil && broken.gpuCelsius == nil && broken.sleeps == nil, "missing telemetry")
        check(broken.fingerprintError == -2 && broken.fingerprintText == "缺少指纹固件", "QSEE failure")
        let partial = ShengParser.snapshot(pm: pm, charger: "battery: st=4 fl=17 pct=44 temp=2280\ncharger: auth=2000000",
            display: "", cpu: cpu.replacingOccurrences(of: "busy_valid=1", with: "busy_valid=0"), fp: "sensor=other stage=4",
            settings: [.powerMode: 0], policy: active)
        check(partial.charging == true && partial.limitFault == true && partial.chargingText == "充电中", "charge status")
        check(partial.cpuBusy == nil && partial.cpuMHz.count == 3, "CPU validity flag")
        check(partial.fingerprintStage == nil && partial.fingerprintLockEnabled == nil, "unknown sensor")
        check(DeviceSnapshot().chargingText == "—", "missing device")

        // The active timing is only in ext. The mode list describes capabilities,
        // and the EDID name is untrusted display data that must never reach the UI.
        func dpRead(_ report: String) -> DeviceSnapshot {
            ShengParser.snapshot(pm: pm, charger: "", display: "", cpu: "", fp: "", settings: [:], dp: report)
        }
        let dpHeader = "dp en=1(lvl=3) stage=7 alt=1(3) active=1 lanes=4 rev=0 hpd=1 pin=3 mux=1 svid=0xff01"
        let dpReport = """
        \(dpHeader)
        hw fsa=1(0x1) ps5169=1(0x2) dpver=0x12
        aux ok=1 err=0 stat=0 dpcd=1(rev=0x14 rate=540000 lanes=4 ef=1 tps3=1 tps4=0) sink=1
        link trained=1(cr=1 eq=1 v=0 p=0) rate=540000 lanes=4 map=0x1 ready=1(0x1) tpg=0 m/n=1/1 mvid=0
        dpu active=1 dual=0 flips=15 frames=50 vblanks=42 ur=0
        edid ok=1 bytes=128 mfg=TEST prod=0x1 size=30x20cm name="PRIVATE-NAME" audio=1(2ch) modes=1
        mode[0] 3840x2160@30 pclk=297000 hb=560 pref
        """
        let live = dpRead(dpReport + "\next conn=1 1920x1080@60 val=4/2(r0) flip=5/3 vsync=4 hp=1\n")
        check(live.dpSummary == "输出中 · 1920×1080 60 Hz", "active timing, not advertised EDID timing")
        check(!(live.dpAdvice ?? "").contains("PRIVATE-NAME"), "no EDID data in advice")
        check(dpRead(dpReport).dpSummary == "视频输出已就绪", "truncated report without ext")
        check(dpRead(dpReport + "\next conn=1 0x999999@60 val=0/0").dpSummary == "视频输出已就绪", "ignore invalid timing")
        check(dpRead(dpReport.replacingOccurrences(of: "tpg=0", with: "tpg=1")).dpSummary == "输出测试图案", "TPG")
        check(dpRead(dpReport.replacingOccurrences(of: "ready=1(", with: "ready=0(")).dpSummary == "链路已建立", "not ready")
        check(dpRead(dpReport.replacingOccurrences(of: "trained=1(", with: "trained=0(")).dpSummary == "视频链路未就绪", "training incomplete")
        check(dpRead(dpReport.replacingOccurrences(of: "hpd=1", with: "hpd=0")).dpSummary == "等待连接外接屏", "disconnected")
        check(dpRead(dpHeader).dpSummary == "已检测到连接", "partial report")
        check(dpRead("dp en=0(lvl=0) stage=0 alt=0(0) active=0 lanes=0 rev=0 hpd=0").dpSummary == "外接显示未启用", "DP off")
        for level in [1, 2] {
            let diagnostic = dpHeader.replacingOccurrences(of: "lvl=3", with: "lvl=\(level)")
            check(dpRead(diagnostic).dpSummary == "外接显示测试模式", "DP diagnostics only")
        }
        check(dpRead("dp invalid").dpSummary == nil && s.dpSummary == nil && s.dpAdvice == nil, "missing status")

        let allowed: [(DeviceSetting, [Int], String)] = [
            (.chargeLimit, [0] + Array(60...95), "kern.unixnu_charge_limit"),
            (.powerMode, [0, 1, 2], "kern.unixnu_power_mode"),
            (.keyboardBacklight, Array(0...100), "kern.unixnu_kb_backlight")
        ]
        check(DeviceSetting.allCases.count == allowed.count, "only three controls")
        for (key, range, name) in allowed {
            for value in [Int.min, Int.max] + Array(-3...104) {
                if range.contains(value) {
                    let script = try SettingWriter.appleScript(key, value)
                    let lines = script.components(separatedBy: .newlines).filter { $0.contains("do shell script") }
                    check(lines.map { $0.trimmingCharacters(in: .whitespaces) } ==
                          ["do shell script \"/usr/sbin/sysctl -w \(name)=\(value)\" with administrator privileges"],
                          "exact allowlisted command")
                } else {
                    expect(.invalid) {
                        _ = try SettingWriter.apply(key, value, read: { fatalError("invalid value read") },
                                                    authorize: { _ in fatalError("invalid value submitted") })
                    }
                }
            }
        }
        expect(.unsupported) {
            _ = try SettingWriter.apply(.chargeLimit, 80, read: { nil }, authorize: { _ in fatalError("unsupported") })
        }
        _ = try SettingWriter.apply(.powerMode, 0, read: { 0 }, authorize: { _ in fatalError("redundant write") })
        expect(.cancelled) {
            _ = try SettingWriter.apply(.keyboardBacklight, 62, read: { 20 }, authorize: { _ in throw SettingError.cancelled })
        }
        expect(.unverified) {
            _ = try SettingWriter.apply(.powerMode, 2, read: { 1 }, authorize: { _ in })
        }
        var simulated = 0, reads = 0, writes = 0
        let message = try SettingWriter.apply(.chargeLimit, 80, read: { reads += 1; return simulated },
            authorize: { _ in writes += 1; simulated = 80 })
        check(reads == 2 && writes == 1 && message.contains("80%"), "successful write verified once")
        print("Backend tests passed (\(checks) checks, simulated data only).")
    }
}
