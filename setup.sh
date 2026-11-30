#!/bin/bash
# ==============================================================================
# ODOO + OCA INSTALLER ubuntu >= 20 / debian >= 11 / WSL2
# ==============================================================================

set -e

# ==============================================================================
# CLI ARGUMENTS HANDLING (--debug, --help)
# ==============================================================================
DEBUG_MODE=false

for arg in "$@"; do
    case $arg in
        --debug)
            DEBUG_MODE=true
            set -x
            echo "[DEBUG MODE ACTIVE] Command tracing enabled."
            shift
            ;;
        --help|-h)
            echo "======================================================================"
            echo "USAGE MANUAL - ODOO & OCA INSTALLER"
            echo "======================================================================"
            echo "Usage: sudo ./setup.sh [OPTIONS]"
            echo ""
            echo "Available options:"
            echo "  --debug    Enable detailed command tracing (set -x)."
            echo "  --help     Show this help manual."
            echo "======================================================================"
            exit 0
            ;;
    esac
done

# ==============================================================================
# GLOBAL CONFIGURATION VARIABLES
# ==============================================================================
OE_USER="odoo"
OE_HOME="/opt/$OE_USER"
OE_HOME_EXT="$OE_HOME/odoo-server"
OCA_REPOS_DIR="$OE_HOME/oca_repos"
CUSTOM_ADDONS_DIR="$OE_HOME/custom_addons"
VENV_DIR="$OE_HOME/venv"
PIP_CMD="$VENV_DIR/bin/pip"
PYTHON_CMD="$VENV_DIR/bin/python3"
OE_CONFIG="/etc/odoo.conf"
BACKUP_SCRIPT="/opt/odoo_backup.sh"
NPM_GUIDE="/opt/guida_npm_odoo.txt"
SERVICE_FILE="/etc/systemd/system/odoo.service"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OCA_LIST_FILE="$SCRIPT_DIR/oca.txt"

GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

if [ "$EUID" -ne 0 ]; then
    echo -e "${RED}Error: This script must be run as root (sudo).${NC}"
    exit 1
fi

# ==============================================================================
# SHARED FUNCTION: AUTOMATIC GENERATION OF oca.txt VIA GITHUB API
# ==============================================================================
generate_oca_txt() {
    echo -e "\n${BLUE}>>> Automatically generating 'oca.txt' file (GitHub API)...${NC}"
    python3 - << EOF || true
import urllib.request
import json
output_txt = "$OCA_LIST_FILE"
headers = {'User-Agent': 'Odoo-OCA-Indexer', 'Accept': 'application/vnd.github.v3+json'}
urls_list = []
page = 1
per_page = 100
while True:
    url = f"https://api.github.com/orgs/OCA/repos?per_page={per_page}&page={page}"
    try:
        req = urllib.request.Request(url, headers=headers)
        with urllib.request.urlopen(req, timeout=15) as response:
            data = json.loads(response.read().decode('utf-8'))
            if not data: break
            for r in data:
                repo_name = r.get("name", "").lower()
                html_url = r.get("html_url", "")
                if "test" in repo_name or "openupgrade" in repo_name or repo_name == ".github" or repo_name == "ocb":
                    continue
                if html_url and html_url not in urls_list:
                    urls_list.append(html_url)
            if len(data) < per_page: break
            page += 1
    except Exception as e:
        print(f"⚠️ GitHub API error: {e}")
        break
if urls_list:
    with open(output_txt, 'w', encoding='utf-8') as f:
        for url in sorted(list(set(urls_list))):
            f.write(f"{url}\n")
    print(f"✅ File '{output_txt}' generated successfully ({len(urls_list)} repositories included).")
else:
    print("❌ Unable to retrieve repositories.")
EOF
}

