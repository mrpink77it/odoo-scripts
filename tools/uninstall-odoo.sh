#!/bin/bash
# ==============================================================================
# ODOO UNINSTALLER (Removes everything installed by setup.sh)
# ==============================================================================

set -e

OE_USER="odoo"
OE_HOME="/opt/$OE_USER"
OE_CONFIG="/etc/odoo.conf"
SERVICE_FILE="/etc/systemd/system/odoo.service"
LOGROTATE_FILE="/etc/logrotate.d/odoo"
LOG_DIR="/var/log/odoo"
BACKUP_SCRIPT="/opt/odoo_backup.sh"
BACKUP_SCRIPT_ALT="/opt/scripts/odoo_backup.sh"
BACKUP_DIR="/opt/odoo_backups"
NPM_GUIDE="/opt/guida_npm_odoo.txt"

GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

if [ "$EUID" -ne 0 ]; then
    echo -e "${RED}Error: This script must be run as root (sudo).${NC}"
    exit 1
fi

echo -e "${RED}======================================================================${NC}"
echo -e "${RED}⚠️  WARNING: COMPLETE REMOVAL OF ODOO AND RELATED COMPONENTS          ${NC}"
echo -e "${RED}======================================================================${NC}"
echo "The following will be permanently removed:"
echo "  - Systemd service ($SERVICE_FILE) and running Odoo processes"
echo "  - Main directory $OE_HOME (core, venv, oca_repos, custom_addons, CybroAddons)"
echo "  - Configuration file ($OE_CONFIG), logs ($LOG_DIR), and logrotate rules"
echo "  - Backup script ($BACKUP_SCRIPT) and NPM guide ($NPM_GUIDE)"
echo "  - System user '$OE_USER' and PostgreSQL role '$OE_USER'"
echo ""
read -p "Are you sure you want to proceed? Type 'DELETE' to confirm: " CONFIRM

if [ "$CONFIRM" != "DELETE" ]; then
    echo -e "${YELLOW}Operation canceled. No changes were made.${NC}"
    exit 0
fi

# ==============================================================================
# 1. STOP AND REMOVE SYSTEMD SERVICE AND PROCESSES
# ==============================================================================
echo -e "\n${BLUE}>>> [1/5] Stopping and removing Odoo systemd service...${NC}"
if systemctl list-unit-files | grep -q "^odoo.service"; then
    systemctl stop odoo 2>/dev/null || true
    systemctl disable odoo 2>/dev/null || true
fi

pkill -f "odoo-bin" 2>/dev/null || true
fuser -k 8069/tcp 2>/dev/null || true
fuser -k 8072/tcp 2>/dev/null || true

if [ -f "$SERVICE_FILE" ]; then
    rm -f "$SERVICE_FILE"
    systemctl daemon-reload
    systemctl reset-failed 2>/dev/null || true
    echo -e "${GREEN}✔ Systemd service removed.${NC}"
fi

# ==============================================================================
# 2. POSTGRESQL DATABASE AND ODOO ROLE CLEANUP
# ==============================================================================
echo -e "\n${BLUE}>>> [2/5] Cleaning up PostgreSQL...${NC}"
if id -u postgres >/dev/null 2>&1 && systemctl is-active --quiet postgresql; then
    DBS=$(sudo -u postgres psql -tAc "SELECT datname FROM pg_database WHERE datistemplate = false AND datowner = (SELECT oid FROM pg_roles WHERE rolname = '$OE_USER');" 2>/dev/null || true)

    if [ -n "$DBS" ]; then
        echo -e "${YELLOW}Found the following databases owned by '$OE_USER':${NC}"
        echo "$DBS"
        read -p "Do you want to permanently DROP these databases as well? (yes/no): " DROP_DBS
        if [[ "$DROP_DBS" =~ ^([yY][eE][sS]|[yY])$ ]]; then
            for DB in $DBS; do
                echo "  -> Dropping database: $DB..."
                sudo -u postgres dropdb --if-exists "$DB"
            done
            echo -e "${GREEN}✔ Databases dropped.${NC}"
        else
            echo -e "${YELLOW}Databases preserved (the '$OE_USER' role cannot be removed while it still owns DBs).${NC}"
        fi
    fi

    # Remove PostgreSQL role if it no longer owns any databases
    REMAINING_DBS=$(sudo -u postgres psql -tAc "SELECT count(*) FROM pg_database WHERE datowner = (SELECT oid FROM pg_roles WHERE rolname = '$OE_USER');" 2>/dev/null || echo "0")
    if [ "$REMAINING_DBS" -eq 0 ]; then
        sudo -u postgres psql -tAc "DROP ROLE IF EXISTS $OE_USER;" >/dev/null 2>&1 || true
        echo -e "${GREEN}✔ PostgreSQL role '$OE_USER' removed.${NC}"
    fi
