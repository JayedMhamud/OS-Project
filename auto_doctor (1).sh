#!/usr/bin/env bash
# System Auto Doctor Pro v3
# Author: (adapted for your OS course)
# Features: Wi-Fi / sound prompts, auto-heal, safe cleanup, services watcher,
#           update checker, battery monitor, HTML report, config, log rotation.

set -o pipefail

# ------------------ Load config ------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="$SCRIPT_DIR/system_auto_doctor.conf"
if [[ -f "$CONFIG_FILE" ]]; then
  source "$CONFIG_FILE"
else
  # fallback defaults if config missing
  CPU_THRESHOLD=${CPU_THRESHOLD:-80}
  MEM_THRESHOLD=${MEM_THRESHOLD:-85}
  DISK_THRESHOLD=${DISK_THRESHOLD:-85}
  AUTO_KILL=${AUTO_KILL:-false}
  AUTO_RESTART_SERVICES=${AUTO_RESTART_SERVICES:-true}
  AUTO_CLEAR_CACHE=${AUTO_CLEAR_CACHE:-true}
  WATCH_SERVICES=${WATCH_SERVICES:-"ssh docker NetworkManager"}
  LOG_RETENTION=${LOG_RETENTION:-7}
  LOG_DIR=${LOG_DIR:-"$HOME/SystemAutoDoctor/logs"}
  REPORT_DIR=${REPORT_DIR:-"$HOME/SystemAutoDoctor/reports"}
  USE_GUI=${USE_GUI:-true}
  BACKUP_PATHS=${BACKUP_PATHS:-"$HOME/Documents"}
  CLEANUP_PREVIEW_MB=${CLEANUP_PREVIEW_MB:-100}
fi

mkdir -p "$LOG_DIR"
mkdir -p "$REPORT_DIR"

timestamp(){ date +"%F %T"; }
LOG_FILE="$LOG_DIR/system_report_$(date +%F_%H-%M-%S).log"

# Colors
RED=$(tput setaf 1 2>/dev/null || true)
GREEN=$(tput setaf 2 2>/dev/null || true)
YELLOW=$(tput setaf 3 2>/dev/null || true)
CYAN=$(tput setaf 6 2>/dev/null || true)
BOLD=$(tput bold 2>/dev/null || true)
RESET=$(tput sgr0 2>/dev/null || true)

# Utility: notify (uses zenity if GUI preferred, else notify-send, else echo)
notify() {
  local msg="$1"
  if [[ "$USE_GUI" == "true" ]] && command -v zenity >/dev/null 2>&1; then
    zenity --info --text="$msg" --title="System Auto Doctor" 2>/dev/null || notify-send "System Auto Doctor" "$msg"
  elif command -v notify-send >/dev/null 2>&1; then
    notify-send "System Auto Doctor" "$msg"
  else
    echo "$msg"
  fi
}

log() { echo "[$(timestamp)] $*" | tee -a "$LOG_FILE"; }

# ------------------ Helpers ------------------
prompt_yesno() {
  local question="$1"
  if [[ "$USE_GUI" == "true" ]] && command -v zenity >/dev/null 2>&1; then
    if zenity --question --text="$question" --title="System Auto Doctor" 2>/dev/null; then
      return 0
    else
      return 1
    fi
  else
    read -rp "$question (y/n): " ans
    [[ "$ans" =~ ^[Yy] ]]
  fi
}

# ------------------ System Summary ------------------
system_summary() {
  log "===== System Summary ====="
  local cores=$(nproc 2>/dev/null || echo "N/A")
  local uptime_s=$(cat /proc/uptime 2>/dev/null | awk '{print int($1)}' || echo 0)
  local uptime_h=$(( uptime_s/3600 ))
  local mem_total=$(free -h | awk '/Mem:/ {print $2}')
  local mem_used_pct=$(free | awk '/Mem:/{printf("%.0f",$3/$2*100)}')
  local disk_pct=$(df / | tail -1 | awk '{print $5}')
  local kernel=$(uname -r)
  log "CPU cores: $cores"
  log "Uptime (h): $uptime_h"
  log "Memory total: $mem_total, used: ${mem_used_pct}%"
  log "Root disk usage: $disk_pct"
  log "Kernel: $kernel"
  echo ""
}

