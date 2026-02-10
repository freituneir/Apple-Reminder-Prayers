#!/bin/bash
set -euo pipefail

# ─── Default Configuration ───────────────────────────────────────
# All of these can be overridden via CLI flags.
LAT=""
LNG=""
METHOD="2"                  # ISNA
SCHOOL="0"                  # 0=Shafi'i, 1=Hanafi
TIMEZONE=""                  # Empty = auto-detect from coordinates. Override with --timezone
FAJR_SUNRISE_OFFSET=""      # Empty = use actual Fajr from API. Set to minutes (e.g. 30) for Sunrise - N
DEFAULT_DAYS=30
REMINDER_LIST="Prayers"
LOCATION_NAME=""
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
URGENT_REMINDER="$SCRIPT_DIR/urgent-reminder"
# ─────────────────────────────────────────────────────────────────

# Method names for display
method_name() {
    case "$1" in
        0) echo "Shia Ithna-Ansari" ;;
        1) echo "University of Islamic Sciences, Karachi" ;;
        2) echo "ISNA" ;;
        3) echo "Muslim World League" ;;
        4) echo "Umm Al-Qura, Makkah" ;;
        5) echo "Egyptian General Authority" ;;
        7) echo "Institute of Geophysics, Tehran" ;;
        8) echo "Gulf Region" ;;
        9) echo "Kuwait" ;;
        10) echo "Qatar" ;;
        11) echo "Majlis Ugama Islam Singapura" ;;
        12) echo "Union Organization Islamic de France" ;;
        13) echo "Diyanet, Turkey" ;;
        99) echo "Custom" ;;
        *) echo "Method $1" ;;
    esac
}

school_name() {
    case "$1" in
        0) echo "Shafi'i" ;;
        1) echo "Hanafi" ;;
        *) echo "School $1" ;;
    esac
}

usage() {
    cat <<EOF
athan.sh — Prayer time fetcher and urgent reminder scheduler

USAGE:
  ./athan.sh [DATE] [OPTIONS]                    Show prayer times
  ./athan.sh --schedule [OPTIONS]                Create urgent reminders

DISPLAY MODE:
  ./athan.sh                                     Today's prayer times
  ./athan.sh 2026-02-15                          Specific date
  ./athan.sh --fajr-before-sunrise 30            Fajr = Sunrise - 30 min

SCHEDULE MODE:
  ./athan.sh --schedule --days 7                 Next 7 days
  ./athan.sh --schedule --from 2026-02-01 --to 2026-02-28
  ./athan.sh --schedule --days 7 --dry-run       Preview without creating

OPTIONS:
  --schedule                  Create urgent reminders
  --days N                    Number of days to schedule (default: $DEFAULT_DAYS)
  --from DATE                 Start date (YYYY-MM-DD), use with --to
  --to DATE                   End date (YYYY-MM-DD), use with --from
  --dry-run                   Preview without creating reminders
  --list NAME                 Reminder list (default: $REMINDER_LIST)
  --lat N                     Latitude (required)
  --lng N                     Longitude (required)
  --method N                  Calculation method ID (default: $METHOD = $(method_name "$METHOD"))
  --school N                  Juristic school: 0=Shafi'i, 1=Hanafi (default: $SCHOOL)
  --fajr-before-sunrise N     Use Sunrise - N min instead of actual Fajr time
  --location-name NAME        Human-readable location name for display

CALCULATION METHODS:
  0  Shia Ithna-Ansari          7  Inst. of Geophysics, Tehran
  1  Univ. of Islamic Sci.      8  Gulf Region
  2  ISNA (default)             9  Kuwait
  3  Muslim World League       10  Qatar
  4  Umm Al-Qura, Makkah      11  Singapore
  5  Egyptian General Auth.    12  France
  13  Diyanet, Turkey          99  Custom

EXAMPLES:
  ./athan.sh                                     # Today, ISNA, Shafi'i, actual Fajr
  ./athan.sh --fajr-before-sunrise 30            # Fajr = 30 min before sunrise
  ./athan.sh --method 3 --school 1               # MWL + Hanafi
  ./athan.sh --lat 40.7128 --lng -74.0060        # Manhattan
  ./athan.sh --schedule --days 7                 # Schedule 7 days to Prayers list
  ./athan.sh --schedule --from 2026-03-01 --to 2026-03-31 --list Work
EOF
}

# ─── API Fetch ───────────────────────────────────────────────────

fetch_times() {
    local date_dmy="$1"  # DD-MM-YYYY format for AlAdhan API
    local url="https://api.aladhan.com/v1/timings/${date_dmy}?latitude=${LAT}&longitude=${LNG}&method=${METHOD}&school=${SCHOOL}"
    if [[ -n "$TIMEZONE" ]]; then
        url="${url}&timezonestring=${TIMEZONE}"
    fi

    local response
    response=$(curl -sf "$url" 2>/dev/null) || {
        echo "Error: Failed to fetch prayer times from AlAdhan API" >&2
        return 1
    }

    # Returns 6 lines: Fajr, Sunrise, Dhuhr, Asr, Maghrib, Isha
    python3 -c "
import json, sys
data = json.loads(sys.stdin.read())
timings = data['data']['timings']
print(timings['Fajr'])
print(timings['Sunrise'])
print(timings['Dhuhr'])
print(timings['Asr'])
print(timings['Maghrib'])
print(timings['Isha'])
" <<< "$response"
}

