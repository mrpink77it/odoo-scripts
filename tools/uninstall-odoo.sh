#!/bin/bash
# ==============================================================================
# UNINSTALLER COMPLETO ODOO + OCA (Rimuove quanto installato da setup.sh)
# ==============================================================================

set -e

OE_USER="odoo"
OE_HOME="/opt/$OE_USER"
OE_CONFIG="/etc/odoo.conf"
SERVICE_FILE="/etc/systemd/system/odoo.service"
LOGROTATE_FILE="/etc/logrotate.d/odoo"
LOG_DIR="/var/log/odoo"
BACKUP_SCRIPT="/opt/odoo_backup.sh"
BACKUP_DIR="/opt/odoo_backups"
NPM_GUIDE="/opt/guida_npm_odoo.txt"

GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

if [ "$EUID" -ne 0 ]; then
    echo -e "${RED}Errore: Questo script deve essere eseguito come root (sudo).${NC}"
    exit 1
fi

echo -e "${RED}======================================================================${NC}"
echo -e "${RED}⚠️  ATTENZIONE: RIMOZIONE COMPLETA DI ODOO E COMPONENTI CORRELATI${NC}"
echo -e "${RED}======================================================================${NC}"
echo "Verranno rimossi definitivamente:"
echo "  - Servizio systemd ($SERVICE_FILE) e processi Odoo attivi"
echo "  - Directory principale $OE_HOME (core, venv, oca_repos, custom_addons)"
echo "  - File di configurazione ($OE_CONFIG), log ($LOG_DIR) e logrotate"
echo "  - Script di backup ($BACKUP_SCRIPT) e guida NPM ($NPM_GUIDE)"
echo "  - Utente di sistema '$OE_USER' e ruolo PostgreSQL '$OE_USER'"
echo ""
read -p "Sei sicuro di voler procedere? Digita 'ELIMINA' per confermare: " CONFIRM

if [ "$CONFIRM" != "ELIMINA" ]; then
    echo -e "${YELLOW}Operazione annullata. Nessuna modifica effettuata.${NC}"
    exit 0
fi

# ==============================================================================
# 1. ARRESTO E RIMOZIONE SERVIZIO SYSTEMD E PROCESSI
# ==============================================================================
echo -e "\n${BLUE}>>> [1/5] Arresto e rimozione del servizio systemd Odoo...${NC}"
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
    echo -e "${GREEN}✔ Servizio systemd rimosso.${NC}"
fi

# ==============================================================================
# 2. GESTIONE DATABASE POSTGRESQL E RUOLO ODOO
# ==============================================================================
echo -e "\n${BLUE}>>> [2/5] Pulizia PostgreSQL...${NC}"
if id -u postgres >/dev/null 2>&1 && systemctl is-active --quiet postgresql; then
    DBS=$(sudo -u postgres psql -tAc "SELECT datname FROM pg_database WHERE datistemplate = false AND datowner = (SELECT oid FROM pg_roles WHERE rolname = '$OE_USER');" 2>/dev/null || true)

    if [ -n "$DBS" ]; then
        echo -e "${YELLOW}Trovati i seguenti database di proprietà di '$OE_USER':${NC}"
        echo "$DBS"
        read -p "Vuoi ELIMINARE definitivamente anche questi database? (si/no): " DROP_DBS
        if [[ "$DROP_DBS" =~ ^([sS][iI]|[sS])$ ]]; then
            for DB in $DBS; do
                echo "  -> Eliminazione database: $DB..."
                sudo -u postgres dropdb --if-exists "$DB"
            done
            echo -e "${GREEN}✔ Database eliminati.${NC}"
        else
            echo -e "${YELLOW}Database conservati (il ruolo '$OE_USER' non potrà essere rimosso finché possiede DB).${NC}"
        fi
    fi

    # Rimuove il ruolo PostgreSQL se non possiede più database
    REMAINING_DBS=$(sudo -u postgres psql -tAc "SELECT count(*) FROM pg_database WHERE datowner = (SELECT oid FROM pg_roles WHERE rolname = '$OE_USER');" 2>/dev/null || echo "0")
    if [ "$REMAINING_DBS" -eq 0 ]; then
        sudo -u postgres psql -tAc "DROP ROLE IF EXISTS $OE_USER;" >/dev/null 2>&1 || true
        echo -e "${GREEN}✔ Ruolo PostgreSQL '$OE_USER' rimosso.${NC}"
    fi
fi

# ==============================================================================
# 3. RIMOZIONE CARTELLE ODOO, VENV, MODULI CUSTOM E CONFIGURAZIONI
# ==============================================================================
echo -e "\n${BLUE}>>> [3/5] Rimozione directory /opt/odoo (venv, core, moduli) e file di configurazione...${NC}"
rm -rf "$OE_HOME"
rm -rf "$LOG_DIR"
rm -f "$OE_CONFIG"
rm -f "$LOGROTATE_FILE"
rm -f "$BACKUP_SCRIPT"
rm -f "$NPM_GUIDE"
echo -e "${GREEN}✔ Directory e file di configurazione rimossi.${NC}"

# Gestione eventuale cartella dei backup generati
if [ -d "$BACKUP_DIR" ]; then
    read -p "Vuoi eliminare anche la cartella dei backup salvati ($BACKUP_DIR)? (si/no): " DEL_BACKUPS
    if [[ "$DEL_BACKUPS" =~ ^([sS][iI]|[sS])$ ]]; then
        rm -rf "$BACKUP_DIR"
        echo -e "${GREEN}✔ Cartella backup rimossa.${NC}"
    else
        echo -e "${YELLOW}Cartella backup conservata in $BACKUP_DIR.${NC}"
    fi
fi

# ==============================================================================
# 4. RIMOZIONE UTENTE DI SISTEMA ODOO
# ==============================================================================
echo -e "\n${BLUE}>>> [4/5] Rimozione utente di sistema '$OE_USER'...${NC}"
if id -u "$OE_USER" >/dev/null 2>&1; then
    userdel -r "$OE_USER" 2>/dev/null || userdel "$OE_USER" 2>/dev/null || true
    groupdel "$OE_USER" 2>/dev/null || true
    echo -e "${GREEN}✔ Utente '$OE_USER' rimosso.${NC}"
fi

# ==============================================================================
# 5. PULIZIA OPZIONALE PACCHETTI DI SISTEMA (wkhtmltopdf / rtlcss)
# ==============================================================================
echo -e "\n${BLUE}>>> [5/5] Pulizia componenti aggiuntivi...${NC}"
read -p "Vuoi rimuovere anche wkhtmltopdf e rtlcss? (si/no): " DEL_EXTRAS
if [[ "$DEL_EXTRAS" =~ ^([sS][iI]|[sS])$ ]]; then
    npm uninstall -g rtlcss >/dev/null 2>&1 || true
    apt-get remove --purge -y wkhtmltox >/dev/null 2>&1 || true
    rm -f /usr/bin/wkhtmltopdf /usr/bin/wkhtmltoimage /usr/local/bin/wkhtmltopdf /usr/local/bin/wkhtmltoimage
    apt-get autoremove -y >/dev/null 2>&1 || true
    echo -e "${GREEN}✔ wkhtmltopdf e rtlcss rimossi.${NC}"
fi

echo -e "\n${GREEN}======================================================================${NC}"
echo -e "${GREEN}✔ Disinstallazione completata con successo!${NC}"
echo -e "${GREEN}======================================================================${NC}"