# ------------------ CPU Check & anomaly detector ------------------
_prev_cpu_idle=-1
get_cpu_usage_pct() {
  # read /proc/stat twice to calculate CPU usage
  local a b diff idle diff_total
  a=$(awk '/^cpu /{print $2,$3,$4,$5,$6,$7,$8,$9}' /proc/stat)
  sleep 0.5
  b=$(awk '/^cpu /{print $2,$3,$4,$5,$6,$7,$8,$9}' /proc/stat)
  # sums
  local suma=0 sumb=0
  for v in $a; do suma=$((suma+v)); done
  for v in $b; do sumb=$((sumb+v)); done
  local idlea=$(echo $a | awk '{print $4}')
  local idleb=$(echo $b | awk '{print $4}')
  diff=$((sumb-suma))
  idle=$((idleb-idlea))
  # usage percent = (1 - idle/diff) * 100
  if (( diff > 0 )); then
    printf "%.0f" "$(echo "scale=2; (1 - $idle / $diff) * 100" | bc -l)"
  else
    echo 0
  fi
}

check_cpu() {
  log "Checking CPU..."
  local cpu=$(get_cpu_usage_pct)
  if (( cpu > CPU_THRESHOLD )); then
    log "⚠️ CPU high: ${cpu}%"
    log "Top 5 CPU processes:" >> "$LOG_FILE"
    ps -eo pid,comm,%cpu --sort=-%cpu | head -n 6 | tee -a "$LOG_FILE"
    notify "High CPU usage: ${cpu}%"
    # Auto-heal: find top offender > 20% and optionally kill/restart
    local offender_pid=$(ps -eo pid,%cpu,comm --sort=-%cpu | awk '$2>20{print $1; exit}')
    if [[ -n "$offender_pid" ]]; then
      local offender_name=$(ps -p "$offender_pid" -o comm=)
      log "Top offender: $offender_name (PID $offender_pid)"
      if [[ "$AUTO_KILL" == "true" ]]; then
        log "Auto-kill enabled: Sending SIGTERM to $offender_pid"
        sudo kill -15 "$offender_pid" 2>/dev/null || sudo kill -9 "$offender_pid" 2>/dev/null
        log "Kill attempted."
      else
        if prompt_yesno "Process $offender_name (PID $offender_pid) is using high CPU. Kill it?"; then
          sudo kill -15 "$offender_pid" 2>/dev/null || sudo kill -9 "$offender_pid" 2>/dev/null
          log "User killed process $offender_pid"
        fi
      fi
    fi
  else
    log "✅ CPU normal (${cpu}%)"
  fi
  echo ""
}

# ------------------ Memory Check ------------------
check_memory() {
  log "Checking Memory..."
  MEM_USAGE=$(free | awk '/Mem/{printf("%.0f", $3/$2*100)}')
  if (( MEM_USAGE > MEM_THRESHOLD )); then
    log "⚠️ Memory high: ${MEM_USAGE}%"
    if [[ "$AUTO_CLEAR_CACHE" == "true" ]]; then
      log "Clearing caches..."
      sudo sync; echo 3 | sudo tee /proc/sys/vm/drop_caches >/dev/null
      log "Cache cleared"
      notify "Memory high (${MEM_USAGE}%). Cache cleared."
    else
      if prompt_yesno "Memory is high (${MEM_USAGE}%). Clear pagecache?"; then
        sudo sync; echo 3 | sudo tee /proc/sys/vm/drop_caches >/dev/null
        log "Cache cleared by user."
      else
        log "User skipped cache clear."
      fi
    fi
  else
    log "✅ Memory normal (${MEM_USAGE}%)"
  fi
  echo ""
}

