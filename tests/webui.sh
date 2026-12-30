#!/usr/bin/env bash
# 本地回归：运行实际配置读写和 WebUI，隔离 Android 命令及子脚本。
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
cleanup() {
    rm -f "$tmp"/{common,webui_api,service,telemetry,sim_5g_follow}.sh \
          "$tmp/state/config.conf" "$tmp/state/bg_restrict.list" "$tmp/state/appops_bg.state" "$tmp/state/logs/run.log"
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
pm() { return 0; }
cmd() {
    case "$1:$2" in
        appops:get) echo 'RUN_ANY_IN_BACKGROUND: allow' ;;
        appops:set) [ "$3" != com.example ] ;;
    esac
}
SH
echo com.other >> "$tmp/state/bg_restrict.list"
if out=$(api set-config BG_RESTRICT 1); then fail 'AppOps enable swallowed write failure'; fi
[[ $out == *'"ok":false'* && $out == *'"configSaved":true'* ]] || fail 'missing enable error'
grep -qx 'com.other=allow' "$tmp/state/appops_bg.state" || fail 'skipped next app'
echo 'com.example=allow' >> "$tmp/state/appops_bg.state"
if out=$(api set-config BG_RESTRICT 0); then fail 'AppOps disable swallowed write failure'; fi
[[ $out == *'"ok":false'* && $(<"$tmp/state/appops_bg.state") == 'com.example=allow' ]] || fail 'lost pending restore'
echo 'pm() { [ "$2" = android ]; }' >> "$tmp/common.sh"
out=$(api set-config BG_RESTRICT 1) || fail 'confirmed uninstalled package blocked enable'
grep -qx 'com.example' "$tmp/state/bg_restrict.list" || fail 'removed user selection'
echo 'pm() { return 1; }' >> "$tmp/common.sh"
if api set-config BG_RESTRICT 1 >/dev/null; then fail 'PM unavailable mistaken for missing package'; fi
mkdir "$conf.tmp"
if out=$(api set-config BG_RESTRICT 1 2>/dev/null); then fail 'config write failed silently'; fi
[[ $out == *'"ok":false'* && $out != *'"configSaved":true'* ]] || fail 'configuration not actually saved'

# 驱动真实事件绑定，验证失败时不把已经保存的配置反转；同时检查恢复按钮。
node --input-type=module <<'JS' || failed=1
const fresh = JSON.parse(process.env.STATUS);
const elements = {};
const element = (id) => elements[id] ??= {
  dataset: {}, classList: {add(){}, remove(){}, toggle(){}}, appendChild(){},
  addEventListener(name, handler) { this[name] = handler; },
  showModal() { this.returnValue = 'confirm'; this.close(); },
};
const toggle = element('bg');
const logTab = element('log-tab');
logTab.dataset.log = 'sim';
const colors = [];
toggle.dataset.conf = 'BG_RESTRICT';
globalThis.window = globalThis;
globalThis.HTMLDialogElement = {prototype: {closedBy: ''}};
globalThis.document = {
  documentElement: element('root'), getElementById: element, createElement: element,
  querySelectorAll: selector => selector === 'input[data-conf]' ? [toggle] : selector === '#seg-log-kind .seg-btn' ? [logTab] : [],
};
let reads = 0;
globalThis.ksu = {exec(command, options, callback) {
  if (command.endsWith("'status'")) {
    reads++;
    fresh.config.BG_RESTRICT = reads === 1 ? 1 : 0;
    fresh.bg = {enabled: reads === 1, activeCount: 1, listCount: 1};
    fresh.sim.gsmNetworkType = `status-${reads}`;
    window[callback](0, JSON.stringify(fresh), '');
  } else if (command.endsWith("'logs' 'sim'")) {
    const content = ['[restore-fail] SIM', 'bg-restore-fail', 'bg-restrict-fail', '[restore] done']
      .map(line => `[2026-12-30 12:34:56] ${line}`).join('\n');
    window[callback](0, JSON.stringify({ok:true, content}), '');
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
JS
[[ $failed == 0 ]] || exit 1
echo 'PASS: WebUI restore errors, saved config, inline status and UI refresh'