# ─── Time Helpers ────────────────────────────────────────────────

offset_time() {
    local time_str="$1"
    local offset_min="$2"
    local hour="${time_str%%:*}"
    local min="${time_str##*:}"
    hour=$((10#$hour))
    min=$((10#$min))

    local total_min=$(( hour * 60 + min + offset_min ))
    if (( total_min < 0 )); then
        total_min=$(( total_min + 1440 ))
    fi
    printf "%02d:%02d" $(( total_min / 60 )) $(( total_min % 60 ))
}

to_12h() {
    local time_str="$1"
    local hour="${time_str%%:*}"
    local min="${time_str##*:}"
    hour=$((10#$hour))

    local ampm="AM"
    local display_hour=$hour
    if (( hour == 0 )); then
        display_hour=12
    elif (( hour == 12 )); then
        ampm="PM"
    elif (( hour > 12 )); then
        display_hour=$(( hour - 12 ))
        ampm="PM"
    fi
    printf "%02d:%s %s" "$display_hour" "$min" "$ampm"
}

to_api_date() {
    local ymd="$1"
    local year="${ymd%%-*}"
    local rest="${ymd#*-}"
    local month="${rest%%-*}"
    local day="${rest##*-}"
    echo "${day}-${month}-${year}"
}

to_readable_date() {
    date -j -f "%Y-%m-%d" "$1" "+%b %-d, %Y" 2>/dev/null || echo "$1"
}

# Resolve Fajr time based on mode
resolve_fajr() {
    local api_fajr="$1"
    local sunrise="$2"

    if [[ -n "$FAJR_SUNRISE_OFFSET" ]]; then
        offset_time "$sunrise" "-${FAJR_SUNRISE_OFFSET}"
    else
        echo "$api_fajr"
    fi
}

fajr_annotation() {
    if [[ -n "$FAJR_SUNRISE_OFFSET" ]]; then
        echo "  (${FAJR_SUNRISE_OFFSET} min before Sunrise)"
    fi
}

# ─── Display ─────────────────────────────────────────────────────

display_times() {
    local date_ymd="$1"
    local readable
    readable=$(to_readable_date "$date_ymd")

    local api_date
    api_date=$(to_api_date "$date_ymd")

    local times
    times=$(fetch_times "$api_date") || return 1

    local api_fajr sunrise dhuhr asr maghrib isha
    api_fajr=$(echo "$times" | sed -n '1p')
    sunrise=$(echo "$times" | sed -n '2p')
    dhuhr=$(echo "$times" | sed -n '3p')
    asr=$(echo "$times" | sed -n '4p')
    maghrib=$(echo "$times" | sed -n '5p')
    isha=$(echo "$times" | sed -n '6p')

    local fajr
    fajr=$(resolve_fajr "$api_fajr" "$sunrise")

    echo ""
    echo "Prayer times for ${readable} (${LOCATION_NAME})"
    echo "Method: $(method_name "$METHOD") | School: $(school_name "$SCHOOL")"
    echo ""
    printf "  %-10s %s%s\n" "Fajr" "$(to_12h "$fajr")" "$(fajr_annotation)"
    printf "  %-10s %s\n" "Dhuhr" "$(to_12h "$dhuhr")"
    printf "  %-10s %s\n" "Asr" "$(to_12h "$asr")"
    printf "  %-10s %s\n" "Maghrib" "$(to_12h "$maghrib")"
    printf "  %-10s %s\n" "Isha" "$(to_12h "$isha")"
    echo ""
    printf "  %-10s %s  (reference)\n" "Sunrise" "$(to_12h "$sunrise")"
    echo ""
}

# ─── Schedule ────────────────────────────────────────────────────

schedule_day() {
    local date_ymd="$1"
    local dry_run="$2"

    local api_date
    api_date=$(to_api_date "$date_ymd")

    local times
    times=$(fetch_times "$api_date") || return 1

    local api_fajr sunrise dhuhr asr maghrib isha
    api_fajr=$(echo "$times" | sed -n '1p')
    sunrise=$(echo "$times" | sed -n '2p')
    dhuhr=$(echo "$times" | sed -n '3p')
    asr=$(echo "$times" | sed -n '4p')
    maghrib=$(echo "$times" | sed -n '5p')
    isha=$(echo "$times" | sed -n '6p')

    local fajr
    fajr=$(resolve_fajr "$api_fajr" "$sunrise")

    local prayers=("Fajr" "Dhuhr" "Asr" "Maghrib" "Isha")
    local times_24h=("$fajr" "$dhuhr" "$asr" "$maghrib" "$isha")

    for i in "${!prayers[@]}"; do
        local prayer="${prayers[$i]}"
        local time_24="${times_24h[$i]}"
        local datetime="${date_ymd} ${time_24}"
        local time_12
        time_12=$(to_12h "$time_24")

        if [[ "$dry_run" == "true" ]]; then
            echo "  [DRY RUN] ${date_ymd}  ${prayer}  ${time_12}"
        else
            local output
            output=$("$URGENT_REMINDER" create "$prayer" --date "$datetime" --urgent --list "$REMINDER_LIST" 2>&1) && \
                echo "  ${date_ymd}  ${prayer}  ${time_12}  ${output}" || \
                echo "  ${date_ymd}  ${prayer}  ${time_12}  [FAILED]" >&2
        fi
    done
}

schedule_range() {
    local days="$1"
    local dry_run="$2"
    local from_date="$3"
    local to_date="$4"

    if [[ "$dry_run" != "true" && ! -x "$URGENT_REMINDER" ]]; then
        echo "Error: urgent-reminder not found at $URGENT_REMINDER" >&2
        echo "Build it first: swiftc Sources/main.swift -o urgent-reminder" >&2
        return 1
    fi

    # Determine date list
    local dates=()
    if [[ -n "$from_date" && -n "$to_date" ]]; then
        # Date range mode
        local current="$from_date"
        while [[ "$current" < "$to_date" || "$current" == "$to_date" ]]; do
            dates+=("$current")
            current=$(date -j -v+1d -f "%Y-%m-%d" "$current" "+%Y-%m-%d")
        done
    else
        # Days-from-today mode
        for (( d=0; d<days; d++ )); do
            dates+=("$(date -v+${d}d "+%Y-%m-%d")")
        done
    fi

    local total_days=${#dates[@]}
    local total_reminders=$(( total_days * 5 ))

    echo ""
    if [[ "$dry_run" == "true" ]]; then
        echo "DRY RUN: Would create up to ${total_reminders} urgent reminders (${total_days} days x 5 prayers)"
    else
        echo "Scheduling up to ${total_reminders} urgent reminders (${total_days} days x 5 prayers)"
    fi
    local last_idx=$(( ${#dates[@]} - 1 ))
    echo "Range: ${dates[0]} to ${dates[$last_idx]}"
    echo "List: ${REMINDER_LIST}"
    if [[ -n "$FAJR_SUNRISE_OFFSET" ]]; then
        echo "Fajr: ${FAJR_SUNRISE_OFFSET} min before Sunrise"
    else
        echo "Fajr: Actual Fajr time"
    fi
    echo ""

    for current_date in "${dates[@]}"; do
        schedule_day "$current_date" "$dry_run"
    done

    echo ""
    if [[ "$dry_run" == "true" ]]; then
        echo "DRY RUN complete. Up to ${total_reminders} reminders would be created (duplicates auto-skipped)."
    else
        echo "Done. Created up to ${total_reminders} urgent reminders (duplicates auto-skipped)."
    fi
    echo ""
}

# ─── Main ────────────────────────────────────────────────────────

main() {
    local mode="display"
    local date_arg=""
    local days="$DEFAULT_DAYS"
    local dry_run="false"
    local from_date=""
    local to_date=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --schedule)    mode="schedule"; shift ;;
            --days)        days="$2"; shift 2 ;;
            --from)        from_date="$2"; shift 2 ;;
            --to)          to_date="$2"; shift 2 ;;
            --dry-run)     dry_run="true"; shift ;;
            --list)        REMINDER_LIST="$2"; shift 2 ;;
            --lat)         LAT="$2"; shift 2 ;;
            --lng)         LNG="$2"; shift 2 ;;
            --method)      METHOD="$2"; shift 2 ;;
            --school)      SCHOOL="$2"; shift 2 ;;
            --fajr-before-sunrise) FAJR_SUNRISE_OFFSET="$2"; shift 2 ;;
            --location-name) LOCATION_NAME="$2"; shift 2 ;;
            --timezone)    TIMEZONE="$2"; shift 2 ;;
            --help|-h)     usage; exit 0 ;;
            *)             date_arg="$1"; shift ;;
        esac
    done

    # Validate required parameters
    if [[ -z "$LAT" || -z "$LNG" ]]; then
        echo "Error: Latitude and longitude are required." >&2
        echo "Pass --lat and --lng, or set them in the config section at the top of the script." >&2
        exit 1
    fi

    # Auto-generate location name if not set
    if [[ -z "$LOCATION_NAME" ]]; then
        LOCATION_NAME="($LAT, $LNG)"
    fi

    case "$mode" in
        display)
            local target_date
            target_date="${date_arg:-$(date '+%Y-%m-%d')}"
            display_times "$target_date"
            ;;
        schedule)
            schedule_range "$days" "$dry_run" "$from_date" "$to_date"
            ;;
    esac
}

main "$@"