# ------------------ Disk Check & safe cleanup ------------------
check_disk() {
  log "Checking Disk..."
  DISK_PCT=$(df / | tail -1 | awk '{print $5}' | sed 's/%//')
  if (( DISK_PCT > DISK_THRESHOLD )); then
    log "⚠️ Disk nearly full (${DISK_PCT}%)"
    # Preview large files
    log "Previewing files > ${CLEANUP_PREVIEW_MB}MB in home..."
    find "$HOME" -type f -size +"${CLEANUP_PREVIEW_MB}"M -printf "%s %p\n" 2>/dev/null | sort -nr | head -n 20 | awk '{printf "%.2f MB\t%s\n",$1/1024/1024,$2}' | tee -a "$LOG_FILE"
    if prompt_yesno "Would you like to clean /tmp and apt cache and remove top temporary files?"; then
      log "Performing safe cleanup..."
      sudo rm -rf /tmp/* /var/tmp/* 2>/dev/null || true
      sudo apt-get autoclean -y >/dev/null 2>&1 || true
      log "Cleanup completed."
      notify "Disk cleanup performed!"
    else
      log "User skipped cleanup."
    fi
  else
    log "✅ Disk usage healthy (${DISK_PCT}%)"
  fi
  echo ""
}

# ------------------ Network/Wi-Fi check ------------------
check_network() {
  log "Checking Network..."

  # 1. Basic connectivity check
  if ping -c 1 -W 2 8.8.8.8 >/dev/null 2>&1; then
    log "✅ Network is active"
    echo ""
    return 0
  fi

  log "❌ Network unreachable"

  # 2. Check if nmcli exists
  if ! command -v nmcli >/dev/null 2>&1; then
    log "nmcli not available; cannot manage Wi-Fi."
    echo ""
    return 1
  fi

  # 3. Check Wi-Fi radio state
  WIFI_RADIO=$(nmcli -t -f WIFI g 2>/dev/null)

  log "Wi-Fi radio state: $WIFI_RADIO"

  # 4. If Wi-Fi is disabled → enable it
  if [[ "$WIFI_RADIO" == "disabled" ]]; then
    log "Wi-Fi is OFF"

    if command -v prompt_yesno >/dev/null 2>&1 && prompt_yesno "Wi-Fi is OFF. Turn it ON?"; then
      nmcli radio wifi on
      log "Wi-Fi turned ON"
      sleep 3
    else
      log "Wi-Fi enable skipped by user"
      echo ""
      return 1
    fi
  fi

  # 5. Check if connected to any network
  ACTIVE_CONN=$(nmcli -t -f DEVICE,STATE d | grep ':connected')

  if [[ -z "$ACTIVE_CONN" ]]; then
    log "Wi-Fi ON but not connected to any network"

    if command -v prompt_yesno >/dev/null 2>&1 && prompt_yesno "Not connected. Restart NetworkManager?"; then
      if command -v systemctl >/dev/null 2>&1; then
        sudo systemctl restart NetworkManager
      else
        sudo service network-manager restart || true
      fi
      log "NetworkManager restart attempted"
      sleep 4
    fi
  fi

  # 6. Final check
  if ping -c 1 -W 2 8.8.8.8 >/dev/null 2>&1; then
    log "✅ Network restored"
  else
    log "❌ Network still unavailable"
  fi

  echo ""
}

# ------------------ Sound (mute) check ------------------
check_sound() {
  log "Checking Sound..."
  local muted=false
  if command -v pactl >/dev/null 2>&1; then
    # get default sink mute state
    default_sink=$(pactl info 2>/dev/null | awk -F': ' '/Default Sink/ {print $2}')
    if [[ -n "$default_sink" ]]; then
      mute_state=$(pactl get-sink-mute "$default_sink" 2>/dev/null | awk '{print $2}')
      [[ "$mute_state" == "yes" ]] && muted=true
    fi
  elif command -v amixer >/dev/null 2>&1; then
    mute_state=$(amixer get Master | tail -n1 | grep -o '\[on\]\|\[off\]')
    [[ "$mute_state" == "[off]" ]] && muted=true
  fi

  if [[ "$muted" == "true" ]]; then
    log "🔇 Sound appears muted"
    if prompt_yesno "Sound is muted. Would you like to unmute?"; then
      if command -v pactl >/dev/null 2>&1 && [[ -n "$default_sink" ]]; then
        pactl set-sink-mute "$default_sink" 0
        log "Unmuted via pactl"
      elif command -v amixer >/dev/null 2>&1; then
        amixer set Master unmute
        log "Unmuted via amixer"
      fi
      notify "Sound unmuted"
    else
      log "User chose not to unmute"
    fi
  else
    log "✅ Sound is active"
  fi
  echo ""
}

# ------------------ Battery Check (laptop) ------------------
check_battery() {
  if command -v upower >/dev/null 2>&1; then
    battery_path=$(upower -e | grep battery || true)
    if [[ -n "$battery_path" ]]; then
      # use first battery
      battery="$battery_path"
      perc=$(upower -i "$battery" | awk '/percentage/ {print $2}' | tr -d '%')
      state=$(upower -i "$battery" | awk '/state/ {print $2}')
      log "Battery: ${perc}% (${state})"
      if (( perc < 20 )) && [[ "$state" != "charging" ]]; then
        if prompt_yesno "Battery low (${perc}%). Suggest plugging in power. Open power settings?"; then
          if command -v gnome-control-center >/dev/null 2>&1; then
            gnome-control-center power &
          fi
        fi
      fi
    else
      log "No battery found (desktop or not supported by upower)."
    fi
  else
    # fallback to reading /sys/class/power_supply
    if [[ -d /sys/class/power_supply ]]; then
      bat=$(ls /sys/class/power_supply | grep -i BAT || true)
      if [[ -n "$bat" ]]; then
        perc=$(cat /sys/class/power_supply/"$bat"/capacity 2>/dev/null || echo "N/A")
        status=$(cat /sys/class/power_supply/"$bat"/status 2>/dev/null || echo "N/A")
        log "Battery: ${perc}% (${status})"
      fi
    fi
  fi
  echo ""
}

# ------------------ Service Watcher (monitor important services) ------------------
watch_services() {
  log "Checking services: $WATCH_SERVICES"
  for svc in $WATCH_SERVICES; do
    if command -v systemctl >/dev/null 2>&1; then
      if systemctl list-units --type=service --all | grep -q "$svc"; then
        if systemctl is-active --quiet "$svc"; then
          log "Service $svc: active"
        else
          log "Service $svc: inactive"
          if [[ "$AUTO_RESTART_SERVICES" == "true" ]]; then
            log "Attempting to restart $svc..."
            sudo systemctl restart "$svc" && log "$svc restarted" || log "Failed to restart $svc"
          else
            if prompt_yesno "Service $svc is inactive. Attempt restart?"; then
              sudo systemctl restart "$svc" && log "$svc restarted" || log "Failed to restart $svc"
            fi
          fi
        fi
      else
        # service unit not found; check process
        if pgrep -x "$svc" >/dev/null 2>&1; then
          log "Service/process $svc: running (no systemd unit)"
        else
          log "Service/process $svc: not found/running"
        fi
      fi
    else
      log "systemctl not available; skipping service checks"
    fi
  done
  echo ""
}

# ------------------ Update & Security check ------------------
check_updates() {
  if command -v apt >/dev/null 2>&1; then
    log "Checking for package updates (apt)..."
    sudo apt update -qq
    upg=$(apt list --upgradable 2>/dev/null | sed -n '2,$p' | wc -l)
    if (( upg > 0 )); then
      log "⚠️ $upg packages upgradable"
      if prompt_yesno "There are $upg upgradable packages. Show them?"; then
        apt list --upgradable 2>/dev/null | sed -n '2,20p' | tee -a "$LOG_FILE"
      fi
    else
      log "✅ No package updates found"
    fi
  else
    log "Package manager apt not found; skipping updates check."
  fi
  echo ""
}

# ------------------ Log rotation ------------------
rotate_logs() {
  log "Rotating logs: keeping last $LOG_RETENTION logs"
  ls -1t "$LOG_DIR" 2>/dev/null | sed -n "$((LOG_RETENTION+1)),\$p" | while read -r f; do
    [[ -n "$f" ]] && rm -f "$LOG_DIR/$f"
  done
}

# ------------------ HTML Report Generation ------------------
generate_html_report() {
  local html="$REPORT_DIR/report_$(date +%F_%H-%M-%S).html"
  echo "<html><head><meta charset='utf-8'><title>System Auto Doctor Report</title></head><body>" > "$html"
  echo "<h1>System Auto Doctor Report - $(timestamp)</h1>" >> "$html"
  echo "<pre>" >> "$html"
  sed -n '1,200p' "$LOG_FILE" >> "$html"
  echo "</pre></body></html>" >> "$html"
  log "Generated HTML report: $html"
}

# ------------------ Backup important files ------------------
perform_backup() {
  if [[ -n "$BACKUP_PATHS" ]]; then
    local dest="$HOME/SystemAutoDoctor/backups/backup_$(date +%F_%H-%M-%S)/"
    mkdir -p "$dest"
    log "Backing up: $BACKUP_PATHS to $dest"
    rsync -a --delete $BACKUP_PATHS "$dest" 2>/dev/null || log "Backup encountered errors"
    log "Backup finished."
  fi
}

# ------------------ Main scan ------------------
full_scan() {
  log "=== Starting Full Scan ==="
  system_summary
  check_cpu
  check_memory
  check_disk
  check_network
  check_sound
  check_battery
  watch_services
  check_updates
  perform_backup
  rotate_logs
  generate_html_report
  log "=== Scan Completed ==="
  notify "System Auto Doctor: Scan completed. See $LOG_FILE"
}

# ------------------ Quick scan ------------------
quick_scan() {
  log "=== Quick Scan ==="
  system_summary
  check_cpu
  check_memory
  log "=== Quick Scan Done ==="
}

# ------------------ Interactive menu ------------------
main_menu() {
  while true; do
    clear
    echo "${CYAN}${BOLD}=== System Auto Doctor Pro v3 ===${RESET}"
    echo "1) Full System Scan"
    echo "2) Quick Scan (CPU+Mem)"
    echo "3) Schedule Auto Scans (cron)"
    echo "4) View last 5 logs"
    echo "5) Generate immediate HTML report"
    echo "6) Toggle GUI prompts (current: $USE_GUI)"
    echo "7) Exit"
    read -rp "Choose [1-7]: " choice
    case $choice in
      1) full_scan; read -rp "Press Enter to continue..." ;;
      2) quick_scan; read -rp "Press Enter to continue..." ;;
      3)
        echo "1) Every 30 minutes  2) Hourly  3) Daily 9AM  4) Remove schedules"
        read -rp "Choose: " sch
        SCRIPT_PATH="$(realpath "$0")"
        case $sch in
          1) (crontab -l 2>/dev/null; echo "*/30 * * * * $SCRIPT_PATH --auto") | crontab -; echo "Scheduled every 30m";;
          2) (crontab -l 2>/dev/null; echo "0 * * * * $SCRIPT_PATH --auto") | crontab -; echo "Scheduled hourly";;
          3) (crontab -l 2>/dev/null; echo "0 9 * * * $SCRIPT_PATH --auto") | crontab -; echo "Scheduled daily 9AM";;
          4) crontab -r 2>/dev/null || echo "No crontab to remove";;
        esac
        read -rp "Press Enter to continue..." ;;
      4) ls -1t "$LOG_DIR" | head -5; read -rp "Enter log filename to view or Enter to skip: " l; [[ -n "$l" ]] && less "$LOG_DIR/$l";;
      5) generate_html_report; read -rp "Press Enter to continue..." ;;
      6)
        if [[ "$USE_GUI" == "true" ]]; then USE_GUI=false; else USE_GUI=true; fi
        echo "USE_GUI set to $USE_GUI"
        read -rp "Press Enter to continue..." ;;
      7) echo "Goodbye!"; exit 0 ;;
      *) echo "Invalid";;
    esac
  done
}

# ------------------ CLI flags ------------------
if [[ "$1" == "--auto" ]]; then
  # automatic (non-interactive) run for cron
  USE_GUI=false
  full_scan
  exit 0
fi

if [[ "$1" == "--quick" ]]; then
  quick_scan
  exit 0
fi

main_menu