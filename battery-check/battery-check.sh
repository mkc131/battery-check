#!/bin/bash
WARNING_LEVEL=30
CRITICAL_LEVEL=26
DEBUG_LOG="/tmp/battery-debug.log"
DEBUG="${BATTERY_DEBUG:-0}"
LOCKFILE="/tmp/battery-check.lock"

export XDG_RUNTIME_DIR="/run/user/$(id -u)"
export DBUS_SESSION_BUS_ADDRESS="unix:path=${XDG_RUNTIME_DIR}/bus"

# Prevent duplicate instances (e.g. autostart + manual launch both running)
if [ -f "$LOCKFILE" ] && kill -0 "$(cat "$LOCKFILE" 2>/dev/null)" 2>/dev/null; then
    exit 0
fi
echo $$ > "$LOCKFILE"
trap 'rm -f "$LOCKFILE"' EXIT

log() {
    [ "$DEBUG" = "1" ] || return 0
    # Rotate log if it grows past ~1MB
    if [ -f "$DEBUG_LOG" ]; then
        size=$(stat -c%s "$DEBUG_LOG" 2>/dev/null || echo 0)
        [ "$size" -gt 1000000 ] && > "$DEBUG_LOG"
    fi
    echo "$(date '+%H:%M:%S') $1" >> "$DEBUG_LOG"
}

warned=0
log "=== script started (pid $$) ==="

