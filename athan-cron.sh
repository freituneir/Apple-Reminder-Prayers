#!/bin/bash
# athan-cron.sh — Monthly cron wrapper for athan.sh
# Runs on the 1st of each month, schedules prayer reminders for the entire month.
#
# Setup:
#   1. Edit the CONFIGURATION section below with your settings
#   2. Make executable: chmod +x athan-cron.sh
#   3. Install crontab: crontab -e
#      Add: 0 9 1 * * /path/to/athan-cron.sh
#
set -euo pipefail

# ─── CONFIGURATION (edit these) ─────────────────────────────────
# Required: your coordinates (find at https://www.latlong.net)
MY_LAT=""
MY_LNG=""

# Optional: customize these or leave defaults
MY_LIST="Prayers"
MY_FAJR_OFFSET=""           # Empty = actual Fajr. Set to minutes (e.g. "30") for Sunrise - N
MY_METHOD=""                # Empty = ISNA (default). See athan.sh --help for options
MY_SCHOOL=""                # Empty = Shafi'i (default). 1 = Hanafi
MY_LOCATION_NAME=""         # Empty = auto "(lat, lng)". Set for display (e.g. "New York, NY")
# ─────────────────────────────────────────────────────────────────

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
LOG_FILE="$SCRIPT_DIR/athan-cron.log"

# Ensure PATH includes common locations (cron has minimal PATH)
export PATH="/usr/local/bin:/usr/bin:/bin:/opt/homebrew/bin:$PATH"

# Compute first and last day of the current month
FIRST_DAY=$(date "+%Y-%m-01")
LAST_DAY=$(date -v1d -v+1m -v-1d "+%Y-%m-%d")

echo "=== athan-cron: $(date) ===" >> "$LOG_FILE"
echo "Scheduling: $FIRST_DAY to $LAST_DAY" >> "$LOG_FILE"

# Build command with configured options
CMD=("$SCRIPT_DIR/athan.sh" --schedule --from "$FIRST_DAY" --to "$LAST_DAY")
[[ -n "$MY_LAT" ]] && CMD+=(--lat "$MY_LAT")
[[ -n "$MY_LNG" ]] && CMD+=(--lng "$MY_LNG")
[[ -n "$MY_LIST" ]] && CMD+=(--list "$MY_LIST")
[[ -n "$MY_FAJR_OFFSET" ]] && CMD+=(--fajr-before-sunrise "$MY_FAJR_OFFSET")
[[ -n "$MY_METHOD" ]] && CMD+=(--method "$MY_METHOD")
[[ -n "$MY_SCHOOL" ]] && CMD+=(--school "$MY_SCHOOL")
[[ -n "$MY_LOCATION_NAME" ]] && CMD+=(--location-name "$MY_LOCATION_NAME")

"${CMD[@]}" >> "$LOG_FILE" 2>&1

echo "=== done ===" >> "$LOG_FILE"
echo "" >> "$LOG_FILE"
