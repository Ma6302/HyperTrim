#!/system/bin/sh
SKIPUNZIP=0

STATEDIR="/data/adb/hyper_trim_state"
LEGACY_DIR="/data/adb/modules/pudding_doze_trim"
CONF="$STATEDIR/config.conf"
SEEN_FILE="$STATEDIR/doze_seen.list"

ensure_key() {
    _file="$1"
    _key="$2"
    _def="$3"
    if ! grep -qE "^[[:space:]]*${_key}=" "$_file" 2>/dev/null; then
        awk -v k="$_key" -v v="$_def" '
            BEGIN { inserted=0 }
            !inserted && /^[[:space:]]*#/ { print; next }
            !inserted && /^[[:space:]]*[A-Z0-9_]+=/ { print; next }
            !inserted { print k "=" v; inserted=1 }
            { print }
            END { if (!inserted) print k "=" v }
        ' "$_file" > "$_file.tmp" && mv -f "$_file.tmp" "$_file"
    fi
}

ui_print "- Installing HyperTrim..."

# 1. Check BusyBox availability
BB=""
for _cand in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox; do
    [ -x "$_cand" ] && { BB="$_cand"; break; }
done
if [ -z "$BB" ]; then
    BB="$(command -v busybox 2>/dev/null || true)"
fi
if [ -n "$BB" ]; then
    ui_print "- BusyBox detected: $BB"
else
    ui_print "! Warning: BusyBox not found; event watcher requires busybox inotifyd"
fi

# 2. Prepare external persistent state directory (survives module re-flash/update)
mkdir -p "$STATEDIR"
chmod 755 "$STATEDIR"

if [ -f "$CONF" ]; then
    ui_print "- Preserving existing config in $STATEDIR"
    # Migrate v2.1.0 coupled RESTRICT_TRIMMED_BG -> independent BG_RESTRICT + bg_restrict.list
    if grep -qE '^[[:space:]]*RESTRICT_TRIMMED_BG=' "$CONF" 2>/dev/null; then
        _old_bg="$(grep -E '^[[:space:]]*RESTRICT_TRIMMED_BG=' "$CONF" 2>/dev/null | tail -n 1 | cut -d= -f2- | tr -d ' \t\r\n')"
        if [ "$_old_bg" = "1" ] && [ -f "$STATEDIR/appops_bg.state" ] && [ ! -f "$STATEDIR/bg_restrict.list" ]; then
            awk -F= '$1 != "" {print $1}' "$STATEDIR/appops_bg.state" 2>/dev/null | sort -u > "$STATEDIR/bg_restrict.list"
            ui_print "  * Migrated active AppOps restrictions into bg_restrict.list"
        fi
        grep -vE '^[[:space:]]*RESTRICT_TRIMMED_BG=' "$CONF" > "$CONF.tmp" && mv -f "$CONF.tmp" "$CONF"
    fi
    ensure_key "$CONF" "DOZE_TRIM" "1"
    ensure_key "$CONF" "DOZE_WATCH" "1"
    ensure_key "$CONF" "BG_RESTRICT" "1"
    ensure_key "$CONF" "AUTO_5G_FOLLOW_DATA" "1"
    ensure_key "$CONF" "DISABLE_SMART_DUAL_SIM" "1"
    ensure_key "$CONF" "IDLE_4G_MODE" "off"
    ensure_key "$CONF" "SIM_DEBOUNCE_SEC" "3"
    ensure_key "$CONF" "WIFI_4G_DEBOUNCE_SEC" "10"
    ensure_key "$CONF" "STOP_PERFETTO" "1"
    ensure_key "$CONF" "STOP_MISIGHT" "1"
    ensure_key "$CONF" "DISABLE_WIFI_SCAN" "0"
    ensure_key "$CONF" "DISABLE_BLE_SCAN" "0"
    ensure_key "$CONF" "ENABLE_MGLRU" "0"
    ensure_key "$CONF" "MGLRU_MIN_TTL_MS" "1000"