while true; do
    BAT_PATH=$(upower -e | grep BAT | head -n1)
    if [ -n "$BAT_PATH" ]; then
        PERCENT=$(upower -i "$BAT_PATH" | grep -E "^\s*percentage" | awk '{print $2}' | tr -d '%' | cut -d. -f1)
        STATE=$(upower -i "$BAT_PATH" | grep -E "^\s*state" | awk '{print $2}')

        if [ -z "$PERCENT" ] || [ -z "$STATE" ]; then
            log "WARN: empty PERCENT or STATE (percent='$PERCENT' state='$STATE'), skipping cycle"
            sleep 30
            continue
        fi

        log "poll: percent=$PERCENT state=$STATE warned=$warned"

        if [ "$STATE" = "discharging" ]; then
            if [ "$PERCENT" -le "$CRITICAL_LEVEL" ]; then
                log "CRITICAL branch entered at ${PERCENT}%"

                # 1. Fire critical warning and capture its ID
                NOTIF_OUTPUT=$(gdbus call --session \
                    --dest org.freedesktop.Notifications \
                    --object-path /org/freedesktop/Notifications \
                    --method org.freedesktop.Notifications.Notify \
                    "BatteryScript" 0 "" \
                    "Battery Critical!" \
                    "Level is at ${PERCENT}%. Plug in your charger immediately!" \
                    "[]" '{"urgency": <byte 2>}' 0)

                log "gdbus Notify raw output: $NOTIF_OUTPUT"

                NOTIF_ID=$(echo "$NOTIF_OUTPUT" | sed -E 's/.*uint32 ([0-9]+).*/\1/')
                [ -z "$NOTIF_ID" ] && NOTIF_ID=0
                log "parsed NOTIF_ID=$NOTIF_ID"

                # 2. Watch for the charger (approx 100s grace period)
                plugged_in=0
                for i in {1..333}; do
                    sleep 0.3
                    CURRENT_STATE=$(upower -i "$BAT_PATH" | grep -E "^\s*state" | awk '{print $2}')
                    if [ $((i % 10)) -eq 0 ]; then
                        log "  waiting iter=$i current_state=$CURRENT_STATE"
                    fi
                    if [ "$CURRENT_STATE" = "charging" ] || [ "$CURRENT_STATE" = "fully-charged" ] || [ "$CURRENT_STATE" = "pending-charge" ]; then
                        plugged_in=1
                        log "  charger detected at iter=$i state=$CURRENT_STATE"
                        break
                    fi
                done

                # 3. The instant the charger is connected:
                if [ "$plugged_in" -eq 1 ]; then
                    log "plugged_in branch: closing notif id=$NOTIF_ID"
                    if [ "$NOTIF_ID" -ne 0 ]; then
                        CLOSE_OUT=$(gdbus call --session \
                            --dest org.freedesktop.Notifications \
                            --object-path /org/freedesktop/Notifications \
                            --method org.freedesktop.Notifications.CloseNotification \
                            "uint32 ${NOTIF_ID}" 2>&1)
                        log "CloseNotification output: $CLOSE_OUT"
                    fi

                    sleep 1.5

                    log "firing Power Restored notify-send"
                    RESTORED_OUTPUT=$(gdbus call --session \
                        --dest org.freedesktop.Notifications \
                        --object-path /org/freedesktop/Notifications \
                        --method org.freedesktop.Notifications.Notify \
                        "BatteryScript" 0 "" \
                        "Power Restored" \
                        "Thanks for charging! Crisis averted." \
                        "[]" '{"urgency": <byte 2>}' 0)
                    log "Power Restored gdbus output: $RESTORED_OUTPUT"

                    RESTORED_ID=$(echo "$RESTORED_OUTPUT" | sed -E 's/.*uint32 ([0-9]+).*/\1/')
                    [ -z "$RESTORED_ID" ] && RESTORED_ID=0

                    # Auto-dismiss after 3s since notify-send -t is ignored for critical urgency
                    (
                        sleep 3
                        if [ "$RESTORED_ID" -ne 0 ]; then
                            gdbus call --session \
                                --dest org.freedesktop.Notifications \
                                --object-path /org/freedesktop/Notifications \
                                --method org.freedesktop.Notifications.CloseNotification \
                                "uint32 ${RESTORED_ID}" >/dev/null 2>&1
                        fi
                    ) &
                    disown

                    warned=0
                    # NOTE: only break the charger-wait loop, not the outer monitor loop —
                    # we want this script to keep watching for future critical events too
                else
                    log "timeout: charger never detected, checking final state before suspend"
                    FINAL_STATE=$(upower -i "$BAT_PATH" | grep -E "^\s*state" | awk '{print $2}')
                    log "final_state=$FINAL_STATE"
                    if [ "$FINAL_STATE" = "discharging" ]; then
                        log "closing critical notif id=$NOTIF_ID before suspend warning"
                        if [ "$NOTIF_ID" -ne 0 ]; then
                            CLOSE_OUT=$(gdbus call --session \
                                --dest org.freedesktop.Notifications \
                                --object-path /org/freedesktop/Notifications \
                                --method org.freedesktop.Notifications.CloseNotification \
                                "uint32 ${NOTIF_ID}" 2>&1)
                            log "CloseNotification output: $CLOSE_OUT"
                        fi

                        sleep 1.5

                        log "firing Going to Sleep notify"
                        gdbus call --session \
                            --dest org.freedesktop.Notifications \
                            --object-path /org/freedesktop/Notifications \
                            --method org.freedesktop.Notifications.Notify \
                            "BatteryScript" 0 "" \
                            "Going to Sleep" \
                            "No charger found — putting the laptop to sleep. Go find your charger!" \
                            "[]" '{"urgency": <byte 2>}' 0 >/dev/null 2>&1

                        # Give the popup a moment to actually render before suspend fires
                        sleep 2

                        log "SUSPENDING now"
                        systemctl suspend
                        log "resumed from suspend, continuing monitor loop"
                    fi
                fi

            elif [ "$PERCENT" -le "$WARNING_LEVEL" ] && [ "$warned" -eq 0 ]; then
                log "warning branch at ${PERCENT}%"
                notify-send -u normal -a "BatteryScript" "Battery Low" "Level is at ${PERCENT}%. Consider plugging in soon."
                warned=1
            elif [ "$PERCENT" -gt "$WARNING_LEVEL" ]; then
                warned=0
            fi
        fi
    else
        log "WARN: no BAT_PATH found from upower -e"
    fi
    sleep 30
done
