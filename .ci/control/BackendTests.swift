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
