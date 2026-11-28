#!/bin/bash

set -e

# ==============================================================================
# CONFIGURAZIONE PREDEFINITA E RECUPERO DA setup.sh
# ==============================================================================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SETUP_SCRIPT="$SCRIPT_DIR/setup.sh"

CLONE_BASE_DIR="/opt/odoo"
REPO_URL="https://github.com/CybroOdoo/CybroAddons.git"
REPO_DIR="$CLONE_BASE_DIR/CybroAddons"
ODOO_USER="odoo"
ODOO_GROUP="odoo"

# Valore di fallback se setup.sh non definisce CUSTOM_ADDONS_DIR
CUSTOM_ADDONS_DIR="${CUSTOM_ADDONS_DIR:-/opt/odoo/custom_addons}"

# Se esiste setup.sh e non è già impostato da ambiente, prova a estrarre CUSTOM_ADDONS_DIR
if [ -f "$SETUP_SCRIPT" ]; then
    EXTRACTED_CUSTOM_DIR=$(grep -E '^[[:space:]]*CUSTOM_ADDONS_DIR=' "$SETUP_SCRIPT" | head -n 1 | cut -d'=' -f2- | sed -e 's/^[[:space:]]*["'\'']//' -e 's/["'\''][[:space:]]*$//')
    if [ -n "$EXTRACTED_CUSTOM_DIR" ]; then
        # Espande eventuali variabili semplici come $BASE_DIR o $ODOO_HOME se presenti
        CUSTOM_ADDONS_DIR=$(eval echo "$EXTRACTED_CUSTOM_DIR")
    fi
fi

# ==============================================================================
# FUNZIONI DI SUPPORTO
# ==============================================================================
log_info()  { echo -e "\033[0;34m[INFO]\033[0m $1"; }
log_ok()    { echo -e "\033[0;32m[OK]\033[0m $1"; }
log_warn()  { echo -e "\033[1;33m[AVVISO]\033[0m $1"; }
log_error() { echo -e "\033[0;31m[ERRORE]\033[0m $1" >&2; }

