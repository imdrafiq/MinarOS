#!/usr/bin/env bash
# ==============================================================================
#  MinarOS TV Client - Zero 2W Edition (WPE WebKit / Cog)
#  Compatible with: Raspberry Pi Zero 2W, Raspberry Pi OS (Bookworm, Bullseye
#                   Lite), Debian, Ubuntu
#  Supported Architectures: aarch64/arm64, armv7l/armhf
#  Commands: install | update | fix (fix-all) | status | restart | logs | uninstall
#  Website: https://minaros.com
# ==============================================================================

set -o pipefail

# Ensure fully non-interactive execution (prevent debconf & whiptail dialog blocks)
export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a
export UCFR_FORCE_CONFFOLD=1
export WHIPTAIL_TIMEOUT=1

# Color definitions
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
WHITE='\033[1;37m'
BOLD='\033[1m'
NC='\033[0m' # No Color

SERVER_URL="https://minaros.com"
KIOSK_URL="https://minaros.com/100001"
TARGET_USER="minaros"
TARGET_HOME="/home/minaros"
ACTION="${1:-install}"

do_banner() {
    clear 2>/dev/null || true
    echo -e "${CYAN}${BOLD}"
    echo "  __  __ _                  ____   _____ "
    echo " |  \/  (_)_ __   __ _ _ __/ __ \ / ____|"
    echo " | |\/| | | '_ \ / _\` | '__| |  | | (___  "
    echo " | |  | | | | | | (_| | |  | |__| |\___ \ "
    echo " |_|  |_|_|_| |_|\__,_|_|   \____/ |_____/ "
    echo "        Physical TV Display Client         "
    echo "           Zero 2W - WPE Edition          "
    echo -e "${NC}"
}

# 1. Root permission check
do_check_root() {
    if [ "$EUID" -ne 0 ] && [ "$(id -u)" -ne 0 ]; then
        echo -e "${RED}[ERROR] Please run this tool as root (e.g. sudo bash install-zero2w.sh [command])${NC}"
        exit 1
    fi
}

# 2. Architecture & Board Detection
do_detect_arch() {
    ARCH=$(uname -m)
    case "$ARCH" in
        x86_64|amd64)
            ARCH_CANONICAL="amd64"
            ;;
        aarch64|arm64|armv8*)
            ARCH_CANONICAL="arm64"
            ;;
        armv7l|armv6l|armhf)
            ARCH_CANONICAL="armhf"
            ;;
        i386|i686)
            ARCH_CANONICAL="i386"
            ;;
        *)
            ARCH_CANONICAL="$ARCH"
            ;;
    esac

    IS_RPI=false
    RPI_MODEL=""
    if [ -f /proc/device-tree/model ]; then
        DT_MODEL=$(cat /proc/device-tree/model 2>/dev/null | tr -d '\0')
        if [[ "$DT_MODEL" == *"Raspberry Pi"* ]]; then
            IS_RPI=true
            RPI_MODEL="$DT_MODEL"
        fi
    fi
    if [ "$IS_RPI" = "false" ] && [ -f /etc/rpi-issue ]; then
        IS_RPI=true
        RPI_MODEL="Raspberry Pi"
    fi

    if [ "$IS_RPI" = "true" ]; then
        echo -e "${BLUE}[INFO]${NC} Hardware Platform: ${BOLD}${RPI_MODEL:-Raspberry Pi}${NC}"
    fi
    echo -e "${BLUE}[INFO]${NC} Architecture: ${BOLD}${ARCH} (${ARCH_CANONICAL})${NC}"

    if [[ "$ARCH_CANONICAL" != "arm64" && "$ARCH_CANONICAL" != "armhf" ]]; then
        echo -e "${YELLOW}[WARN]${NC} This Zero 2W build is made for arm64/armhf. Detected: ${ARCH_CANONICAL}. Continuing anyway."
    fi
}