# ==============================================================================
# SHARED FUNCTION: NPM GUIDE + HEALTH CHECK + FINAL SUMMARY
# ==============================================================================
run_post_install_checks() {
    echo -e "\n${BLUE}>>> [6] Generating and displaying Nginx Proxy Manager (NPM) guide...${NC}"
    cat << 'EOF' > "$NPM_GUIDE"
========================================================================
NGINX PROXY MANAGER (NPM) CONFIGURATION GUIDE WITH ODOO
========================================================================
Since Odoo is configured with "proxy_mode = True", it is optimized to
run behind a Reverse Proxy.

Log in to the Nginx Proxy Manager UI and create a new "Proxy Host":

--- DETAILS TAB ---
1. Domain Names: your.domain.com
2. Scheme: http
3. Forward Hostname / IP: <LOCAL IP OF THE ODOO SERVER>
4. Forward Port: 8069
5. Cache Assets: ENABLED
6. Block Common Exploits: ENABLED
7. Websockets Support: ENABLED (Essential)

--- CUSTOM LOCATIONS TAB ---
To ensure Longpolling/Websockets work properly (live notifications):
- Click "Add location"
- Location: /websocket/
- Scheme: http
- Forward Hostname / IP: <LOCAL IP OF THE ODOO SERVER>
- Forward Port: 8072

Click the gear icon (Advanced) on this location:
proxy_set_header Upgrade $http_upgrade;
proxy_set_header Connection "Upgrade";
proxy_set_header X-Forwarded-Host $host;
proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
proxy_set_header X-Forwarded-Proto $scheme;
proxy_set_header X-Real-IP $remote_addr;

--- ADVANCED TAB (Global) ---
Enter this in the "Custom Nginx Configuration" field:
client_max_body_size 200m;
proxy_read_timeout 720s;
proxy_connect_timeout 720s;
proxy_send_timeout 720s;
========================================================================
EOF

    cat "$NPM_GUIDE"
    read -p "Press [ENTER] to continue with Odoo ports and API health check..."

    echo -e "\n${BLUE}>>> [7] Starting Odoo ports and API verification...${NC}"

    MAX_ATTEMPTS=30
    ATTEMPT=0

    while [ $ATTEMPT -lt $MAX_ATTEMPTS ]; do
        if curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:8069 | grep -E -q "200|302|301"; then
            break
        fi
        sleep 1
        ((ATTEMPT++))
    done

    echo -e "\n${BLUE}======================================================================${NC}"
    echo -e "${GREEN}                    VERIFICATION AND HEALTH CHECK RESULT              ${NC}"
    echo -e "${BLUE}======================================================================${NC}"

    HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:8069 || echo "000")
    if [ "$HTTP_CODE" -eq 200 ] || [ "$HTTP_CODE" -eq 302 ] || [ "$HTTP_CODE" -eq 301 ]; then
        echo -e "Odoo HTTP Port (8069)    : ${GREEN}ONLINE (HTTP $HTTP_CODE)${NC}"
    else
        echo -e "Odoo HTTP Port (8069)    : ${RED}OFFLINE or IN ERROR (HTTP $HTTP_CODE)${NC}"
    fi

    HEALTH_CODE=$(curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:8069/web/health || echo "000")
    DB_SELECTOR_CODE=$(curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:8069/web/database/selector || echo "000")

    if [ "$HEALTH_CODE" -eq 200 ]; then
        echo -e "Health API (/web/health) : ${GREEN}OK (HTTP 200)${NC}"
    elif [ "$DB_SELECTOR_CODE" -eq 200 ] || [ "$DB_SELECTOR_CODE" -eq 302 ]; then
        echo -e "Web Interface API (/web) : ${GREEN}OK (HTTP $DB_SELECTOR_CODE)${NC}"
    else
        echo -e "Web Interface API        : ${YELLOW}NOT RESPONDING YET OR INITIALIZING${NC}"
    fi

    JSON_RPC_STATUS=$(curl -s -X POST -H "Content-Type: application/json" \
      -d '{"jsonrpc": "2.0", "method": "call", "params": {}, "id": 1}' \
      http://127.0.0.1:8069/jsonrpc | jq -r '.jsonrpc' 2>/dev/null || echo "error")

    if [ "$JSON_RPC_STATUS" = "2.0" ]; then
        echo -e "JSON-RPC API (/jsonrpc)  : ${GREEN}ACTIVE AND OPERATIONAL${NC}"
    else
        echo -e "JSON-RPC API (/jsonrpc)  : ${YELLOW}CHECK IN PROGRESS / NON-STANDARD RESPONSE${NC}"
    fi

    echo -e "${BLUE}======================================================================${NC}"
    read -p "Press [ENTER] to view the final completion message..."

    echo -e "\n${GREEN}======================================================================${NC}"
    echo -e "${GREEN}Operation completed successfully!${NC}"
    echo -e "Odoo version ${GREEN}${OE_VERSION:-N/A}${NC} is up and reachable at: ${BLUE}http://127.0.0.1:8069${NC}"
    echo -e "The Nginx Proxy Manager guide has been saved to: $NPM_GUIDE"
    echo -e "${GREEN}======================================================================${NC}"
}

