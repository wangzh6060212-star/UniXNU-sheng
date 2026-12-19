set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
unset ENV BASH_ENV CDPATH OPENSSL_CONF OPENSSL_MODULES PERL5OPT PERL5LIB
umask 077
mode=$1
db=/private/var/db/sheng-fp
helper_dir=/Library/PrivilegedHelperTools/org.unixnu.sheng-fingerprint
bundle=/Library/Security/SecurityAgentPlugins/ShengFingerprint.bundle
helper=$helper_dir/sheng-fp-login-policy
marker=$db/screensaver_enabled
blocked=$db/lockscreen_disabled
backup=$db/screensaver-original.plist
guard=$db/.lockscreen-change
main_right=system.login.screensaver
fp_right=org.unixnu.sheng-fingerprint.unlock
pw_right=org.unixnu.sheng-fingerprint.password-fallback
stock_rule=use-login-window-ui
fail() { printf '%s\n' "$*" >&2; exit 1; }
exists() { [ -e "$1" ] || [ -L "$1" ]; }
safe_path() {
    [ ! -L "$1" ] || return 1
    case "$2" in
        dir) [ -d "$1" ] || return 1 ;;
        file) [ -f "$1" ] || return 1 ;;
        *) return 1 ;;
    esac
    meta=$(stat -f '%u %Lp %l' "$1") || return 1
    kind=$2
    set -- $meta
    [ "$#" = 3 ] && [ "$1" = 0 ] || return 1
    case "$2" in ''|*[!0-7]*) return 1 ;; esac
    [ $((0$2 & 0022)) -eq 0 ] || return 1
    [ "$kind" = dir ] || [ "$3" = 1 ]
}
verify_binary() {
    safe_path "$1" file && [ -x "$1" ] || return 1
    if [ -x /usr/bin/openssl ]; then
        raw_hash=$(openssl dgst -sha256 < "$1") || return 1
        hash=${raw_hash##* }
    else
        raw_hash=$(shasum -a 256 < "$1") || return 1
        hash=${raw_hash%% *}
    fi
    [ "$hash" = "$2" ]
}
get_rule() { security authorizationdb read "$1" 2>/dev/null; }
field() { printf '%s' "$1" | plutil -extract "$2" raw -o - - 2>/dev/null; }
run_policy() { "$helper" "$1"; }
stock() {
    [ "$(field "$1" class)" = rule ] || return 1
    value=$(field "$1" rule) || return 1
    [ "$value" = "$stock_rule" ] ||
        { [ "$value" = 1 ] && [ "$(field "$1" rule.0)" = "$stock_rule" ]; }
}
project() {
    [ "$(field "$1" class)" = rule ] &&
    [ "$(field "$1" rule)" = 2 ] &&
    [ "$(field "$1" rule.0)" = "$fp_right" ] &&
    [ "$(field "$1" rule.1)" = "$pw_right" ] &&
    [ "$(field "$1" k-of-n)" = 1 ]
}
read_stock() {
    live=$(get_rule "$main_right") && stock "$live"
}
read_enabled() {
    live=$(get_rule "$main_right") && project "$live" || return 1
    pass_rule=$(get_rule "$pw_right") && stock "$pass_rule" || return 1
    scan_rule=$(get_rule "$fp_right") || return 1
    [ "$(field "$scan_rule" class)" = evaluate-mechanisms ] &&
    [ "$(field "$scan_rule" mechanisms)" = 1 ] &&
    [ "$(field "$scan_rule" mechanisms.0)" = 'ShengFingerprint:unlock,privileged' ]
}
cleanup() {
    rc=$?
    trap - EXIT HUP INT TERM
    set +e
    if [ "$rollback" = 1 ]; then
        if [ "$created" = 1 ] && safe_path "$marker" file; then rm -f "$marker"; fi
        if ! read_stock; then run_policy --disable; fi
        if read_stock && ! exists "$marker"; then
            echo '本次开启未完成。已核实原生锁屏仍然生效。' >&2
        else
            echo '无法确认回退。请保持登录，点「恢复原生锁屏」。' >&2
        fi
        rc=1
    fi
    rmdir "$guard" || echo '操作标记未能清理，请保留错误提示。' >&2
    exit "$rc"
}
# MAIN
[ "$(id -u)" = 0 ] || fail '没有取得系统管理员授权。'
[ "$(uname -s)" = Darwin ] && [ "$(uname -m)" = arm64 ] || fail '请在目标平板上运行。'
case "$mode" in enable|restore) ;; *) fail '未知操作。' ;; esac
safe_path "$db" dir || fail '未找到安全的 UniXNU 指纹服务目录。'
safe_path "$helper_dir" dir || fail '指纹服务程序目录不符合要求。'
verify_binary "$helper" 5b51cbc5069260dfbd1aa52eed3ca6658ab8334e2c8f8585bc663218e7b599e5 ||
    fail '锁屏管理工具和已验证版本不一致，已停止。'
