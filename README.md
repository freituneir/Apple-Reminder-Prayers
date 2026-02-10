# Apple Reminder Prayers

Schedule Islamic prayer time reminders on macOS that **bypass Focus, Do Not Disturb, and Silent mode** using Apple's urgent alarm feature.

---

## What This Does

Apple Reminder Prayers fetches daily prayer times from the [AlAdhan API](https://aladhan.com/prayer-times-api) and creates Apple Reminders marked with the **urgent** flag. On macOS 26 and later, urgent reminders break through Focus mode, Do Not Disturb, and Silent mode -- ensuring you never miss a prayer notification.

The project has two components:

- **`urgent-reminder`** -- A standalone CLI tool (Swift) that creates and manages Apple Reminders with urgent alarm support. It uses Apple's private ReminderKit framework via `dlopen` and the Objective-C runtime.
- **`athan.sh`** -- A bash script that fetches prayer times (Fajr, Dhuhr, Asr, Maghrib, Isha) and uses `urgent-reminder` to schedule them as urgent reminders.
- **`athan-cron.sh`** -- A cron wrapper that auto-schedules an entire month of prayer reminders on the 1st of each month.

Reminders sync to iCloud automatically via CloudKit, so they appear on all your Apple devices.

## Requirements

> **macOS 26 (Tahoe) or later is required.** The urgent alarm feature was introduced in macOS 26. This project will not work on earlier versions of macOS.

- **macOS 26+** (Tahoe)
- **Swift toolchain** -- included with Xcode or Command Line Tools (`xcode-select --install`)
- **python3** -- used to parse JSON responses from the AlAdhan API (included with macOS)
- **curl** -- for HTTP requests (included with macOS)
- **bash** -- for the scheduling scripts (included with macOS)

## Quick Start

### 1. Build the CLI tool

```bash
swiftc Sources/main.swift -o urgent-reminder
```

No Xcode project is needed. The single-file build produces a standalone binary.

### 2. Display prayer times

```bash
./athan.sh --lat 40.7128 --lng -74.0060
```

This fetches and displays today's prayer times for the given coordinates.

### 3. Preview a schedule (dry run)

```bash
./athan.sh --schedule --days 7 --dry-run --lat 40.7128 --lng -74.0060
```

### 4. Create urgent reminders

```bash
./athan.sh --schedule --days 7 --lat 40.7128 --lng -74.0060
```

This creates urgent reminders for the next 7 days in the "Prayers" reminder list. Duplicates are automatically skipped, so it is safe to re-run.

## Usage

### urgent-reminder

A generic CLI tool for managing Apple Reminders with urgent alarm support. It can be used independently of `athan.sh` for any reminder.

**List all incomplete reminders:**

```bash
./urgent-reminder list
./urgent-reminder list --list Prayers
```

**Show details of a specific reminder:**

```bash
./urgent-reminder get "Fajr"
```

**Create a reminder:**

```bash
./urgent-reminder create "Fajr" --date "2026-03-15 05:30 AM" --urgent --list Prayers
./urgent-reminder create "Meeting prep" --date "2026-03-15 09:00 AM" --list Work
```

**Toggle the urgent flag:**

```bash
./urgent-reminder toggle "Fajr" --on
./urgent-reminder toggle "Meeting prep" --off
```

**Supported date formats:**

- `2026-03-15 05:30 AM`
- `2026-03-15 17:30`
- `2026-03-15T17:30`
- `03/15/2026 5:30 AM`
- ISO 8601 (`2026-03-15T17:30:00Z`)

### athan.sh

**Display today's prayer times:**

```bash
./athan.sh --lat YOUR_LAT --lng YOUR_LNG
```

**Display prayer times for a specific date:**

```bash
./athan.sh 2026-03-15 --lat YOUR_LAT --lng YOUR_LNG
```

**Schedule the next 7 days:**

```bash
./athan.sh --schedule --days 7 --lat YOUR_LAT --lng YOUR_LNG
```

**Schedule a specific date range:**

```bash
./athan.sh --schedule --from 2026-03-01 --to 2026-03-31 --lat YOUR_LAT --lng YOUR_LNG
```

**Use Sunrise offset instead of actual Fajr time:**

```bash
./athan.sh --schedule --days 7 --fajr-before-sunrise 30 --lat YOUR_LAT --lng YOUR_LNG
```

This sets Fajr to 30 minutes before Sunrise rather than using the calculated Fajr time from the API.

**Dry run (preview without creating reminders):**

```bash
./athan.sh --schedule --days 7 --dry-run --lat YOUR_LAT --lng YOUR_LNG
```

**Change calculation method and school:**

```bash
./athan.sh --method 3 --school 1 --lat YOUR_LAT --lng YOUR_LNG
```

## Cron Setup

`athan-cron.sh` is a wrapper that schedules an entire month of prayer reminders. It is designed to run on the 1st of each month via cron.

### 1. Configure the script

Edit the `CONFIGURATION` section at the top of `athan-cron.sh`:

```bash
# ─── CONFIGURATION (edit these) ─────────────────────────────────
MY_LAT="40.7128"            # Required: your latitude
MY_LNG="-74.0060"           # Required: your longitude
MY_LIST="Prayers"           # Reminder list name
MY_FAJR_OFFSET=""           # Empty = actual Fajr. "30" = Sunrise - 30 min
MY_METHOD=""                # Empty = ISNA. See ./athan.sh --help
MY_SCHOOL=""                # Empty = Shafi'i. "1" = Hanafi
MY_LOCATION_NAME=""         # Empty = auto "(lat, lng)"
```

Only `MY_LAT` and `MY_LNG` are required. All other settings have sensible defaults.

### 2. Install the crontab

```bash
# Run at 9:00 AM on the 1st of every month
(crontab -l 2>/dev/null; echo "0 9 1 * * $(pwd)/athan-cron.sh") | crontab -
```

### 3. Verify

```bash
crontab -l
```

Logs are written to `athan-cron.log` in the project directory.

## How It Works

1. **Private framework loading** -- `urgent-reminder` uses `dlopen` to load Apple's private `ReminderKit.framework` from `/System/Library/PrivateFrameworks/`. It accesses classes like `REMStore`, `REMSaveRequest`, and `REMAlarmDateTrigger` through the Objective-C runtime.

2. **Urgent flag** -- The key property is `isUrgentStateEnabledForCurrentUser` on the reminder's urgent alarm context. When enabled, the reminder notification bypasses Focus mode, Do Not Disturb, and Silent mode.

3. **Alarm trigger** -- Setting the urgent flag alone is not enough. The reminder must also have an `REMAlarmDateTrigger` attached so macOS knows when to fire the notification.

4. **Deduplication** -- Before creating a reminder, `urgent-reminder` checks for an existing reminder with the same title and due date (matching to the minute). If a match is found, the creation is skipped. This makes it safe to re-run scheduling without creating duplicates.

5. **CloudKit sync** -- Reminders created through the `REMStore` API sync to iCloud automatically, just like reminders created in the Reminders app. They appear on all devices signed into the same Apple ID.

## Configuration Reference

All `athan.sh` options:

| Flag | Description | Default |
|---|---|---|
| `--lat N` | Latitude (required) | -- |
| `--lng N` | Longitude (required) | -- |
| `--schedule` | Switch to schedule mode (create reminders) | Display mode |
| `--days N` | Number of days to schedule from today | `30` |
| `--from DATE` | Start date in `YYYY-MM-DD` format (use with `--to`) | -- |
| `--to DATE` | End date in `YYYY-MM-DD` format (use with `--from`) | -- |
| `--dry-run` | Preview schedule without creating reminders | Off |
| `--list NAME` | Target reminder list | `Prayers` |
| `--method N` | Calculation method ID (see table below) | `2` (ISNA) |
| `--school N` | Juristic school: `0` = Shafi'i, `1` = Hanafi | `0` (Shafi'i) |
| `--fajr-before-sunrise N` | Use Sunrise minus N minutes instead of actual Fajr | Actual Fajr |
| `--location-name NAME` | Human-readable location name for display output | Coordinates |
| `--timezone ZONE` | IANA timezone (e.g. `America/New_York`) | Auto-detect |

You can also set defaults directly in the configuration section at the top of `athan.sh` to avoid passing flags every time.

## Calculation Methods

Calculation method IDs correspond to the [AlAdhan API](https://aladhan.com/prayer-times-api):

| ID | Method |
|---|---|
| 0 | Shia Ithna-Ansari |
| 1 | University of Islamic Sciences, Karachi |
| 2 | ISNA (default) |
| 3 | Muslim World League |
| 4 | Umm Al-Qura, Makkah |
| 5 | Egyptian General Authority of Survey |
| 7 | Institute of Geophysics, University of Tehran |
| 8 | Gulf Region |
| 9 | Kuwait |
| 10 | Qatar |
| 11 | Majlis Ugama Islam Singapura (Singapore) |
| 12 | Union Organization Islamic de France |
| 13 | Diyanet Isleri Baskanligi, Turkey |
| 99 | Custom |

Juristic schools for Asr calculation:

| ID | School |
|---|---|
| 0 | Shafi'i (default) |
| 1 | Hanafi |

## Disclaimer

This project uses **Apple's private ReminderKit framework**, which is undocumented and not part of any public API. It may break with future macOS updates without notice. Use at your own risk.

This project is not affiliated with, endorsed by, or associated with Apple Inc.
