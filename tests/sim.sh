#!/usr/bin/env bash
# Local fixtures only. Never source the uninstall entry point or run Android commands.
set -u
cd "$(dirname "$0")/../module" || exit 1
MODDIR=$PWD
STATEDIR=$(mktemp -d) || exit 1
STATE=$STATEDIR/sim_masks.state
SMART_STATE=$STATEDIR/smart_dual_sim.state
LAST_STATE=$STATEDIR/last
DIRTY=$STATEDIR/dirty
NR_BIT=524288
trap 'rm -f "$STATE" "$STATE.tmp" "$SMART_STATE" "$LAST_STATE" "$DIRTY" "$STATEDIR/request"; rmdir "$STATEDIR"' EXIT
ensure_dirs() { :; }
log_msg() { :; }
sleep() { delays+="${1},"; }
fixture() {
    echo "SubscriptionInfoInternal: id=$1 simSlotIndex=$2 areUiccApplicationsEnabled=1 allowedNetworkTypesForReasons=user=$3"
}
dumpsys() {
    [[ $1 == isub ]] || return 1
    if [[ $behavior == delayed && $writes == 1 && -z $delays ]]; then fixture 1 0 4096; return; fi
    if [[ $behavior == empty && $writes == 1 && -z $delays ]]; then return 0; fi
    [[ -z $first ]] || fixture 1 0 "$first"
    [[ -z $second ]] || fixture 2 1 "$second"
}
cmd() {
    [[ $1 != settings ]] || return 1
    [[ $1 == phone && $2 == set-allowed-network-types-for-users && $3 == -s ]] || return 1
    echo "$4:$((2#$5))" >> "$STATEDIR/request"
    writes=$((writes+1))
    [[ $behavior != reject ]] || return 1
    [[ $behavior != stale ]] || return 0
    if [[ $4 == 0 ]]; then first=$((2#$5)); else second=$((2#$5)); fi
}
failures=0
check() {
    if [[ $2 == "$3" ]]; then echo "ok: $1"; else
        echo "FAIL: $1: got '$2', expected '$3'"; failures=$((failures+1))
    fi
}
remaining() { if [[ -f $STATE ]]; then cat "$STATE"; fi; }
source <(sed -n '/^log_msg() {/,/^case "\$1" in/{ /^case "\$1" in/!p; }' sim_5g_follow.sh)
if [[ -f sim_restore.sh ]]; then source ./sim_restore.sh; fi
log_msg() { logs+="$*"; }
save_orig_mask 1 4096
save_orig_mask 1 528384
check 'first mask kept exactly' "$(remaining)" '1=4096'
printf '2=528384' > "$STATE"
save_orig_mask 1 4096
check 'append after missing final newline' "$(remaining)" $'2=528384\n1=4096'
get_conf() { echo "$2"; }
get_raw_state() { echo '1:0:1:0'; }
get_active_data_sub() { echo 1; }
first=4096 second='' behavior=ok writes=0
: > "$STATEDIR/request"
printf '1=\n' > "$STATE"
apply_sync manual 0
check 'invalid existing backup prevents automatic change' "$?:$(<"$STATEDIR/request"):$(remaining)" '1::1='
rm -f "$STATE"
: > "$STATEDIR/request"
first=4096 writes=0
apply_sync manual 0
check 'active SIM may enable NR without polluting backup' "$?:$(<"$STATEDIR/request"):$(remaining)" '0:0:528384:1=4096'
# Git Bash 会在命令替换时自动剥掉 CRLF；保留末尾单独的 CR 覆盖 Android 读取结果。
printf '1=528384\r' > "$STATE"
first=528384
restore_sims_once
check 'trailing CR survives Android command substitution' "$?:$(remaining)" '0:'

for mode in manual uninstall; do
    if [[ $mode == manual ]]; then
        restore() { restore_all; }
    else
        # Build the actual detached script; only load its function declarations.
        unset -f restore_sims_once read_active_sims dec_to_bin
        source <(sed -n '/^RESTORE_BODY=/,/^)/p' uninstall.sh)
        source <(printf '%s\n' "$RESTORE_BODY" | sed '/^if \[ "$(getprop sys.boot_completed/,$d' | sed '/^STATEDIR=/d')
        restore() { restore_sims_once; }
    fi
    first=4096 second='' behavior=ok writes=0
    rm -f "$STATE"
    restore; check "$mode no backup" "$?:$writes" '0:0'
    delays='' logs='' behavior=delayed
    printf '1=528384\n' > "$STATE"
    restore; check "$mode delayed readback without second write" "$?:$writes:$delays:$(remaining)" '0:1:1,:'
    first=4096 second=4096 writes=0 delays='' behavior=empty
    printf '1=528384\n2=528384\n' > "$STATE"
    restore; check "$mode temporary empty result does not block second SIM" "$?:$writes:$second:$(remaining)" '0:2:528384:'
    first=4096 second='' writes=0 delays='' behavior=ok
    printf '1=528384\r\n\r' > "$STATE"
    restore; check "$mode blank CRLF record, no sleep on success" "$?:$delays:$(remaining)" '0::'
    [[ ! -e $STATE ]] || check "$mode blank record file removed" present absent
    first=528384
    printf '1=4096\n2=528384\n' > "$STATE"
    restore; check "$mode missing second SIM" "$?:$first:$(remaining)" '1:4096:2=528384'
    second=4096 writes=0
    restore; check "$mode retry only pending SIM" "$?:$writes:$second:$(remaining)" '0:1:528384:'
    first=4096 second='' writes=0
    printf '1=4096\n' > "$STATE"
    restore; check "$mode already restored" "$?:$writes:$(remaining)" '0:0:'
    for behavior in reject stale; do
        first=4096 delays='' logs=''
        printf '1=528384\n' > "$STATE"
        restore; check "$mode $behavior" "$?:$(remaining)" '1:1=528384'
        if [[ $behavior == stale ]]; then check "$mode bounded delay" "$delays" '1,'; fi
        if [[ $mode == manual && $logs != *'sub=1'*'slot=0'*'target=528384'* ]]; then check 'failure details' "$logs" 'sub/slot/target'; fi
    done
    first='' second='' writes=0
    restore; check "$mode not ready" "$?:$writes:$(remaining)" '1:0:1=528384'
    first=4096 behavior=ok writes=0
    printf '1=invalid\n' > "$STATE"
    restore; check "$mode invalid backup" "$?:$writes:$(remaining)" '1:0:1=invalid'
    printf '1=528384\r\n' > "$STATE"
    restore; check "$mode CRLF backup" "$?:$first:$(remaining)" '0:528384:'
    if [[ $mode == manual ]]; then
        printf '1=4096\n' > "$STATE"
        printf 'smart_dual_sim=1\n' > "$SMART_STATE"
        restore; check 'smart restore failure propagates' "$?" 1
    fi
done
: > "$STATE"
# 只运行卸载末尾的 SIM 分支，绝不调用系统清理或实际等待。
delays=''
source <(printf '%s\n' "$RESTORE_BODY" | sed -n '/^restore_smart$/,/^cleanup_state_dir$/{ /^restore_smart$/d; /^cleanup_state_dir$/d; p; }')
[[ ! -e $STATE ]] || check 'uninstall removes empty state' present absent
check 'uninstall skips waiting for empty file' "$delays" ''
exit "$failures"