rollback=0
created=0
mkdir "$guard" 2>/dev/null || fail '无法独占操作。请检查另一个脚本是否在运行。'
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
original=$(get_rule "$main_right") || fail '读不到当前锁屏策略，已停止。'
if stock "$original"; then
    before=stock
elif project "$original"; then
    before=project
else
    fail '检测到其他锁屏策略，已保留原设置。'
fi
has_marker=0
if exists "$marker"; then
    safe_path "$marker" file || fail '开机标记权限异常，已停止。'
    has_marker=1
fi
if [ "$mode" = restore ]; then
    # Prevent reactivation on next boot, even if the current rule cannot be restored.
    if [ "$has_marker" = 1 ]; then
        rm -f "$marker" || fail '无法撤销开机标记，请保留当前桌面。'
    fi
    if [ "$before" = project ]; then
        run_policy --disable || fail '已取消下次自动启用，当前锁屏尚未确认恢复。请先不要锁屏。'
    fi
    read_stock && ! exists "$marker" || fail '原生锁屏回读未通过，请先不要锁屏。'
    echo '恢复成功。已核实原生锁屏策略，已关闭指纹锁屏的开机启用。已录入的指纹保留。'
    exit 0
fi
if exists "$blocked"; then fail '已设置锁屏禁用标记，本工具会保留它。'; fi
if [ "$before" = stock ] && { exists "$backup" || [ "$has_marker" = 1 ]; }; then
    fail '原生锁屏下存在旧备份或旧标记，已停止。请保留现场，不要手动删除。'
fi
sensor=$(sysctl -n kern.unixnu_fingerprint 2>/dev/null) || fail '未找到小米指纹驱动。'
case "$sensor" in sensor=fpc1020\ *) ;; *) fail '当前指纹驱动不匹配。' ;; esac
safe_path "$db/owner_uid" file || fail '无法确认指纹所属用户。'
owner=$(cat "$db/owner_uid") || fail '无法读取指纹所属用户。'
case "$owner" in ''|*[!0-9]*) fail '指纹所属用户记录异常。' ;; esac
[ "$owner" -ge 500 ] && [ "$owner" -lt 65534 ] && [ "$owner" = "$(stat -f '%u' /dev/console)" ] ||
    fail '请登录最初录入指纹的本地账户后重试。'
safe_path "$db/db.bin" file && [ -s "$db/db.bin" ] || fail '指纹库缺失或权限异常，请先检查 Xiaomi Fingerprint。'
verify_binary "$helper_dir/sheng-fp-cli" f7344e5163e48e0adbaa71b8929853a1a6c071e950148acdfd82d74f120113e2 ||
    fail '指纹识别程序不匹配。'
safe_path "$bundle" dir &&
verify_binary "$bundle/Contents/MacOS/ShengFingerprint" 89832771ded2cd3753baee8d4b1ca86aa7583fa05dbf6426522438d0099f5b33 &&
codesign --verify --strict "$bundle" || fail '指纹插件版本或签名校验失败。'
if [ "$before" = stock ]; then
    rollback=1
    run_policy --enable || fail '系统工具未能完成开启。'
fi
read_enabled || fail '指纹规则或密码回退未能通过验证，请不要锁屏。'
safe_path "$backup" file && [ -s "$backup" ] || fail '未找到系统工具保存的原生锁屏备份，请不要锁屏。'
saved=$(plutil -convert xml1 -o - "$backup") && stock "$saved" || fail '原生锁屏备份校验失败，请不要锁屏。'
if [ "$has_marker" = 0 ]; then
    (set -C; : > "$marker") || fail '无法创建开机启用标记。'
    created=1
fi
safe_path "$marker" file && ! exists "$blocked" || fail '开机标记校验失败。'
rollback=0
echo '开启成功。已核实指纹解锁、密码回退、原生锁屏备份和开机标记。'
echo '请先确认有可用的密码输入方式，再手动锁屏。开机首次登录仍需密码。'
