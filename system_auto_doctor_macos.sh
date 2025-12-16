#!/bin/bash
# ============================================================
# 🩺 System Auto Doctor – Pro macOS Edition (FINAL v4.0)
# Author : Md. Mujakkir Hasan Tuhin
# Version: 4.0
# ============================================================

# ---------- CONFIG ----------
LOG_DIR="$HOME/SystemAutoDoctor/logs"
mkdir -p "$LOG_DIR"
CPU_THRESHOLD=80
MEM_THRESHOLD=85
DISK_THRESHOLD=85
WIFI_DEVICE="en0"
BT_DEVICE_MAC="PUT_BLUETOOTH_MAC_HERE"

log_file="$LOG_DIR/system_report_$(date +%F_%H-%M-%S).log"

# ---------- COLORS ----------
RED=$(tput setaf 1)
GREEN=$(tput setaf 2)
YELLOW=$(tput setaf 3)
BLUE=$(tput setaf 4)
CYAN=$(tput setaf 6)
BOLD=$(tput bold)
RESET=$(tput sgr0)

# ---------- UTILS ----------
timestamp() { date +"%F %T"; }
notify() { osascript -e "display notification \"$1\" with title \"System Auto Doctor\""; }

banner() {
  clear
  echo "${CYAN}${BOLD}"
  echo "=============================================="
  echo "      🩺 SYSTEM AUTO DOCTOR PRO (macOS)"
  echo "=============================================="
  echo "${RESET}"
}

# ---------- CPU ----------
check_cpu() {
  echo "${BLUE}🔍 Checking CPU...${RESET}"
  CPU=$(ps -A -o %cpu | awk '{s+=$1} END {printf "%.0f", s}')
  if (( CPU > CPU_THRESHOLD )); then
    echo "⚠️ High CPU usage: $CPU%" | tee -a "$log_file"
    ps -Ao pid,comm,%cpu | sort -nrk3 | head -5 | tee -a "$log_file"
    notify "High CPU usage detected!"
  else
    echo "${GREEN}✅ CPU normal ($CPU%).${RESET}" | tee -a "$log_file"
  fi
  echo ""
}

# ---------- MEMORY ----------
check_memory() {
  echo "${BLUE}🔍 Checking Memory...${RESET}"
  MEM=$(vm_stat | awk '/Pages active/ {a=$3} /Pages wired/ {w=$4} /Pages free/ {f=$3} END {printf "%.0f", ((a+w)/(a+w+f))*100}')
  if (( MEM > MEM_THRESHOLD )); then
    echo "⚠️ High Memory usage: $MEM%" | tee -a "$log_file"
    notify "High memory usage detected!"
  else
    echo "${GREEN}✅ Memory normal ($MEM%).${RESET}" | tee -a "$log_file"
  fi
  echo ""
}

# ---------- DISK ----------
check_disk() {
  echo "${BLUE}🔍 Checking Disk...${RESET}"
  DISK=$(df / | tail -1 | awk '{print $5}' | sed 's/%//')
  if (( DISK > DISK_THRESHOLD )); then
    echo "⚠️ Disk almost full ($DISK%)." | tee -a "$log_file"
    notify "Disk usage high!"
  else
    echo "${GREEN}✅ Disk healthy ($DISK%).${RESET}" | tee -a "$log_file"
  fi
  echo ""
}

# ---------- WIFI ----------
fix_wifi() {
  echo "${BLUE}📡 Fixing Wi-Fi...${RESET}"
  STATE=$(networksetup -getairportpower $WIFI_DEVICE | awk '{print $4}')
  if [[ "$STATE" == "Off" ]]; then
    networksetup -setairportpower $WIFI_DEVICE on
    sleep 3
    notify "Wi-Fi turned ON & connected"
    echo "✅ Wi-Fi restored" | tee -a "$log_file"
  else
    echo "${GREEN}✅ Wi-Fi already ON.${RESET}" | tee -a "$log_file"
  fi
  echo ""
}

# ---------- BLUETOOTH ----------
fix_bluetooth() {
  echo "${BLUE}🔵 Fixing Bluetooth...${RESET}"
  BT=$(blueutil --power)
  [[ "$BT" -eq 0 ]] && blueutil --power 1 && sleep 2
  blueutil --connect "$BT_DEVICE_MAC"
  notify "Bluetooth connected"
  echo "✅ Bluetooth restored" | tee -a "$log_file"
  echo ""
}

# ---------- VOLUME ----------
fix_volume() {
  MUTED=$(osascript -e "output muted of (get volume settings)")
  if [[ "$MUTED" == "true" ]]; then
    osascript -e "set volume without output muted"
    osascript -e "set volume output volume 60"
    notify "Volume fixed"
    echo "✅ Volume restored" | tee -a "$log_file"
  else
    echo "${GREEN}✅ Volume OK.${RESET}" | tee -a "$log_file"
  fi
  echo ""
}

# ---------- FULL SCAN ----------
full_scan() {
  banner
  echo "${BOLD}Running Full System Scan...${RESET}"
  check_cpu
  check_memory
  check_disk
  fix_wifi
  fix_bluetooth
  fix_volume
  echo "🕒 Completed: $(timestamp)" | tee -a "$log_file"
}

# ---------- ENTRY POINT ----------
full_scan