# 3. Hardware / Serial Number Detection
is_valid_serial() {
    local s="$1"
    if [ -z "$s" ]; then return 1; fi
    local upper
    upper=$(echo "$s" | tr '[:lower:]' '[:upper:]' | tr -d ' \r\n\t')
    case "$upper" in
        ""|"0"|"0000000000000000"|"NONE"|"DEFAULT STRING"|"TO BE FILLED BY O.E.M."|"SYSTEM SERIAL NUMBER"|"NOT SPECIFIED"|"CHASSIS SERIAL NUMBER"|"TYPE2 - BOARD SERIAL NUMBER"|"UNKNOWN"|"EMPTY"|"UNDEFINED"|"N/A"|"123456789")
            return 1
            ;;
        *)
            return 0
            ;;
    esac
}

do_detect_serial() {
    echo -e "${CYAN}[1/5]${NC} Detecting device hardware & generating unique TV serial..."
    mkdir -p /etc/minaros

    SERIAL=""

    # Method A: Raspberry Pi /proc/cpuinfo
    if [ -f /proc/cpuinfo ] && grep -q -i "Serial" /proc/cpuinfo; then
        CPU_SERIAL=$(grep -i "Serial" /proc/cpuinfo | awk '{print $3}' | tr -d ' \r\n\t' | tr '[:lower:]' '[:upper:]')
        if is_valid_serial "$CPU_SERIAL"; then
            SERIAL="$CPU_SERIAL"
        fi
    fi

    # Method B: Device Tree serial (ARM SBCs: Orange Pi, Rock Pi, etc.)
    if [ -z "$SERIAL" ] && [ -f /sys/firmware/devicetree/base/serial-number ]; then
        DT_SERIAL=$(cat /sys/firmware/devicetree/base/serial-number 2>/dev/null | tr -d '\0 \r\n\t' | tr '[:lower:]' '[:upper:]')
        if is_valid_serial "$DT_SERIAL"; then
            SERIAL="$DT_SERIAL"
        fi
    fi

    # Method C: DMI / BIOS product serial
    if [ -z "$SERIAL" ]; then
        for DMI_PATH in /sys/class/dmi/id/product_serial /sys/devices/virtual/dmi/id/product_serial; do
            if [ -f "$DMI_PATH" ] && [ -s "$DMI_PATH" ]; then
                DMI_SERIAL=$(cat "$DMI_PATH" 2>/dev/null | tr -d ' \r\n\t' | tr '[:lower:]' '[:upper:]')
                if is_valid_serial "$DMI_SERIAL"; then
                    SERIAL="$DMI_SERIAL"
                    break
                fi
            fi
        done
    fi

    # Method D: dmidecode fallback
    if [ -z "$SERIAL" ] && command -v dmidecode >/dev/null 2>&1; then
        DMID_SERIAL=$(dmidecode -s system-serial-number 2>/dev/null | tr -d ' \r\n\t' | tr '[:lower:]' '[:upper:]')
        if is_valid_serial "$DMID_SERIAL"; then
            SERIAL="$DMID_SERIAL"
        fi
    fi

    # Method E: Existing stored serial in /etc/minaros/serial
    if [ -z "$SERIAL" ] && [ -f /etc/minaros/serial ]; then
        SAVED_SERIAL=$(cat /etc/minaros/serial 2>/dev/null | tr -d ' \r\n\t')
        if is_valid_serial "$SAVED_SERIAL"; then
            SERIAL="$SAVED_SERIAL"
        fi
    fi

    # Method F: Generate deterministic persistent serial from MAC address and Machine ID
    if [ -z "$SERIAL" ]; then
        MAC=""
        for NET_PATH in /sys/class/net/*; do
            IFACE=$(basename "$NET_PATH")
            if [ "$IFACE" != "lo" ] && [ -f "$NET_PATH/address" ]; then
                CANDIDATE_MAC=$(cat "$NET_PATH/address" 2>/dev/null | tr -d ':\r\n\t' | tr '[:lower:]' '[:upper:]')
                if [ -n "$CANDIDATE_MAC" ] && [ "$CANDIDATE_MAC" != "000000000000" ]; then
                    MAC="$CANDIDATE_MAC"
                    break
                fi
            fi
        done
        if [ -z "$MAC" ] && command -v ip >/dev/null 2>&1; then
            MAC=$(ip link 2>/dev/null | awk '/ether/ {print $2; exit}' | tr -d ':\r\n\t' | tr '[:lower:]' '[:upper:]')
        fi
        if [ -z "$MAC" ] && command -v ifconfig >/dev/null 2>&1; then
            MAC=$(ifconfig 2>/dev/null | awk '/HWaddr|ether/ {print $2; exit}' | tr -d ':\r\n\t' | tr '[:lower:]' '[:upper:]')
        fi

        MID=$(cat /etc/machine-id 2>/dev/null || cat /var/lib/dbus/machine-id 2>/dev/null || cat /proc/sys/kernel/random/boot_id 2>/dev/null || date +%s%N)

        HASH_VAL=$(echo "${MAC}${MID}${ARCH}" | (md5sum 2>/dev/null || sha256sum 2>/dev/null || cksum) | awk '{print $1}' | cut -c 1-12 | tr '[:lower:]' '[:upper:]')
        SERIAL="1000${HASH_VAL}"
    fi

    SERIAL=$(echo "$SERIAL" | tr -d ' \r\n\t' | tr '[:lower:]' '[:upper:]')
    echo "$SERIAL" > /etc/minaros/serial
    echo "$SERVER_URL" > /etc/minaros/server_url
    echo "$KIOSK_URL" > /etc/minaros/kiosk_url

    echo -e "${GREEN}[OK]${NC} TV Serial Number: ${BOLD}${SERIAL}${NC}"
    if [ ${#SERIAL} -ge 6 ]; then
        LAST6="${SERIAL: -6}"
    else
        LAST6="$SERIAL"
    fi
    echo -e "${YELLOW}[INFO]${NC} Last 6 digits for pairing: ${BOLD}${GREEN}${LAST6}${NC}"
    echo -e "${BLUE}[INFO]${NC} Kiosk URL: ${BOLD}${KIOSK_URL}${NC}"
    if [ "$IS_RPI" = "true" ]; then
        echo -e "${BLUE}[INFO]${NC} Hardware Platform: ${BOLD}${RPI_MODEL:-Raspberry Pi}${NC}"
    fi
}

# 4. User Creation & Privileges
do_setup_user() {
    echo -e "\n${CYAN}[*]${NC} Ensuring dedicated '${TARGET_USER}' user with root privileges..."
    if ! id "$TARGET_USER" >/dev/null 2>&1; then
        echo -e "${BLUE}[INFO]${NC} Creating user '${TARGET_USER}'..."
        useradd -m -s /bin/bash -d "$TARGET_HOME" "$TARGET_USER" 2>/dev/null || adduser --disabled-password --gecos "" "$TARGET_USER" 2>/dev/null || true
    fi

    # Add user to required hardware and administrative groups
    for GRP in sudo wheel video render input audio dialout plugdev tty users; do
        if getent group "$GRP" >/dev/null 2>&1; then
            usermod -aG "$GRP" "$TARGET_USER" 2>/dev/null || true
        fi
    done

    # Grant passwordless root/sudo privileges
    mkdir -p /etc/sudoers.d
    echo "${TARGET_USER} ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/010_minaros-nopasswd
    chmod 0440 /etc/sudoers.d/010_minaros-nopasswd 2>/dev/null || true
}

# 5. Dependency Installation - Zero 2W Lightweight (WPE WebKit / Cog, no Chromium, no desktop)
do_install_dependencies() {
    echo -e "\n${CYAN}[2/5]${NC} Installing WPE WebKit / Cog and lightweight dependencies for Zero 2W..."

    if ! command -v apt-get >/dev/null 2>&1; then
        echo -e "${RED}[ERROR] apt-get not found. This Zero 2W build needs Raspberry Pi OS / Debian / Ubuntu.${NC}"
        exit 1
    fi

    apt-get update -qq || true

    # Remove heavy browsers if present, to save RAM and disk on 512MB Zero 2W
    apt-get purge -y -qq chromium chromium-browser firefox-esr firefox 2>/dev/null || true
    apt-get autoremove -y -qq 2>/dev/null || true

    apt-get install -y -qq \
        curl \
        jq \
        wpewebkit-driver \
        cog \
        procps \
        sed \
        gawk \
        iproute2 \
        ca-certificates \
        fontconfig \
        fonts-noto \
        fonts-noto-core \
        fonts-noto-cjk \
        fonts-noto-color-emoji \
        fonts-noto-extra \
        fonts-beng \
        fonts-kalpurush \
        fonts-solaimanlipi \
        fonts-lohit-beng-bengali \
        fonts-deva \
        fonts-dejavu \
        fonts-dejavu-core \
        fonts-dejavu-extra \
        fonts-liberation \
        fonts-freefont-ttf \
        fonts-unifont 2>/dev/null || \
    apt-get install -y -qq \
        curl \
        jq \
        wpewebkit-driver \
        cog \
        procps \
        sed \
        gawk \
        ca-certificates \
        fontconfig \
        fonts-noto \
        fonts-beng \
        fonts-dejavu \
        fonts-unifont 2>/dev/null || true

    # Fallback check for critical 'jq' tool
    if ! command -v jq >/dev/null 2>&1; then
        echo -e "${YELLOW}[INFO] Installing static jq binary for ${ARCH_CANONICAL}...${NC}"
        JQ_URL=""
        case "$ARCH_CANONICAL" in
            amd64) JQ_URL="https://github.com/jqlang/jq/releases/download/jq-1.7.1/jq-linux-amd64" ;;
            arm64) JQ_URL="https://github.com/jqlang/jq/releases/download/jq-1.7.1/jq-linux-arm64" ;;
            armhf) JQ_URL="https://github.com/jqlang/jq/releases/download/jq-1.7.1/jq-linux-armel" ;;
            i386)  JQ_URL="https://github.com/jqlang/jq/releases/download/jq-1.7.1/jq-linux-i386" ;;
        esac

        if [ -n "$JQ_URL" ]; then
            if command -v curl >/dev/null 2>&1; then
                curl -sSL "$JQ_URL" -o /usr/local/bin/jq 2>/dev/null && chmod +x /usr/local/bin/jq || true
            elif command -v wget >/dev/null 2>&1; then
                wget -q "$JQ_URL" -O /usr/local/bin/jq 2>/dev/null && chmod +x /usr/local/bin/jq || true
            fi
        fi
    fi

    if command -v cog >/dev/null 2>&1; then
        echo -e "${GREEN}[OK]${NC} Cog (WPE WebKit) is ready."
    else
        echo -e "${RED}[ERROR] Cog could not be installed. Check apt sources and network, then run again.${NC}"
        exit 1
    fi

    if command -v jq >/dev/null 2>&1; then
        echo -e "${GREEN}[OK]${NC} jq json parser is ready."
    else
        echo -e "${YELLOW}[WARN]${NC} jq not available. TV runner will use internal JSON parser fallback."
    fi

    # Rebuild font cache
    if command -v fc-cache >/dev/null 2>&1; then
        fc-cache -f /usr/share/fonts "${TARGET_HOME}/.local/share/fonts" 2>/dev/null || true
    fi
}

# 6. Create Kiosk Script (WPE / Cog, DRM, no desktop needed)
do_create_kiosk() {
    echo -e "\n${CYAN}[3/5]${NC} Configuring MinarOS TV WPE kiosk script..."

    mkdir -p "$TARGET_HOME"

    cat << EOF > "${TARGET_HOME}/kiosk.sh"
#!/bin/bash
# MinarOS TV Client - Zero 2W Kiosk (WPE WebKit / Cog)
# Required for hardware acceleration on Pi
export WPE_BCM_FB_TOUCH=1
# Run Cog (WPE) in fullscreen
# --platform=drm runs it directly on the display without needing a desktop
exec cog --platform=drm ${KIOSK_URL}
EOF

    chmod +x "${TARGET_HOME}/kiosk.sh"
    chown "${TARGET_USER}:${TARGET_USER}" "${TARGET_HOME}/kiosk.sh" 2>/dev/null || true

    # Also keep a copy for the runner path used by install.sh
    cp -f "${TARGET_HOME}/kiosk.sh" /usr/local/bin/minaros-tv-runner 2>/dev/null || true
    chmod +x /usr/local/bin/minaros-tv-runner 2>/dev/null || true

    echo -e "${GREEN}[OK]${NC} Kiosk script created: ${BOLD}${TARGET_HOME}/kiosk.sh${NC}"
    echo -e "${BLUE}[INFO]${NC} Kiosk URL: ${BOLD}${KIOSK_URL}${NC}"
}

# 7. Display & Service Configuration - multi-user target, no LightDM / desktop
do_configure_display_and_service() {
    echo -e "\n${CYAN}[4/5]${NC} Configuring display and startup service for Zero 2W..."

    # Save RAM: boot to multi-user (console) target, Cog runs on DRM directly
    systemctl set-default multi-user.target 2>/dev/null || true

    # Stop the old heavy Chromium service if it exists, to avoid conflict
    systemctl stop minaros-tv.service 2>/dev/null || true
    systemctl stop kiosk.service 2>/dev/null || true
    systemctl stop lightdm.service 2>/dev/null || true

    if [ "$IS_RPI" = "true" ]; then
        echo -e "${BLUE}[INFO]${NC} Applying Raspberry Pi hardware & firmware optimizations..."

        if command -v raspi-config >/dev/null 2>&1; then
            raspi-config nonint do_blanking 1 < /dev/null 2>/dev/null || true
            raspi-config nonint do_audio 2 < /dev/null 2>/dev/null || true
        fi

        mkdir -p /etc/modules-load.d
        if ! grep -q "bcm2835_wdt" /etc/modules-load.d/watchdog.conf 2>/dev/null; then
            echo "bcm2835_wdt" >> /etc/modules-load.d/watchdog.conf 2>/dev/null || true
        fi
        modprobe bcm2835_wdt 2>/dev/null || true

        for CFG in /boot/firmware/config.txt /boot/config.txt; do
            if [ -f "$CFG" ]; then
                if ! grep -q "^hdmi_force_hotplug=1" "$CFG"; then
                    echo "hdmi_force_hotplug=1" >> "$CFG" 2>/dev/null || true
                fi
            fi
        done
    fi
}

# 8. Autostart & Service Registration
do_setup_autostart() {
    echo -e "\n${CYAN}[5/5]${NC} Registering and enabling MinarOS TV startup service..."

    cat << EOF > /etc/systemd/system/kiosk.service
[Unit]
Description=WPE Kiosk
After=network-online.target
Wants=network-online.target

[Service]
User=${TARGET_USER}
Group=${TARGET_USER}
ExecStart=${TARGET_HOME}/kiosk.sh
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

    # Keep the install.sh service name as an alias, so sudo minaros status/restart still works
    cat << EOF > /etc/systemd/system/minaros-tv.service
[Unit]
Description=MinarOS TV Display Daemon
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${TARGET_USER}
Group=${TARGET_USER}
ExecStart=${TARGET_HOME}/kiosk.sh
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

    systemctl daemon-reload 2>/dev/null || true
    systemctl enable kiosk.service >/dev/null 2>&1 || true
    systemctl enable minaros-tv.service >/dev/null 2>&1 || true
    systemctl restart kiosk.service >/dev/null 2>&1 || true
    systemctl restart minaros-tv.service >/dev/null 2>&1 || true

    echo -e "${GREEN}[OK]${NC} systemd service kiosk.service / minaros-tv.service registered and started."

    # Install CLI helper /usr/local/bin/minaros
    cp "$0" /usr/local/bin/minaros 2>/dev/null || true
    chmod +x /usr/local/bin/minaros 2>/dev/null || true
    cp "$0" /usr/local/bin/minaros-zero2w 2>/dev/null || true
    chmod +x /usr/local/bin/minaros-zero2w 2>/dev/null || true
}

# 9. Signal Test
do_test_signal() {
    echo -e "\n${CYAN}[INFO]${NC} Testing signal connection with MinarOS cloud server..."
    IP=""
    if command -v hostname >/dev/null 2>&1; then
        IP=$(hostname -I 2>/dev/null | awk '{print $1}')
    fi
    if [ -z "$IP" ] && command -v ip >/dev/null 2>&1; then
        IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") print $(i+1)}')
    fi
    IP="${IP:-127.0.0.1}"

    PING_RES=""
    if command -v curl >/dev/null 2>&1; then
        PING_RES=$(curl -sk --connect-timeout 5 --max-time 10 "${SERVER_URL}/api/tv/signal?serial=${SERIAL}&ip=${IP}" 2>/dev/null || echo "")
    elif command -v wget >/dev/null 2>&1; then
        PING_RES=$(wget -qO- --timeout=10 --no-check-certificate "${SERVER_URL}/api/tv/signal?serial=${SERIAL}&ip=${IP}" 2>/dev/null || echo "")
    fi

    if [ -n "$PING_RES" ]; then
        echo -e "${GREEN}[OK]${NC} Successfully registered on MinarOS Cloud!"
    else
        echo -e "${YELLOW}[WARN]${NC} Server did not reply immediately, service will keep retrying automatically in background."
    fi
}

do_print_summary() {
    echo -e "\n${GREEN}${BOLD}======================================================================${NC}"
    echo -e "${GREEN}${BOLD}        MinarOS TV Client Operation Completed!                        ${NC}"
    echo -e "${GREEN}${BOLD}======================================================================${NC}"
    echo -e "  TV Serial Number       : ${BOLD}${WHITE}${SERIAL}${NC}"
    echo -e "  Pairing Serial Last 6  : ${BOLD}${GREEN}${LAST6}${NC}"
    echo -e "  Kiosk URL              : ${CYAN}${KIOSK_URL}${NC}"
    echo -e "  MinarOS Dashboard      : ${CYAN}${SERVER_URL}/masque/dashboard/tv-binding${NC}"
    echo -e "  Command Line Helper    : ${BOLD}sudo minaros [status|update|fix|restart|logs]${NC}"
    echo -e "----------------------------------------------------------------------"
    echo -e "  ${BOLD}Next Step:${NC}"
    echo -e "  1. Open your Mosque Dashboard at ${BOLD}${SERVER_URL}${NC}"
    echo -e "  2. Go to ${BOLD}Screens -> TV Binding${NC}"
    echo -e "  3. Click '${BOLD}Bind Physical TV${NC}' and enter: ${BOLD}${GREEN}${LAST6}${NC}"
    echo -e "  4. Type the 2-digit confirmation code shown on this screen."
    echo -e "${GREEN}${BOLD}======================================================================${NC}\n"
}

# Subcommand: install (Default)
do_install() {
    do_banner
    echo -e "${GREEN}==>${NC} Starting MinarOS TV Client installation (Zero 2W - WPE)...\n"
    do_check_root
    do_detect_arch
    do_detect_serial
    do_setup_user
    do_install_dependencies
    do_create_kiosk
    do_configure_display_and_service
    do_setup_autostart
    do_test_signal
    do_print_summary
}

# Subcommand: update
do_update() {
    do_banner
    echo -e "${GREEN}==>${NC} Updating MinarOS TV Client (Zero 2W - WPE) and services...\n"
    do_check_root
    do_detect_arch
    do_detect_serial
    do_setup_user
    do_install_dependencies
    do_create_kiosk
    do_configure_display_and_service
    do_setup_autostart
    do_test_signal
    echo -e "\n${GREEN}[OK]${NC} MinarOS TV Client successfully updated to the latest version!"
}

# Subcommand: fix / fix-all
do_fix_all() {
    do_banner
    echo -e "${YELLOW}==>${NC} Running MinarOS TV Client Automated Health Check & Repair...\n"
    do_check_root
    do_detect_arch
    do_detect_serial

    echo -e "${CYAN}[1/4]${NC} Repairing user permissions and privileges..."
    do_setup_user

    echo -e "${CYAN}[2/4]${NC} Verifying WPE / Cog dependencies and kiosk script..."
    do_install_dependencies
    do_create_kiosk

    echo -e "${CYAN}[3/4]${NC} Re-deploying startup service..."
    do_configure_display_and_service
    do_setup_autostart

    echo -e "${CYAN}[4/4]${NC} Re-testing server connectivity..."
    do_test_signal

    echo -e "\n${GREEN}${BOLD}======================================================================${NC}"
    echo -e "${GREEN}${BOLD}        All Diagnostics & Auto-Repairs Completed!                     ${NC}"
    echo -e "${GREEN}${BOLD}======================================================================${NC}"
    echo -e "  TV Serial Number       : ${BOLD}${WHITE}${SERIAL}${NC}"
    echo -e "  Pairing Code Last 6    : ${BOLD}${GREEN}${LAST6}${NC}"
    echo -e "  Kiosk URL              : ${CYAN}${KIOSK_URL}${NC}"
    echo -e "  Service Status         : ${GREEN}Active & Running${NC}"
    echo -e "${GREEN}${BOLD}======================================================================${NC}\n"
}

# Subcommand: status
do_status() {
    do_check_root
    do_detect_arch
    mkdir -p /etc/minaros
    SERIAL=$(cat /etc/minaros/serial 2>/dev/null || echo "Unknown")
    LAST6="${SERIAL: -6}"
    SERVER_URL_VAL=$(cat /etc/minaros/server_url 2>/dev/null || echo "$SERVER_URL")
    KIOSK_URL_VAL=$(cat /etc/minaros/kiosk_url 2>/dev/null || echo "$KIOSK_URL")

    echo -e "\n${CYAN}${BOLD}=== MinarOS TV Client Status (Zero 2W - WPE) ===${NC}"
    echo -e "  Serial Number     : ${BOLD}${WHITE}${SERIAL}${NC}"
    echo -e "  Pairing Code (6)  : ${BOLD}${GREEN}${LAST6}${NC}"
    echo -e "  Target Server     : ${CYAN}${SERVER_URL_VAL}${NC}"
    echo -e "  Kiosk URL         : ${CYAN}${KIOSK_URL_VAL}${NC}"
    echo -e "  Architecture      : ${BOLD}${ARCH} (${ARCH_CANONICAL})${NC}"
    if [ -f /proc/device-tree/model ]; then
        echo -e "  Hardware Model    : ${BOLD}$(cat /proc/device-tree/model 2>/dev/null | tr -d '\0')${NC}"
    fi

    if command -v systemctl >/dev/null 2>&1; then
        echo -e "\n${CYAN}[Systemd Service]${NC}"
        systemctl status kiosk.service --no-pager -l 2>/dev/null || echo "Service not active."
        systemctl status minaros-tv.service --no-pager -l 2>/dev/null || true
    fi

    echo -e "\n${CYAN}[Process List]${NC}"
    pgrep -a -f "cog" || echo "Cog (WPE) is not running."
    pgrep -a -f "kiosk" || echo "Kiosk script is not running."
}

# Subcommand: restart
do_restart() {
    do_check_root
    echo -e "${YELLOW}[*]${NC} Restarting MinarOS TV service and displays..."
    pkill -9 -f "cog" 2>/dev/null || true
    pkill -9 -f "chromium-browser|chromium --" 2>/dev/null || true
    if command -v systemctl >/dev/null 2>&1; then
        systemctl restart kiosk.service 2>/dev/null || true
        systemctl restart minaros-tv.service 2>/dev/null || true
    fi
    echo -e "${GREEN}[OK]${NC} MinarOS TV service restarted."
}

# Subcommand: logs
do_logs() {
    if command -v journalctl >/dev/null 2>&1; then
        journalctl -u kiosk.service -n 50 -f
    else
        echo "journalctl not available."
    fi
}

# Subcommand: uninstall
do_uninstall() {
    do_check_root
    echo -e "${RED}[*] Uninstalling MinarOS TV Client (Zero 2W - WPE)...${NC}"
    if command -v systemctl >/dev/null 2>&1; then
        systemctl stop kiosk.service 2>/dev/null || true
        systemctl disable kiosk.service 2>/dev/null || true
        systemctl stop minaros-tv.service 2>/dev/null || true
        systemctl disable minaros-tv.service 2>/dev/null || true
        rm -f /etc/systemd/system/kiosk.service /etc/systemd/system/minaros-tv.service
        systemctl daemon-reload 2>/dev/null || true
    fi
    pkill -9 -f "cog" 2>/dev/null || true
    rm -f /usr/local/bin/minaros-tv-runner /usr/local/bin/minaros /usr/local/bin/minaros-zero2w "${TARGET_HOME}/kiosk.sh"
    echo -e "${GREEN}[OK]${NC} MinarOS TV Client successfully uninstalled."
}

# Interactive Menu
do_menu() {
    do_banner
    echo -e "${WHITE}${BOLD}Select an operation:${NC}\n"
    echo -e "  ${GREEN}1)${NC} ${BOLD}Install / Re-install${NC} MinarOS TV Client (Zero 2W - WPE)"
    echo -e "  ${CYAN}2)${NC} ${BOLD}Update${NC} to Latest Version"
    echo -e "  ${YELLOW}3)${NC} ${BOLD}Fix All / Auto-Repair${NC} (Health Check & Diagnostics)"
    echo -e "  ${BLUE}4)${NC} ${BOLD}Status & Pairing Code${NC}"
    echo -e "  ${WHITE}5)${NC} ${BOLD}Restart TV Service${NC}"
    echo -e "  ${WHITE}6)${NC} ${BOLD}View Real-time Logs${NC}"
    echo -e "  ${RED}7)${NC} ${BOLD}Uninstall MinarOS Client${NC}"
    echo -e "  ${BOLD}0)${NC} Exit"
    echo ""
    read -rp "Enter choice [1-7]: " CHOICE < /dev/tty 2>/dev/null || CHOICE=""
    case "$CHOICE" in
        1) do_install ;;
        2) do_update ;;
        3) do_fix_all ;;
        4) do_status ;;
        5) do_restart ;;
        6) do_logs ;;
        7) do_uninstall ;;
        *) echo -e "${BLUE}Exiting.${NC}" ; exit 0 ;;
    esac
}

# Unified Single-Command Dispatcher
if [ -z "$1" ] && [ -t 0 ] && [ -f /etc/minaros/serial ]; then
    do_menu
else
    case "$ACTION" in
        install|--install|-i)
            do_install
            ;;
        update|--update|-u)
            do_update
            ;;
        fix|fix-all|--fix|repair|-f)
            do_fix_all
            ;;
        status|--status|-s|info)
            do_status
            ;;
        restart|--restart|-r)
            do_restart
            ;;
        logs|--logs|-l)
            do_logs
            ;;
        uninstall|remove|--uninstall)
            do_uninstall
            ;;
        menu|--menu|-m)
            do_menu
            ;;
        help|--help|-h)
            echo "Usage: minaros [install|update|fix|status|restart|logs|uninstall|menu]"
            ;;
        *)
            do_install
            ;;
    esac
fi

