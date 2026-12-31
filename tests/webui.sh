#!/usr/bin/env bash
# 本地回归：运行实际配置读写和 WebUI，隔离 Android 命令及子脚本。
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
cleanup() {
    rm -f "$tmp"/{common,webui_api,service,telemetry,sim_5g_follow}.sh \
          "$tmp/state/config.conf" "$tmp/state/bg_restrict.list" "$tmp/state/appops_bg.state" "$tmp/state/logs/run.log"
    rm -f "$tmp/state/mock_modes" "$tmp/state/mock_writes"
    rmdir "$tmp/state/config.conf.tmp" 2>/dev/null || :
    rmdir "$tmp/state/logs" "$tmp/state" "$tmp/run" "$tmp"
}
trap cleanup EXIT
sed -e 's|^STATEDIR=.*|STATEDIR="$MODDIR/state"|' -e 's|^RUNDIR=.*|RUNDIR="$MODDIR/run"|' \
    module/common.sh > "$tmp/common.sh"
cat >> "$tmp/common.sh" <<'SH'
cmd() { :; }
dumpsys() { :; }
getprop() { :; }
pidof() { return 1; }
SH
# 手机上用原生 awk 跑，同样覆盖 WebUI 的 Android 参数处理，而不是 Termux 的 awk。
if [ -x /system/bin/awk ]; then
    printf '%s\n' 'awk() { /system/bin/awk "$@"; }' >> "$tmp/common.sh"
fi
sed -e 's|/system/bin/sh|sh|g' -e 's|/sys/|/nonexistent/|g' module/webui_api.sh > "$tmp/webui_api.sh"
for script in service telemetry sim_5g_follow; do
    cat > "$tmp/$script.sh" <<'SH'
if [ "${0##*/} $1" = "$FAIL" ]; then exit 7; fi
exit 0
SH
done
mkdir -p "$tmp/state"
conf="$tmp/state/config.conf"
sim='AUTO_5G_FOLLOW_DATA DISABLE_SMART_DUAL_SIM'
tele='STOP_PERFETTO STOP_MISIGHT DISABLE_WIFI_SCAN DISABLE_BLE_SCAN ENABLE_MGLRU'
for key in $sim $tele BG_RESTRICT; do echo "$key=1"; done > "$conf"
api() { sh "$tmp/webui_api.sh" "$@"; }
failed=0
fail() { echo "FAIL: $*" >&2; failed=1; }
check_restore() {
    local target=$1 keys=$2 rc=0 key out
    shift 2
    out=$(FAIL="$target" api "$@") || rc=$?
    export RESTORE_ERROR="$out"
    if [[ $rc == 0 || $out != *'"ok":false'* || $out != *'"configSaved":true'* || $out != *'"error":'* ]]; then
        fail "$* swallowed $target error (exit=$rc, ${out:0:60})"
    fi
    for key in $keys; do grep -qx "$key=0" "$conf" || fail "$key not saved"; done
}
check_restore 'service.sh --sync-bg-restrict' BG_RESTRICT set-config BG_RESTRICT 0
check_restore 'sim_5g_follow.sh --restore' AUTO_5G_FOLLOW_DATA set-config AUTO_5G_FOLLOW_DATA 0
check_restore 'sim_5g_follow.sh --restore-smart' DISABLE_SMART_DUAL_SIM set-config DISABLE_SMART_DUAL_SIM 0
check_restore 'telemetry.sh --apply-perfetto' STOP_PERFETTO set-config STOP_PERFETTO 0
check_restore 'telemetry.sh --apply-misight' STOP_MISIGHT set-config STOP_MISIGHT 0
for key in DISABLE_WIFI_SCAN DISABLE_BLE_SCAN; do
    check_restore 'telemetry.sh --apply-scan' "$key" set-config "$key" 0
done
check_restore 'telemetry.sh --apply-mglru' ENABLE_MGLRU set-config ENABLE_MGLRU 0
for key in $sim $tele; do echo "$key=1"; done > "$conf"
check_restore 'sim_5g_follow.sh --restore' "$sim" restore-sim
check_restore 'telemetry.sh --restore' "$tele" restore-telemetry
for action in restore-sim restore-telemetry 'set-config BG_RESTRICT 1' 'set-config BG_RESTRICT 0'; do
    out=$(api $action)
    [[ $out == *'"ok":true'* && $out == *'"config":{'* ]] || fail "$action missing inline status"
