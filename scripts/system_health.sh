#!/usr/bin/env bash
set -euo pipefail

# Default configuration
CPU_WARN=80
MEM_WARN=85
DISK_WARN=80
CPU_CRIT=95
MEM_CRIT=95
DISK_CRIT=90
LOG_FILE="health_log.txt"
MAX_LOG_BYTES=1048576 # 1 MiB
MAX_ROTATIONS=5
OUTPUT_JSON=false

usage() {
  cat <<'EOF'
Usage: system_health.sh [OPTIONS]

Collects CPU usage, memory usage, disk usage (all mounted filesystems),
load average, and the top 5 processes by memory. Appends a timestamped
entry to health_log.txt with automatic log rotation.

Options:
  --cpu <percent>          CPU warning threshold (default: 80)
  --mem <percent>          Memory warning threshold (default: 85)
  --disk <percent>         Disk warning threshold (default: 80)
  --crit-cpu <percent>     CPU critical threshold (default: 95)
  --crit-mem <percent>     Memory critical threshold (default: 95)
  --crit-disk <percent>    Disk critical threshold (default: 90)
  --log-file <path>        Log file path (default: health_log.txt)
  --max-log-bytes <bytes>  Max log size before rotation (default: 1048576)
  --json                   Output report in JSON format
  -h, --help               Show this help message and exit

Environment Variables:
  ALERT_WEBHOOK_URL        Optional Slack/Discord webhook URL for alerts

Exit Codes:
  0  Healthy (all metrics below warning thresholds)
  1  Warning (one or more metrics exceeded warning threshold)
  2  Critical (one or more metrics exceeded critical threshold)
EOF
}

