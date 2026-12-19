import Foundation

private struct LockFailure: LocalizedError {
    var detail: String
    var errorDescription: String? { detail }
}

// No paths, shell commands, account names or authorization data come from the UI.
func setFingerprintLock(enabled: Bool) throws -> String {
    guard FileManager.default.isExecutableFile(atPath: "/Library/PrivilegedHelperTools/org.unixnu.sheng-fingerprint/sheng-fp-login-policy") else {
        throw LockFailure(detail: "当前系统未提供小米指纹锁屏管理工具。")
    }
    let script = """
    on run argv
        set jobText to item 1 of argv
        set actionName to item 2 of argv
        if actionName is not "enable" and actionName is not "restore" then error "Invalid operation"
        set cmd to "/bin/sh -c " & quoted form of jobText & " sh " & quoted form of actionName & " 2>&1"
        try
            return do shell script cmd with administrator privileges
        on error number -128
            return "CANCELLED"
        end try
    end run
    """
    let proc = Process(), pipe = Pipe()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    proc.arguments = ["-e", script, lockPolicyProgram, enabled ? "enable" : "restore"]
    proc.standardInput = FileHandle.nullDevice
    proc.standardOutput = pipe
    proc.standardError = pipe
    try proc.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    let response = String(decoding: data.prefix(2400), as: UTF8.self)
        .replacingOccurrences(of: "\r", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    if response == "CANCELLED" { throw LockFailure(detail: "已取消系统授权。") }
    guard proc.terminationStatus == 0, response.contains(enabled ? "开启成功" : "恢复成功") else {
        throw LockFailure(detail: response.isEmpty ? "锁屏设置结果不明，请暂时保持桌面解锁。" : response)
    }
    return response
}