done
export STATUS="$out"
echo com.example > "$tmp/state/bg_restrict.list"
if out=$(FAIL='service.sh --bg-restore' api bg-toggle com.example restore); then fail 'single app restore'; fi
[[ $out == *'"ok":false'* && -s $tmp/state/bg_restrict.list ]] || fail 'lost single app on error'
# 用真实服务入口复核总开关的两种方向，而不只是在 API 下层注入退出码。
cp module/service.sh "$tmp/service.sh"
cat >> "$tmp/common.sh" <<'SH'
pm() { [ "$2" != com.gone ]; }
cmd() {
    case "$1:$2" in
        appops:get)
            case "$3" in
                com.gone) return 1 ;;
                com.example) [ "$MISSING_EXAMPLE" != 1 ] || return 1 ;;
                com.external) echo 'RUN_ANY_IN_BACKGROUND: ignore'; return ;;
                com.unknown) return 0 ;;
            esac
            mode="$(awk -F= -v p="$3" '$1==p {m=$2} END {print m}' "$STATEDIR/mock_modes")"
            if [ -n "$mode" ]; then echo "RUN_ANY_IN_BACKGROUND: $mode"; else echo 'No operations.'; fi ;;
        appops:set)
            echo "$3=$5" >> "$STATEDIR/mock_writes"
            [ "$3" != com.example ] || return 1
            [ "$5" != ignore ] || grep -q "^$3=" "$STATEDIR/appops_bg.state" || return 1
            [ "$3" != com.unconfirmed ] || return 0
            echo "$3=$5" >> "$STATEDIR/mock_modes" ;;
        appops:query-op)
            awk -F= '{m[$1]=$2} END{for(p in m) if(m[p]=="ignore") print p}' "$STATEDIR/mock_modes"
            echo com.external ;;
    esac
}
SH
backup="$tmp/state/appops_bg.state"
: > "$tmp/state/mock_modes"
out=$(api bg-toggle com.example restrict)
[[ $out == *'"applied":false'* && ! -e $tmp/state/mock_writes ]] || fail 'disabled toggle attempted a write'
echo 'BG_RESTRICT=1' >> "$conf"
mkdir "$backup"
if out=$(api bg-toggle com.backup restrict); then fail 'backup failure reported success'; fi
[[ $out == *'"configSaved":true'* && ! -e $tmp/state/mock_writes ]] || fail 'write attempted without backup'
rmdir "$backup"
if api bg-toggle com.unknown restrict >/dev/null; then fail 'unrecognized query treated as default'; fi
[[ ! -e $tmp/state/mock_writes && ! -e $backup ]] || fail 'changed mode without known original'
out=$(api bg-toggle com.gone restrict)
[[ $out == *'"applied":false'* && ! -e $tmp/state/mock_writes ]] || fail 'uninstalled app treated as active'
out=$(api bg-toggle com.default restrict)
[[ $out == *'"applied":true'* ]] && grep -qx 'com.default=default' "$backup" || fail 'default was not backed up before writing'
out=$(api bg-toggle com.external restrict)
[[ $out == *'"applied":true'* ]] && ! grep -q '^com.external=' "$backup" || fail 'existing external restriction not recognized'
if out=$(api bg-toggle com.unconfirmed restrict); then fail 'write without matching readback reported success'; fi
[[ $out == *'"configSaved":true'* ]] && grep -qx 'com.unconfirmed=default' "$backup" || fail 'unconfirmed write lost recovery state'
if out=$(api bg-toggle com.example restrict); then fail 'write failure reported success'; fi
[[ $out == *'"configSaved":true'* ]] && grep -qx 'com.example=default' "$backup" || fail 'failed write lost recovery state'
out=$(api status)
[[ $out == *'"bg":{"enabled":true,"listCount":7,"activeCount":2}'* ]] || fail 'status counted backups or selections as effective'

printf '%s\n' com.example com.other > "$tmp/state/bg_restrict.list"
if out=$(api set-config BG_RESTRICT 1); then fail 'AppOps enable swallowed write failure'; fi
[[ $out == *'"ok":false'* && $out == *'"configSaved":true'* ]] || fail 'missing enable error'
grep -qx 'com.other=default' "$backup" || fail 'skipped next app'
if out=$(api set-config BG_RESTRICT 0); then fail 'AppOps disable swallowed write failure'; fi
[[ $out == *'"ok":false'* && $(<"$backup") == 'com.example=default' ]] || fail 'lost pending restore'
echo 'pm() { [ "$2" = android ]; }' >> "$tmp/common.sh"
out=$(MISSING_EXAMPLE=1 api set-config BG_RESTRICT 1) || fail 'confirmed uninstalled package blocked enable'
[[ $out == *'"bg":{"enabled":true,"listCount":2,"activeCount":1}'* ]] || fail 'enabling with multiple selections must return effective count'
printf '%s\n' "$out" | node -e 'const st = JSON.parse(require("node:fs").readFileSync(0, "utf8")); if (!st.ok || st.config.BG_RESTRICT !== 1) process.exit(1)' || fail 'invalid inline status after enabling'
grep -qx 'com.example' "$tmp/state/bg_restrict.list" || fail 'removed user selection'
echo 'pm() { return 1; }' >> "$tmp/common.sh"
if MISSING_EXAMPLE=1 api set-config BG_RESTRICT 1 >/dev/null; then fail 'PM unavailable mistaken for missing package'; fi
mkdir "$conf.tmp"
if out=$(api set-config BG_RESTRICT 1 2>/dev/null); then fail 'config write failed silently'; fi
[[ $out == *'"ok":false'* && $out != *'"configSaved":true'* ]] || fail 'configuration not actually saved'

