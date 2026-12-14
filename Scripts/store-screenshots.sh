#!/bin/bash
# Снимки экранов для App Store на всех языках приложения.
#
# Запуск: make screenshots                — все 10 языков, 6,3″ (iPhone 17, 1206×2622): этот размер
#                                           App Store Connect требует, остальные он получает уменьшением
#         make screenshots SIZE=6.9       — 6,9″ (iPhone 17 Pro Max, 1320×2868), необязательный размер
#         make screenshots LANGS="ru en"
# Результат: build/screenshots/<размер>/<язык>/<номер-экран>.png (папка build/ не попадает в git).
#
# Приложение открывается в демо-режиме без плашек (`-UIScreenshots`, только отладочная сборка),
# UI-тест TripAtlasScreenshots проходит по экранам и сохраняет снимки. Для снимков создаётся
# отдельный симулятор «TripAtlas Screenshots …», остальные симуляторы не трогаются.
# Карте и границам городов нужен интернет.
set -euo pipefail
cd "$(dirname "$0")/.."

SIZE=${SIZE:-6.3}
case "$SIZE" in
    6.3) NAME="TripAtlas Screenshots iPhone 17"; TYPE="com.apple.CoreSimulator.SimDeviceType.iPhone-17" ;;
    6.9) NAME="TripAtlas Screenshots iPhone 17 Pro Max"; TYPE="com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max" ;;
    *) echo "SIZE: 6.3 или 6.9" >&2; exit 1 ;;
esac
OUT=build/screenshots/$SIZE
DERIVED=build/DerivedData-screenshots

if [ $# -gt 0 ]; then LANGS=("$@"); else LANGS=(ru en de fr es it pt-BR ja ko zh-Hans); fi

locale_for() {
    case "$1" in
        ru) echo ru_RU ;; en) echo en_US ;; de) echo de_DE ;; fr) echo fr_FR ;; es) echo es_ES ;;
        it) echo it_IT ;; pt-BR) echo pt_BR ;; ja) echo ja_JP ;; ko) echo ko_KR ;; zh-Hans) echo zh_CN ;;
        *) echo "Неизвестный язык: $1" >&2; exit 1 ;;
    esac
}

UDID=$(xcrun simctl list devices available -j | python3 -I -c '
import json, sys
name = sys.argv[1]
for devices in json.load(sys.stdin)["devices"].values():
    for d in devices:
        if d["name"] == name:
            print(d["udid"]); sys.exit()
' "$NAME")
if [ -z "$UDID" ]; then
    UDID=$(xcrun simctl create "$NAME" "$TYPE")
    echo "→ Создан симулятор $NAME ($UDID)"
fi
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl status_bar "$UDID" override --time "9:41" --dataNetwork wifi --wifiMode active --wifiBars 3 \
    --cellularMode active --cellularBars 4 --batteryState discharging --batteryLevel 100

echo "→ Сборка для UI-теста"
xcodebuild build-for-testing -project TripAtlas.xcodeproj -scheme TripAtlasScreenshots \
    -destination "id=$UDID" -derivedDataPath "$DERIVED" -quiet

mkdir -p "$OUT/results"
for LANG_CODE in "${LANGS[@]}"; do
    LOCALE=$(locale_for "$LANG_CODE")
    RESULT="$OUT/results/$LANG_CODE.xcresult"
    rm -rf "$RESULT" "$OUT/$LANG_CODE"
    mkdir -p "$OUT/$LANG_CODE"
    echo "→ $LANG_CODE"
    TEST_RUNNER_SCREENSHOT_LANG=$LANG_CODE TEST_RUNNER_SCREENSHOT_LOCALE=$LOCALE \
        xcodebuild test-without-building -project TripAtlas.xcodeproj -scheme TripAtlasScreenshots \
        -destination "id=$UDID" -derivedDataPath "$DERIVED" -resultBundlePath "$RESULT" -quiet
    xcrun xcresulttool export attachments --path "$RESULT" --output-path "$OUT/$LANG_CODE" >/dev/null
    # Имена файлов — по именам вложений («1-home» и т. д.).
    python3 -I - "$OUT/$LANG_CODE" <<'PY'
import json, os, sys
out = sys.argv[1]
for test in json.load(open(os.path.join(out, "manifest.json"))):
    for attachment in test.get("attachments", []):
        name = attachment["suggestedHumanReadableName"].split("_")[0]
        os.replace(os.path.join(out, attachment["exportedFileName"]), os.path.join(out, name + ".png"))
os.remove(os.path.join(out, "manifest.json"))
PY
    ls "$OUT/$LANG_CODE"
done
echo "→ Готово: $OUT"