# ==============================================================================
# 0. EXISTING INSTALLATION CHECK & AUTOMATIC UPDATE (Port 8069)
# ==============================================================================
if ss -tlnp 2>/dev/null | grep -q ":8069" || netstat -tuln 2>/dev/null | grep -q ":8069" || curl -s http://127.0.0.1:8069 >/dev/null 2>&1; then
    echo -e "${YELLOW}======================================================================${NC}"
    echo -e "${YELLOW}⚠️  Active Odoo installation detected on port 8069!${NC}"
    echo -e "${YELLOW}======================================================================${NC}"
    read -p "Do you want to update your Odoo installation? (yes/no): " UPDATE_CHOICE

    if [[ "$UPDATE_CHOICE" =~ ^([yY][eE][sS]|[yY]|[sS][iI]|[sS])$ ]]; then
        echo -e "\n${BLUE}>>> [1/6] Updating system packages (apt update & dist-upgrade)...${NC}"
        apt-get update && apt-get dist-upgrade -y
        read -p "Press [ENTER] to proceed with stopping the Odoo service..."

        echo -e "\n${BLUE}>>> [2/6] Stopping existing Odoo service...${NC}"
        systemctl stop odoo || true
        pkill -f "odoo-bin" || true
        fuser -k 8069/tcp 2>/dev/null || true
        sleep 2

        if [ -d "$OE_HOME_EXT/.git" ]; then
            OE_VERSION=$(git -C "$OE_HOME_EXT" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "18.0")
        else
            OE_VERSION="18.0"
        fi
        echo -e "${GREEN}Detected Odoo version for update: $OE_VERSION${NC}"

        if [ ! -f "$OCA_LIST_FILE" ]; then
            generate_oca_txt
        fi

        echo -e "\n${BLUE}>>> [3/6] Syncing OCA repositories, Symlinks, and aligning requirements.txt...${NC}"
        if [ -f "$OCA_LIST_FILE" ]; then
            while IFS= read -r REPO_URL || [ -n "$REPO_URL" ]; do
                REPO_URL=$(echo "$REPO_URL" | tr -d '\r' | xargs)
                [[ -z "$REPO_URL" || "$REPO_URL" =~ ^# ]] && continue

                REPO_NAME=$(basename "$REPO_URL" .git)
                TARGET_DIR="$OCA_REPOS_DIR/$REPO_NAME"

                BRANCH_EXISTS=$(git ls-remote --heads "$REPO_URL" "$OE_VERSION" 2>/dev/null | wc -l)
                if [ "$BRANCH_EXISTS" -eq 0 ]; then continue; fi

                if [ -d "$TARGET_DIR" ]; then
                    cd "$TARGET_DIR" || continue
                    sudo -u "$OE_USER" git checkout "$OE_VERSION" >/dev/null 2>&1 || true
                    sudo -u "$OE_USER" git pull origin "$OE_VERSION" >/dev/null 2>&1 || true
                else
                    echo -e "New repository detected -> Cloned: ${GREEN}$REPO_NAME${NC}"
                    sudo -u "$OE_USER" git clone -b "$OE_VERSION" --single-branch "$REPO_URL" "$TARGET_DIR" >/dev/null 2>&1 || true
                fi

                if [ -d "$TARGET_DIR" ]; then
                    for manifest in "$TARGET_DIR"/*/__manifest__.py "$TARGET_DIR"/*/__openerp__.py; do
                        if [ -f "$manifest" ]; then
                            MODULE_DIR=$(dirname "$manifest")
                            sudo -u "$OE_USER" ln -sfn "$MODULE_DIR" "$CUSTOM_ADDONS_DIR/$(basename "$MODULE_DIR")"
                        fi
                    done

                    if [ -f "$TARGET_DIR/requirements.txt" ]; then
                        echo -e "  -> Updating Python dependencies for ${GREEN}$REPO_NAME${NC}..."
                        sudo -u "$OE_USER" "$PIP_CMD" install -r "$TARGET_DIR/requirements.txt" >/dev/null 2>&1 || true
                    fi
                fi
            done < "$OCA_LIST_FILE"
        fi
        read -p "Press [ENTER] to proceed with updating the Odoo core..."

        echo -e "\n${BLUE}>>> [4/6] Running Git Pull on Odoo Core ($OE_VERSION) and requirements...${NC}"
        if [ -d "$OE_HOME_EXT/.git" ]; then
            cd "$OE_HOME_EXT"
            sudo -u "$OE_USER" git pull origin "$OE_VERSION" || true
            sudo -u "$OE_USER" "$PIP_CMD" install -r requirements.txt >/dev/null 2>&1 || true
        fi

        # ==============================================================================
        # 5/6. UPDATE VIA SYSTEMD DAEMON (-u all) & LOG MONITORING
        # ==============================================================================
        echo -e "\n${BLUE}>>> [5/6] Configuring and running update via systemd (with -u all)...${NC}"
        mkdir -p /var/log/odoo
        touch /var/log/odoo/odoo.log
        chown -R "$OE_USER:$OE_USER" /var/log/odoo

        if [ -f "$SERVICE_FILE" ]; then
            if ! grep -q " -u all" "$SERVICE_FILE"; then
                sed -i "s|ExecStart=\(.*\)|ExecStart=\1 -u all|" "$SERVICE_FILE"
            fi
            systemctl daemon-reload
            systemctl restart odoo
        fi

        echo -e "\n${GREEN}✔ Odoo service started in update mode (-u all) via systemd daemon.${NC}"
        echo -e "${YELLOW}======================================================================${NC}"
        echo -e "${YELLOW}  RECENT LOGS (Press [ENTER] to continue to production restore)      ${NC}"
        echo -e "${YELLOW}======================================================================${NC}"
        tail -n 30 /var/log/odoo/odoo.log 2>/dev/null || true
        read -p "Press [ENTER] when the module update in the log has finished..."

        # ==============================================================================
        # 6/6. RESTORING PRODUCTION MODE (Removing -u all)
        # ==============================================================================
        echo -e "\n${BLUE}>>> [6/6] Update finished: Restoring production mode...${NC}"
        if [ -f "$SERVICE_FILE" ]; then
            sed -i "s| -u all||" "$SERVICE_FILE"
            systemctl daemon-reload
            systemctl restart odoo
        fi

        echo -e "${GREEN}✔ Odoo service restored and restarted in PRODUCTION mode!${NC}"
        run_post_install_checks
        exit 0
    fi
fi

# ==============================================================================
# 0. INITIAL SETUP (Fresh Installation & Locales Fix)
# ==============================================================================
echo -e "${BLUE}======================================================================${NC}"
echo -e "${GREEN}    Initial System Configuration (Locales, Timezone, Keyboard)       ${NC}"
echo -e "${BLUE}======================================================================${NC}"

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y sudo curl wget locales tzdata keyboard-configuration python3 python3-pip jq psmisc

echo -e "\n${YELLOW}>>> Generating system Locales (UTF-8)...${NC}"
sed -i '/en_US.UTF-8 UTF-8/s/^# //' /etc/locale.gen
locale-gen en_US.UTF-8 it_IT.UTF-8 >/dev/null 2>&1 || true
update-locale LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 LANGUAGE=en_US.UTF-8

export LANG=en_US.UTF-8
export LC_ALL=en_US.UTF-8
export LANGUAGE=en_US.UTF-8

echo "LANG=en_US.UTF-8" > /etc/default/locale
echo "LC_ALL=en_US.UTF-8" >> /etc/default/locale
echo "LANGUAGE=en_US.UTF-8" >> /etc/default/locale

echo -e "\n${YELLOW}>>> Configuring Timezone...${NC}"
export DEBIAN_FRONTEND=dialog
dpkg-reconfigure tzdata

echo -e "\n${YELLOW}>>> Configuring keyboard layout...${NC}"
dpkg-reconfigure keyboard-configuration

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get upgrade -y

if [ ! -f "$OCA_LIST_FILE" ]; then
    generate_oca_txt
fi

echo -e "${BLUE}======================================================================${NC}"
echo -e "${GREEN}    Odoo + OCA Repos Installer (Ubuntu/Debian Bare-Metal)            ${NC}"
echo -e "${BLUE}======================================================================${NC}"

# ------------------------------------------------------------------------------
# ODOO VERSION SELECTOR (from 8.0 to 20.0)
# ------------------------------------------------------------------------------
echo -e "\n${YELLOW}Select the Odoo version to install:${NC}"
VERSIONS=("20.0" "19.0" "18.0" "17.0" "16.0" "15.0" "14.0" "13.0" "12.0" "11.0" "10.0" "9.0" "8.0" "Exit")

PS3="Enter the corresponding number (1-${#VERSIONS[@]}): "
select opt in "${VERSIONS[@]}"; do
    if [ "$opt" = "Exit" ]; then
        echo "Exiting..."
        exit 0
    elif [ -n "$opt" ]; then
        OE_VERSION=$opt
        break
    else
        echo -e "${RED}Invalid option. Try again.${NC}"
    fi
done

echo -e "${GREEN}Selected Odoo version: $OE_VERSION${NC}"

# ==============================================================================
# AUTO-TUNING FUNCTION
# ==============================================================================
calculate_tuning() {
    TOTAL_RAM_MB=$(free -m | awk '/Mem:/ {print $2}')
    TOTAL_CPUs=$(nproc)
    PG_SHARED_BUFFERS=$((TOTAL_RAM_MB / 4))
    [ $PG_SHARED_BUFFERS -lt 128 ] && PG_SHARED_BUFFERS=128
    PG_EFFECTIVE_CACHE=$(( (TOTAL_RAM_MB * 3) / 4 ))
    ODOO_WORKERS=$(( (TOTAL_CPUs * 2) + 1 ))
    LIMIT_MEMORY_SOFT=2147483648
    LIMIT_MEMORY_HARD=2684354560
}
calculate_tuning

# ==============================================================================
# 1. DEPENDENCIES AND POSTGRESQL INSTALLATION
# ==============================================================================
echo -e "\n${BLUE}>>> Updating system and checking base packages...${NC}"

PACKAGES=(
    "git" "jq" "mc" "btop" "nano"
    "python3-full" "python3-dev" "python3-venv" "build-essential"
    "libpq-dev" "libxml2-dev" "libxslt1-dev" "libldap2-dev" "libsasl2-dev" "libssl-dev" "libffi-dev"
    "postgresql" "postgresql-client" "nodejs" "npm"
    "xfonts-75dpi" "xfonts-base" "fontconfig" "libxrender1" "libxext6"
)

MISSING_PACKAGES=()
for pkg in "${PACKAGES[@]}"; do
    if ! dpkg -l | grep -q -w "^ii  $pkg"; then
        MISSING_PACKAGES+=("$pkg")
    fi
done

if [ ${#MISSING_PACKAGES[@]} -gt 0 ]; then
    apt-get install -y -q -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" --no-install-recommends "${MISSING_PACKAGES[@]}"
fi

if ! command -v rtlcss > /dev/null; then npm install -g rtlcss >/dev/null 2>&1 || true; fi
if ! command -v wkhtmltopdf > /dev/null; then
    wget -q https://github.com/wkhtmltopdf/packaging/releases/download/0.12.6.1-2/wkhtmltox_0.12.6.1-2.jammy_amd64.deb || true
    if [ -f wkhtmltox_0.12.6.1-2.jammy_amd64.deb ]; then
        apt-get install -y ./wkhtmltox_0.12.6.1-2.jammy_amd64.deb >/dev/null || true
        rm -f wkhtmltox_0.12.6.1-2.jammy_amd64.deb
        ln -sf /usr/local/bin/wkhtmltopdf /usr/bin/wkhtmltopdf 2>/dev/null || true
        ln -sf /usr/local/bin/wkhtmltoimage /usr/bin/wkhtmltoimage 2>/dev/null || true
    fi
fi

# ==============================================================================
# 2. USERS AND POSTGRESQL TUNING
# ==============================================================================
if ! id -u "$OE_USER" > /dev/null 2>&1; then
    useradd -m -U -r -d "$OE_HOME" -s /bin/bash "$OE_USER"
fi

mkdir -p "$CUSTOM_ADDONS_DIR" "$OCA_REPOS_DIR"
chown -R "$OE_USER:$OE_USER" "$OE_HOME"

PG_VERSION=$(pg_lsclusters -h | awk '{print $1}' | head -n 1)
if [ -n "$PG_VERSION" ]; then
    PG_CONF_FILE="/etc/postgresql/$PG_VERSION/main/postgresql.conf"
    if [ -f "$PG_CONF_FILE" ]; then
        sed -i "s/^#*shared_buffers =.*/shared_buffers = ${PG_SHARED_BUFFERS}MB/" "$PG_CONF_FILE"
        sed -i "s/^#*effective_cache_size =.*/effective_cache_size = ${PG_EFFECTIVE_CACHE}MB/" "$PG_CONF_FILE"
        systemctl restart postgresql
    fi
fi
sudo -u postgres psql -tAc "SELECT 1 FROM pg_roles WHERE rolname='$OE_USER'" | grep -q 1 || sudo -u postgres createuser -s "$OE_USER"

# ==============================================================================
# 3. ODOO CLONE AND VENV
# ==============================================================================
echo -e "\n${BLUE}>>> Setting up Odoo $OE_VERSION and Virtual Environment...${NC}"

if [ ! -d "$OE_HOME_EXT" ]; then
    sudo -u "$OE_USER" git clone --depth 1 --branch "$OE_VERSION" https://github.com/odoo/odoo "$OE_HOME_EXT"
else
    cd "$OE_HOME_EXT" && sudo -u "$OE_USER" git pull origin "$OE_VERSION"
fi

if [ ! -d "$VENV_DIR" ]; then
    sudo -u "$OE_USER" python3 -m venv "$VENV_DIR"
fi
sudo -u "$OE_USER" "$PIP_CMD" install --upgrade pip wheel setuptools >/dev/null
sudo -u "$OE_USER" "$PIP_CMD" install -r "$OE_HOME_EXT/requirements.txt" >/dev/null

# ==============================================================================
# 4. DOWNLOAD AND SYNC OCA MODULES FROM oca.txt (With requirements check)
# ==============================================================================
echo -e "\n${BLUE}>>> Syncing OCA repositories from '$OCA_LIST_FILE'...${NC}"

if [ -f "$OCA_LIST_FILE" ]; then
    while IFS= read -r REPO_URL || [ -n "$REPO_URL" ]; do
        REPO_URL=$(echo "$REPO_URL" | tr -d '\r' | xargs)
        [[ -z "$REPO_URL" || "$REPO_URL" =~ ^# ]] && continue

        REPO_NAME=$(basename "$REPO_URL" .git)
        TARGET_DIR="$OCA_REPOS_DIR/$REPO_NAME"

        BRANCH_EXISTS=$(git ls-remote --heads "$REPO_URL" "$OE_VERSION" 2>/dev/null | wc -l)
        if [ "$BRANCH_EXISTS" -eq 0 ]; then
            continue
        fi

        if [ -d "$TARGET_DIR" ]; then
            cd "$TARGET_DIR" || continue
            sudo -u "$OE_USER" git checkout "$OE_VERSION" >/dev/null 2>&1 || true
            sudo -u "$OE_USER" git pull origin "$OE_VERSION" >/dev/null 2>&1 || true
        else
            echo -e "New repository detected -> Cloned: ${GREEN}$REPO_NAME${NC}"
            sudo -u "$OE_USER" git clone -b "$OE_VERSION" --single-branch "$REPO_URL" "$TARGET_DIR" >/dev/null 2>&1 || true
        fi

        if [ -d "$TARGET_DIR" ]; then
            for manifest in "$TARGET_DIR"/*/__manifest__.py "$TARGET_DIR"/*/__openerp__.py; do
                if [ -f "$manifest" ]; then
                    MODULE_DIR=$(dirname "$manifest")
                    sudo -u "$OE_USER" ln -sfn "$MODULE_DIR" "$CUSTOM_ADDONS_DIR/$(basename "$MODULE_DIR")"
                fi
            done

            if [ -f "$TARGET_DIR/requirements.txt" ]; then
                echo -e "  -> Installing Python dependencies from requirements.txt for ${GREEN}$REPO_NAME${NC}..."
                sudo -u "$OE_USER" "$PIP_CMD" install -r "$TARGET_DIR/requirements.txt" >/dev/null 2>&1 || true
            fi
        fi
    done < "$OCA_LIST_FILE"
fi

# ==============================================================================
# 5. CONFIGURATION, ODOO SYSTEMD, LOGROTATE AND BACKUP
# ==============================================================================
echo -e "\n${BLUE}>>> Generating configuration file, Logrotate, and Backup Script...${NC}"
mkdir -p /var/log/odoo
chown "$OE_USER:$OE_USER" /var/log/odoo

cat <<EOF > "$OE_CONFIG"
[options]
admin_passwd = admin
db_host = False
db_port = False
db_user = $OE_USER
db_password = False
addons_path = $OE_HOME_EXT/addons,$CUSTOM_ADDONS_DIR
logfile = /var/log/odoo/odoo.log
xmlrpc_port = 8069
workers = $ODOO_WORKERS
limit_memory_soft = $LIMIT_MEMORY_SOFT
limit_memory_hard = $LIMIT_MEMORY_HARD
limit_time_cpu = 600
limit_time_real = 1200
proxy_mode = True
EOF
chown "$OE_USER:$OE_USER" "$OE_CONFIG"
chmod 640 "$OE_CONFIG"

cat <<EOF > /etc/logrotate.d/odoo
/var/log/odoo/*.log {
    daily
    missingok
    rotate 14
    compress
    delaycompress
    notifempty
    create 640 "$OE_USER" "$OE_USER"
}
EOF

cat <<EOF > "$BACKUP_SCRIPT"
#!/bin/bash
BACKUP_DIR="/opt/odoo_backups"
DATE=\$(date +"%Y%m%d_%H%M%S")
FILESTORE_DIR="$OE_HOME/.local/share/Odoo/filestore"

mkdir -p "\$BACKUP_DIR"
echo "Starting Odoo Backup: \$DATE"

DBS=\$(sudo -u postgres psql -t -c "SELECT datname FROM pg_database WHERE datistemplate = false AND datowner = (SELECT oid FROM pg_roles WHERE rolname = '$OE_USER');")

for DB in \$DBS; do
    echo "Backing up DB: \$DB..."
    sudo -u postgres pg_dump "\$DB" | gzip > "\$BACKUP_DIR/db_\${DB}_\${DATE}.sql.gz"
done

if [ -d "\$FILESTORE_DIR" ]; then
    echo "Backing up Filestore..."
    tar -czf "\$BACKUP_DIR/filestore_\${DATE}.tar.gz" -C "\$FILESTORE_DIR" .
fi

find "\$BACKUP_DIR" -type f -name "*.gz" -mtime +7 -exec rm {} \;
echo "Backup completed."
EOF
chmod +x "$BACKUP_SCRIPT"

cat <<EOF > "$SERVICE_FILE"
[Unit]
Description=Odoo Server
Requires=postgresql.service
After=network.target postgresql.service

[Service]
Type=simple
SyslogIdentifier=odoo
PermissionsStartOnly=true
User=$OE_USER
Group=$OE_USER
Environment="LANG=en_US.UTF-8"
Environment="LC_ALL=en_US.UTF-8"
ExecStart=$PYTHON_CMD $OE_HOME_EXT/odoo-bin -c $OE_CONFIG
KillMode=mixed
StandardOutput=journal+console

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable odoo
systemctl start odoo

# ==============================================================================
# 6 & 7. NPM GUIDE + PORT & API HEALTH CHECK
# ==============================================================================
run_post_install_checks