# 驱动真实事件绑定，验证失败时不把已经保存的配置反转；同时检查恢复按钮。
node --input-type=module <<'JS' || failed=1
const fresh = JSON.parse(process.env.STATUS);
const elements = {};
const element = (id) => elements[id] ??= {
  dataset: {}, classList: {add(){}, remove(){}, toggle(){}}, appendChild(){}, setAttribute(){},
  addEventListener(name, handler) { this[name] = handler; },
  showModal() { this.returnValue = 'confirm'; this.close(); },
};
const toggle = element('bg');
const logTab = element('log-tab');
logTab.dataset.log = 'sim';
const bgTab = element('bg-tab');
bgTab.dataset.subtab = 'bg';
const colors = [];
toggle.dataset.conf = 'BG_RESTRICT';
globalThis.window = globalThis;
globalThis.HTMLDialogElement = {prototype: {closedBy: ''}};
globalThis.document = {
  documentElement: element('root'), getElementById: element, createElement: element,
  querySelectorAll: selector => selector === 'input[data-conf]' ? [toggle] : selector === '#seg-log-kind .seg-btn' ? [logTab]
    : selector === '#seg-app-mode .seg-btn' ? [bgTab] : [],
};
let reads = 0;
let testBgEnabled = false;
globalThis.ksu = {exec(command, options, callback) {
  if (command.endsWith("'status'")) {
    reads++;
    const enabled = reads === 1 || testBgEnabled;
    fresh.config.BG_RESTRICT = enabled ? 1 : 0;
    fresh.bg = {enabled, activeCount: testBgEnabled ? 0 : 1, listCount: 1};
    fresh.sim.gsmNetworkType = `status-${reads}`;
    window[callback](0, JSON.stringify(fresh), '');
  } else if (command.endsWith("'logs' 'sim'")) {
    const content = ['[restore-fail] SIM', 'bg-restore-fail', 'bg-restrict-fail', '[restore] done']
      .map(line => `[2026-12-30 12:34:56] ${line}`).join('\n');
    window[callback](0, JSON.stringify({ok:true, content}), '');
  } else if (command.endsWith("'bg-list'")) {
    window[callback](0, JSON.stringify({ok: true, apps: ['com.pending', 'com.success', 'com.saved', 'com.rejected']}), '');
  } else if (command.includes("'bg-toggle'")) {
    const name = command.match(/'com\.(\w+)'/)[1];
    const reply = name === 'saved' || name === 'rejected'
      ? {ok: false, configSaved: name === 'saved', error: '未能应用后台限制'}
      : {ok: true, applied: name === 'success'};
    window[callback](reply.ok ? 0 : 1, JSON.stringify(reply), '');
  } else {
    window[callback](1, process.env.RESTORE_ERROR, '');
  }
}};
await import('./module/webroot/app.js');
const flush = () => new Promise(resolve => setTimeout(resolve, 0));
await flush();
if (!toggle.checked) throw Error('initial configuration not rendered');
for (const id of ['bg', 'btn-restore-sim-ov', 'btn-restore-telemetry']) {
  const before = reads;
  if (id === 'bg') { toggle.checked = false; toggle.change(); }
  else await element(id).click();
  await flush();
  const toast = element('toast').textContent;
  if (toggle.checked || reads === before || element('ov-gsm-net').textContent !== `status-${reads}` ||
      !element('ov-bg-sub').textContent.includes('待恢复') || !toast.includes('已保存') || !toast.includes('恢复失败')) {
    throw Error(`${id}: stale UI or misleading message: ${toast}`);
  }
}
document.createDocumentFragment = () => ({appendChild(){}});
document.createElement = () => ({append(){}, classList:{add(c) { colors.push(c); }}});
logTab.click();
await flush();
if (colors.join() !== 'is-err,is-err,is-err,is-ok') throw Error(`wrong log colors: ${colors}`);

const appSwitches = new Map();
document.createElement = (tag) => ({classList: {add(){}, remove(){}}, append(){}, appendChild(){},
  setAttribute(key, value) { if (tag === 'input' && key === 'aria-label') appSwitches.set(value.split(' ')[1], this); },
  addEventListener(name, handler) { this[name] = handler; },
});
async function checkApp(name, message, checked) {
  const box = appSwitches.get(name);
  box.checked = true;
  await box.change();
  const toast = element('toast').textContent;
  if (!toast.includes(message) || appSwitches.get(name).checked !== checked) throw Error(`${name}: ${toast}`);
}
bgTab.click();
await flush();
await checkApp('pending', '仅保存', true);
if (!element('ov-bg-sub').textContent.includes('待恢复')) throw Error('saving selection hid pending restore');
testBgEnabled = true;
await element('btn-refresh').click();
await checkApp('saved', '但未能应用', true);
if (!element('ov-bg-sub').textContent.includes('0/1')) throw Error('saved failure counted as effective');
await checkApp('rejected', '操作失败', false);
await checkApp('success', '已限制', true);
if (!element('ov-bg-sub').textContent.includes('1/2')) throw Error('successful restriction not counted');
JS
[[ $failed == 0 ]] || exit 1
echo 'PASS: WebUI AppOps outcomes, backups, restore errors and UI refresh'
