#!/bin/sh
# Copy Parcel's data between an iOS Simulator and a private folder outside this repository.
#
#   mobile/Tools/sim-data.sh save          simulator → ~/Documents/Parcel-private/state.json
#   mobile/Tools/sim-data.sh load          ~/Documents/Parcel-private/state.json → simulator
#   mobile/Tools/sim-data.sh load FILE     any Parcel backup (设置 › 导出备份) → simulator
#
# The simulator is the booted one; with several booted, set PARCEL_SIM to its name or UDID.
# `load` quits the app first and keeps the simulator's old data next to it as before-load-<time>.json.
# Never put the private folder inside the repository: it holds real tasks and records.
set -eu

BUNDLE=com.pilecarrot.parcel.mobile
DEVICE=${PARCEL_SIM:-booted}
PRIVATE=${PARCEL_PRIVATE:-"$HOME/Documents/Parcel-private"}
ACTION=${1:-}

container=$(xcrun simctl get_app_container "$DEVICE" "$BUNDLE" data 2>/dev/null) || {
    echo "找不到模拟器里的 Parcel。先在模拟器上装一次 App；同时开着几台模拟器时，设置 PARCEL_SIM。" >&2
    exit 1
}
state="$container/Library/Application Support/ParcelMobile/state.json"

case "$ACTION" in
save)
    [ -f "$state" ] || { echo "模拟器里还没有数据。" >&2; exit 1; }
    mkdir -p "$PRIVATE"
    target="$PRIVATE/state.json"
    [ -f "$target" ] && cp "$target" "$PRIVATE/state-$(date +%Y%m%d-%H%M%S).json"
    cp "$state" "$target"
    echo "已保存到 $target"
    ;;
load)
    source=${2:-"$PRIVATE/state.json"}
    [ -f "$source" ] || { echo "找不到 $source" >&2; exit 1; }
    xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
    mkdir -p "$(dirname "$state")"
    [ -f "$state" ] && cp "$state" "$(dirname "$state")/before-load-$(date +%Y%m%d-%H%M%S).json"
    cp "$source" "$state"
    echo "已载入 $source。重新打开 App 就能看到。"
    ;;
*)
    sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
    exit 1
    ;;
esac