detect_odoo_branch() {
    local detected_version=""

    # 1. Prova da release.py nel sorgente Odoo standard
    for release_file in \
        "/opt/odoo/odoo-server/odoo/release.py" \
        "/opt/odoo/odoo/odoo/release.py" \
        "/usr/lib/python3/dist-packages/odoo/release.py"
    do
        if [ -f "$release_file" ]; then
            # Estrae es. "18.0" o "19.0" da version_info = (18, 0, 0, ...)
            detected_version=$(python3 -c "
import ast
with open('$release_file', 'r', encoding='utf-8') as f:
    tree = ast.parse(f.read())
for node in tree.body:
    if isinstance(node, ast.Assign):
        for target in node.targets:
            if getattr(target, 'id', '') == 'version_info':
                val = ast.literal_eval(node.value)
                print(f'{val[0]}.{val[1]}')
                raise SystemExit(0)
" 2>/dev/null || true)
            if [ -n "$detected_version" ]; then
                echo "$detected_version"
                return 0
            fi
        fi
    done

    # 2. Prova tramite eseguibile odoo o odoo-bin nel venv o nel PATH
    for odoo_bin in \
        "/opt/odoo/venv/bin/odoo" \
        "/opt/odoo/odoo-server/odoo-bin" \
        "$(command -v odoo 2>/dev/null || true)" \
        "$(command -v odoo-bin 2>/dev/null || true)"
    do
        if [ -n "$odoo_bin" ] && [ -x "$odoo_bin" ]; then
            detected_version=$("$odoo_bin" --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+' | head -n 1 || true)
            if [ -n "$detected_version" ]; then
                echo "$detected_version"
                return 0
            fi
        fi
    done

    return 1
}

# ==============================================================================
# VERIFICHE INIZIALI
# ==============================================================================
if [ "$EUID" -ne 0 ]; then
    log_error "Esegui lo script come root o con sudo (es. sudo ./cybrosys-addons.sh)."
    exit 1
fi

command -v git >/dev/null 2>&1 || { log_error "'git' non è installato."; exit 1; }

if ! id "$ODOO_USER" >/dev/null 2>&1; then
    log_error "L'utente '$ODOO_USER' non esiste sul sistema."
    exit 1
fi

# Consenti a git di operare su directory appartenenti ad altri utenti se necessario
git config --global --add safe.directory "$REPO_DIR" >/dev/null 2>&1 || true

# ==============================================================================
# RILEVAMENTO VERSIONE ODOO -> BRANCH
# ==============================================================================
ODOO_BRANCH="${1:-$(detect_odoo_branch || true)}"

if [ -z "$ODOO_BRANCH" ]; then
    log_error "Impossibile rilevare automaticamente la versione di Odoo installata. Puoi passarla come argomento (es. ./cybrosys-addons.sh 18.0)."
    exit 1
fi

log_info "Versione Odoo rilevata / branch selezionato: $ODOO_BRANCH"
log_info "Cartella custom addons di destinazione: $CUSTOM_ADDONS_DIR"

# ==============================================================================
# CLONE / AGGIORNAMENTO REPOSITORY IN /opt/odoo
# ==============================================================================
mkdir -p "$CLONE_BASE_DIR"
mkdir -p "$CUSTOM_ADDONS_DIR"

if ! git ls-remote --exit-code --heads "$REPO_URL" "$ODOO_BRANCH" >/dev/null 2>&1; then
    log_error "Il branch '$ODOO_BRANCH' non esiste su $REPO_URL."
    exit 1
fi

if [ -d "$REPO_DIR/.git" ]; then
    log_info "Repository già presente in $REPO_DIR. Aggiornamento al branch '$ODOO_BRANCH'..."
    git -C "$REPO_DIR" fetch origin "$ODOO_BRANCH"
    git -C "$REPO_DIR" checkout "$ODOO_BRANCH"
    git -C "$REPO_DIR" reset --hard "origin/$ODOO_BRANCH"
else
    log_info "Clonazione di $REPO_URL (branch: $ODOO_BRANCH) in $REPO_DIR..."
    rm -rf "$REPO_DIR"
    git clone --branch "$ODOO_BRANCH" --single-branch "$REPO_URL" "$REPO_DIR"
fi

# ==============================================================================
# IMPOSTAZIONE PROPRIETARIO E PERMESSI (odoo:odoo / 775)
# ==============================================================================
log_info "Impostazione proprietario ${ODOO_USER}:${ODOO_GROUP} e permessi 775 su $REPO_DIR..."
chown -R "${ODOO_USER}:${ODOO_GROUP}" "$REPO_DIR"
chmod -R 775 "$REPO_DIR"

chown -R "${ODOO_USER}:${ODOO_GROUP}" "$CUSTOM_ADDONS_DIR"
chmod 775 "$CUSTOM_ADDONS_DIR"

# ==============================================================================
# CREAZIONE LINK SIMBOLICI PER I MODULI (ESCLUDENDO .git E FILE NASCOSTI)
# ==============================================================================
log_info "Creazione link simbolici dei moduli in $CUSTOM_ADDONS_DIR..."
LINK_COUNT=0

while IFS= read -r -d '' MODULE_DIR; do
    MODULE_NAME="$(basename "$MODULE_DIR")"

    # Esclude cartelle/file nascosti e .git
    case "$MODULE_NAME" in
        .git|.*)
            continue
            ;;
    esac

    # Verifica che sia un modulo Odoo valido
    if [ -f "$MODULE_DIR/__manifest__.py" ] || [ -f "$MODULE_DIR/__openerp__.py" ]; then
        SYMLINK_PATH="$CUSTOM_ADDONS_DIR/$MODULE_NAME"

        # Rimuove eventuale vecchio link o directory omonima
        if [ -L "$SYMLINK_PATH" ] || [ -e "$SYMLINK_PATH" ]; then
            rm -rf "$SYMLINK_PATH"
        fi

        ln -s "$MODULE_DIR" "$SYMLINK_PATH"
        chown -h "${ODOO_USER}:${ODOO_GROUP}" "$SYMLINK_PATH"
        LINK_COUNT=$((LINK_COUNT + 1))
    fi
done < <(find "$REPO_DIR" -maxdepth 1 -mindepth 1 -not -path '*/.git*' -not -name '.*' -type d -print0 | sort -z)

log_ok "Operazione completata: clonati/aggiornati i moduli per il branch '$ODOO_BRANCH' e creati $LINK_COUNT link simbolici in '$CUSTOM_ADDONS_DIR'."