elif [ -d "$LEGACY_DIR" ] && [ -f "$LEGACY_DIR/config.conf" ]; then
    ui_print "- Migrating legacy pudding_doze_trim configuration & backups..."
    tr -d '\r' < "$LEGACY_DIR/config.conf" > "$CONF"
    ensure_key "$CONF" "DOZE_TRIM" "1"
    ensure_key "$CONF" "DOZE_WATCH" "1"
    ensure_key "$CONF" "BG_RESTRICT" "1"
    ensure_key "$CONF" "AUTO_5G_FOLLOW_DATA" "1"
    ensure_key "$CONF" "DISABLE_SMART_DUAL_SIM" "1"
    ensure_key "$CONF" "IDLE_4G_MODE" "off"
    ensure_key "$CONF" "SIM_DEBOUNCE_SEC" "3"
    ensure_key "$CONF" "WIFI_4G_DEBOUNCE_SEC" "10"
    ensure_key "$CONF" "STOP_PERFETTO" "1"
    ensure_key "$CONF" "STOP_MISIGHT" "1"
    ensure_key "$CONF" "DISABLE_WIFI_SCAN" "0"
    ensure_key "$CONF" "DISABLE_BLE_SCAN" "0"
    ensure_key "$CONF" "ENABLE_MGLRU" "0"
    ensure_key "$CONF" "MGLRU_MIN_TTL_MS" "1000"

    if [ -f "$LEGACY_DIR/sim_masks.state" ] && [ ! -f "$STATEDIR/sim_masks.state" ]; then
        tr -d '\r' < "$LEGACY_DIR/sim_masks.state" > "$STATEDIR/sim_masks.state"
        ui_print "  * Migrated sim_masks.state"
    fi
    if [ -f "$LEGACY_DIR/smart_dual_sim.state" ] && [ ! -f "$STATEDIR/smart_dual_sim.state" ]; then
        tr -d '\r' < "$LEGACY_DIR/smart_dual_sim.state" > "$STATEDIR/smart_dual_sim.state"
        ui_print "  * Migrated smart_dual_sim.state"
    fi

    # Stop legacy watcher and disable legacy module to prevent duplicate daemons
    pkill -f "pudding_doze_trim/on_settings.sh" 2>/dev/null || true
    touch "$LEGACY_DIR/disable" 2>/dev/null || true
    ui_print "  * Disabled legacy pudding_doze_trim (you can remove it after verifying HyperTrim)"
else
    ui_print "- Fresh install: initializing default config (zero pre-trimmed apps)"
    cp -f "$MODPATH/config.conf" "$CONF"
fi

# 3. Initial scan of user-level Doze whitelist so WebUI shows all candidates immediately
if command -v dumpsys >/dev/null 2>&1; then
    wl_pkgs="$(dumpsys deviceidle whitelist 2>/dev/null | awk -F, '$1=="user" && $2!="" {print $2}')"
    if [ -n "$wl_pkgs" ]; then
        {
            [ -f "$SEEN_FILE" ] && cat "$SEEN_FILE"
            printf '%s\n' "$wl_pkgs"
        } | tr -d '\r' | sed '/^[[:space:]]*$/d' | sort -u > "$SEEN_FILE.tmp" && mv -f "$SEEN_FILE.tmp" "$SEEN_FILE"
        cnt="$(wc -l < "$SEEN_FILE" 2>/dev/null | tr -d ' \t\r\n')"
        ui_print "- Scanned Doze user whitelist: ${cnt:-0} packages"
    fi
fi

# 4. Mark pending reboot status in module.prop until service.sh initializes on boot
if [ -f "$MODPATH/module.prop" ]; then
    _pending_desc="[待重启生效] HyperOS/Android 零轮询精简套件，重启后自动同步运行状态并可在 WebUI 中配置。"
    if {
        while IFS= read -r _line || [ -n "$_line" ]; do
            case "$_line" in
                description=*) printf 'description=%s\n' "$_pending_desc" ;;
                *) printf '%s\n' "$_line" ;;
            esac
        done < "$MODPATH/module.prop"
    } > "$MODPATH/.module.prop.tmp" 2>/dev/null; then
        mv -f "$MODPATH/.module.prop.tmp" "$MODPATH/module.prop" 2>/dev/null || rm -f "$MODPATH/.module.prop.tmp"
    fi
fi

# 5. Set strict Unix permissions
set_perm_recursive "$MODPATH" 0 0 0755 0644
for _sh in "$MODPATH"/*.sh; do
    [ -f "$_sh" ] && chmod 0755 "$_sh"
done
chmod 0644 "$CONF" "$SEEN_FILE" 2>/dev/null || true

ui_print "- HyperTrim installed! Open WebUI in KernelSU/SukiSU after reboot."