validate_int() {
  local name="$1"
  local val="$2"
  if ! [[ "$val" =~ ^[0-9]+$ ]]; then
    printf 'Error: %s must be a non-negative integer (got "%s")\n' "$name" "$val" >&2
    exit 2
  fi
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --cpu)
        [[ $# -ge 2 ]] || { printf 'Error: --cpu requires a value\n' >&2; exit 2; }
        CPU_WARN="$2"
        validate_int "--cpu" "$CPU_WARN"
        shift 2
        ;;
      --mem)
        [[ $# -ge 2 ]] || { printf 'Error: --mem requires a value\n' >&2; exit 2; }
        MEM_WARN="$2"
        validate_int "--mem" "$MEM_WARN"
        shift 2
        ;;
      --disk)
        [[ $# -ge 2 ]] || { printf 'Error: --disk requires a value\n' >&2; exit 2; }
        DISK_WARN="$2"
        validate_int "--disk" "$DISK_WARN"
        shift 2
        ;;
      --crit-cpu)
        [[ $# -ge 2 ]] || { printf 'Error: --crit-cpu requires a value\n' >&2; exit 2; }
        CPU_CRIT="$2"
        validate_int "--crit-cpu" "$CPU_CRIT"
        shift 2
        ;;
      --crit-mem)
        [[ $# -ge 2 ]] || { printf 'Error: --crit-mem requires a value\n' >&2; exit 2; }
        MEM_CRIT="$2"
        validate_int "--crit-mem" "$MEM_CRIT"
        shift 2
        ;;
      --crit-disk)
        [[ $# -ge 2 ]] || { printf 'Error: --crit-disk requires a value\n' >&2; exit 2; }
        DISK_CRIT="$2"
        validate_int "--crit-disk" "$DISK_CRIT"
        shift 2
        ;;
      --log-file)
        [[ $# -ge 2 ]] || { printf 'Error: --log-file requires a value\n' >&2; exit 2; }
        LOG_FILE="$2"
        shift 2
        ;;
      --max-log-bytes)
        [[ $# -ge 2 ]] || { printf 'Error: --max-log-bytes requires a value\n' >&2; exit 2; }
        MAX_LOG_BYTES="$2"
        validate_int "--max-log-bytes" "$MAX_LOG_BYTES"
        shift 2
        ;;
      --json)
        OUTPUT_JSON=true
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        printf 'Error: Unknown argument: %s\n' "$1" >&2
        usage >&2
        exit 2
        ;;
    esac
  done
}

rotate_log_if_needed() {
  local file="$1"
  if [[ ! -f "$file" ]]; then
    return 0
  fi

  local size
  size=$(wc -c < "$file")
  if (( size < MAX_LOG_BYTES )); then
    return 0
  fi

  local i prev
  for (( i = MAX_ROTATIONS; i >= 1; i-- )); do
    if (( i == MAX_ROTATIONS )) && [[ -f "${file}.${i}" ]]; then
      rm -f "${file}.${i}"
    fi
    prev=$(( i - 1 ))
    if (( prev >= 1 )) && [[ -f "${file}.${prev}" ]]; then
      mv "${file}.${prev}" "${file}.${i}"
    fi
  done
  mv "$file" "${file}.1"
}

get_cpu_usage() {
  if [[ -r /proc/stat ]]; then
    local cpu1 user1 nice1 sys1 idle1 iowait1 irq1 softirq1 steal1 _rest1
    local cpu2 user2 nice2 sys2 idle2 iowait2 irq2 softirq2 steal2 _rest2
    read -r cpu1 user1 nice1 sys1 idle1 iowait1 irq1 softirq1 steal1 _rest1 < /proc/stat
    sleep 0.5
    read -r cpu2 user2 nice2 sys2 idle2 iowait2 irq2 softirq2 steal2 _rest2 < /proc/stat
    : "$cpu1" "$cpu2" "$_rest1" "$_rest2"

    local idle_delta=$(( (idle2 + iowait2) - (idle1 + iowait1) ))
    local total1=$(( user1 + nice1 + sys1 + idle1 + iowait1 + irq1 + softirq1 + steal1 ))
    local total2=$(( user2 + nice2 + sys2 + idle2 + iowait2 + irq2 + softirq2 + steal2 ))
    local total_delta=$(( total2 - total1 ))

    if (( total_delta > 0 )); then
      awk -v idle="$idle_delta" -v total="$total_delta" 'BEGIN { printf "%.1f", (1 - idle / total) * 100 }'
      return 0
    fi
  fi
  printf '0.0'
}

get_memory_usage() {
  if [[ -r /proc/meminfo ]]; then
    awk '
      /^MemTotal:/     { total = $2 }
      /^MemAvailable:/ { avail = $2 }
      END {
        if (total > 0) {
          printf "%.1f", ((total - avail) / total) * 100
        } else {
          printf "0.0"
        }
      }
    ' /proc/meminfo
  else
    printf '0.0'
  fi
}

get_load_average() {
  if [[ -r /proc/loadavg ]]; then
    awk '{ printf "%s %s %s", $1, $2, $3 }' /proc/loadavg
  else
    uptime | awk -F'load average:' '{ gsub(/^[ \t]+/, "", $2); print $2 }'
  fi
}

json_escape() {
  local str="$1"
  str="${str//\\/\\\\}"
  str="${str//\"/\\\"}"
  str="${str//$'\n'/\\n}"
  printf '%s' "$str"
}

send_webhook_alert() {
  local status_label="$1"
  local summary="$2"
  if [[ -z "${ALERT_WEBHOOK_URL:-}" ]]; then
    return 0
  fi
  if ! command -v curl >/dev/null 2>&1; then
    return 0
  fi

  local escaped_msg
  escaped_msg=$(json_escape "[${status_label}] $(hostname): ${summary}")
  curl -fsS -X POST -H "Content-Type: application/json" \
    -d "{\"text\":\"${escaped_msg}\",\"content\":\"${escaped_msg}\"}" \
    "${ALERT_WEBHOOK_URL}" >/dev/null 2>&1 || true
}

main() {
  parse_args "$@"

  local timestamp hostname_val cpu_pct mem_pct load_avg
  timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
  hostname_val=$(hostname 2>/dev/null || printf 'unknown')
  cpu_pct=$(get_cpu_usage)
  mem_pct=$(get_memory_usage)
  load_avg=$(get_load_average)

  # Collect disk usage for all real mounted filesystems
  local disk_lines=()
  local disk_json_entries=()
  local max_disk_pct=0
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    local fs size used avail pct_raw mount pct_num
    read -r fs size used avail pct_raw mount <<< "$line"
    pct_num="${pct_raw%%%}"
    if [[ "$pct_num" =~ ^[0-9]+$ ]] && (( pct_num > max_disk_pct )); then
      max_disk_pct="$pct_num"
    fi
    disk_lines+=("${mount} (${fs}): ${pct_raw} used (${used}/${size}, ${avail} avail)")
    disk_json_entries+=("{\"filesystem\":\"$(json_escape "$fs")\",\"mount\":\"$(json_escape "$mount")\",\"usage_percent\":${pct_num:-0},\"used\":\"$(json_escape "$used")\",\"size\":\"$(json_escape "$size")\"}")
  done < <(df -P -h -x tmpfs -x devtmpfs -x squashfs -x overlay 2>/dev/null | awk 'NR>1')

  # Collect top 5 processes by memory
  local top_procs=()
  local proc_json_entries=()
  while IFS= read -r pline; do
    [[ -n "$pline" ]] || continue
    local pid pmem rss comm
    read -r pid pmem rss comm <<< "$pline"
    top_procs+=("PID=${pid} MEM=${pmem}% RSS=${rss}KB CMD=${comm}")
    proc_json_entries+=("{\"pid\":${pid:-0},\"mem_percent\":${pmem:-0},\"rss_kb\":${rss:-0},\"command\":\"$(json_escape "$comm")\"}")
  done < <(ps -eo pid=,pmem=,rss=,comm= --sort=-%mem 2>/dev/null | head -n 5)

  # Evaluate thresholds -> exit code (0=healthy, 1=warning, 2=critical)
  local exit_code=0
  local status_label="HEALTHY"
  local alerts=()

  local cpu_int mem_int
  cpu_int=$(awk -v v="$cpu_pct" 'BEGIN { printf "%d", v + 0.5 }')
  mem_int=$(awk -v v="$mem_pct" 'BEGIN { printf "%d", v + 0.5 }')

  if (( cpu_int >= CPU_CRIT )); then
    exit_code=2
    alerts+=("[CRITICAL] CPU usage ${cpu_pct}% >= ${CPU_CRIT}%")
  elif (( cpu_int >= CPU_WARN )); then
    (( exit_code < 1 )) && exit_code=1
    alerts+=("[WARNING] CPU usage ${cpu_pct}% >= ${CPU_WARN}%")
  fi

  if (( mem_int >= MEM_CRIT )); then
    exit_code=2
    alerts+=("[CRITICAL] Memory usage ${mem_pct}% >= ${MEM_CRIT}%")
  elif (( mem_int >= MEM_WARN )); then
    (( exit_code < 1 )) && exit_code=1
    alerts+=("[WARNING] Memory usage ${mem_pct}% >= ${MEM_WARN}%")
  fi

  if (( max_disk_pct >= DISK_CRIT )); then
    exit_code=2
    alerts+=("[CRITICAL] Disk usage ${max_disk_pct}% >= ${DISK_CRIT}%")
  elif (( max_disk_pct >= DISK_WARN )); then
    (( exit_code < 1 )) && exit_code=1
    alerts+=("[WARNING] Disk usage ${max_disk_pct}% >= ${DISK_WARN}%")
  fi

  if (( exit_code == 2 )); then
    status_label="CRITICAL"
  elif (( exit_code == 1 )); then
    status_label="WARNING"
  fi

  # Build JSON arrays safely
  local disks_json procs_json alerts_json
  disks_json=$(IFS=','; printf '%s' "${disk_json_entries[*]:-}")
  procs_json=$(IFS=','; printf '%s' "${proc_json_entries[*]:-}")

  local alert_json_items=()
  for a in "${alerts[@]}"; do
    alert_json_items+=("\"$(json_escape "$a")\"")
  done
  alerts_json=$(IFS=','; printf '%s' "${alert_json_items[*]:-}")

  local json_payload
  json_payload=$(printf '{"timestamp":"%s","hostname":"%s","status":"%s","exit_code":%d,"cpu_percent":%s,"memory_percent":%s,"max_disk_percent":%d,"load_average":"%s","disks":[%s],"top_processes":[%s],"alerts":[%s]}' \
    "$timestamp" "$(json_escape "$hostname_val")" "$status_label" "$exit_code" \
    "$cpu_pct" "$mem_pct" "$max_disk_pct" "$(json_escape "$load_avg")" \
    "$disks_json" "$procs_json" "$alerts_json")

  local text_report
  text_report=$(
    printf '=== System Health Report [%s] (%s) ===\n' "$timestamp" "$hostname_val"
    printf 'Status      : %s (exit=%d)\n' "$status_label" "$exit_code"
    printf 'CPU Usage   : %s%% (warn=%d%%, crit=%d%%)\n' "$cpu_pct" "$CPU_WARN" "$CPU_CRIT"
    printf 'Memory Usage: %s%% (warn=%d%%, crit=%d%%)\n' "$mem_pct" "$MEM_WARN" "$MEM_CRIT"
    printf 'Load Average: %s\n' "$load_avg"
    printf 'Disk Usage  :\n'
    for d in "${disk_lines[@]}"; do
      printf '  - %s\n' "$d"
    done
    printf 'Top 5 Processes by Memory:\n'
    for p in "${top_procs[@]}"; do
      printf '  - %s\n' "$p"
    done
    if (( ${#alerts[@]} > 0 )); then
      printf 'Alerts:\n'
      for a in "${alerts[@]}"; do
        printf '  %s\n' "$a"
      done
    fi
  )

  # Rotate log before appending
  rotate_log_if_needed "$LOG_FILE"

  if [[ "$OUTPUT_JSON" == "true" ]]; then
    printf '%s\n' "$json_payload" | tee -a "$LOG_FILE"
  else
    printf '%s\n\n' "$text_report" | tee -a "$LOG_FILE"
  fi

  if (( exit_code > 0 )); then
    local joined_alerts
    joined_alerts=$(IFS='; '; printf '%s' "${alerts[*]}")
    send_webhook_alert "$status_label" "$joined_alerts"
  fi

  exit "$exit_code"
}

main "$@"