fi

# ==============================================================================
# 3. REMOVE ODOO DIRECTORIES, VENV, CUSTOM MODULES, AND CONFIGURATIONS
# ==============================================================================
echo -e "\n${BLUE}>>> [3/5] Removing /opt/odoo directory (venv, core, modules) and configuration files...${NC}"
rm -rf "$OE_HOME"
rm -rf "$LOG_DIR"
rm -f "$OE_CONFIG"
rm -f "$LOGROTATE_FILE"
rm -f "$BACKUP_SCRIPT"
rm -f "$BACKUP_SCRIPT_ALT"
rmdir --ignore-fail-on-non-empty /opt/scripts 2>/dev/null || true
rm -f "$NPM_GUIDE"
echo -e "${GREEN}✔ Directories and configuration files removed.${NC}"

# Handle generated backup folder if present
if [ -d "$BACKUP_DIR" ]; then
    read -p "Do you also want to delete the saved backups folder ($BACKUP_DIR)? (yes/no): " DEL_BACKUPS
    if [[ "$DEL_BACKUPS" =~ ^([yY][eE][sS]|[yY])$ ]]; then
        rm -rf "$BACKUP_DIR"
        echo -e "${GREEN}✔ Backup folder removed.${NC}"
    else
        echo -e "${YELLOW}Backup folder preserved at $BACKUP_DIR.${NC}"
    fi
fi

# ==============================================================================
# 4. REMOVE ODOO SYSTEM USER
# ==============================================================================
echo -e "\n${BLUE}>>> [4/5] Removing system user '$OE_USER'...${NC}"
if id -u "$OE_USER" >/dev/null 2>&1; then
    userdel -r "$OE_USER" 2>/dev/null || userdel "$OE_USER" 2>/dev/null || true
    groupdel "$OE_USER" 2>/dev/null || true
    echo -e "${GREEN}✔ System user '$OE_USER' removed.${NC}"
fi

# ==============================================================================
# 5. OPTIONAL SYSTEM PACKAGES CLEANUP (wkhtmltopdf / rtlcss)
# ==============================================================================
echo -e "\n${BLUE}>>> [5/5] Cleaning up additional components...${NC}"
read -p "Do you also want to remove wkhtmltopdf and rtlcss? (yes/no): " DEL_EXTRAS
if [[ "$DEL_EXTRAS" =~ ^([yY][eE][sS]|[yY])$ ]]; then
    npm uninstall -g rtlcss >/dev/null 2>&1 || true
    apt-get remove --purge -y wkhtmltox >/dev/null 2>&1 || true
    rm -f /usr/bin/wkhtmltopdf /usr/bin/wkhtmltoimage /usr/local/bin/wkhtmltopdf /usr/local/bin/wkhtmltoimage
    apt-get autoremove -y >/dev/null 2>&1 || true
    echo -e "${GREEN}✔ wkhtmltopdf and rtlcss removed.${NC}"
fi

echo -e "\n${GREEN}======================================================================${NC}"
echo -e "${GREEN}✔ Uninstallation completed successfully!${NC}"
echo -e "${GREEN}======================================================================${NC}"
