#!/bin/bash

set -euo pipefail
shopt -s nullglob dotglob

# ==============================================================================
# CONFIGURAZIONE E RECUPERO DA setup.sh
# ==============================================================================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SETUP_SCRIPT="$SCRIPT_DIR/setup.sh"

CLONE_BASE_DIR="/opt/odoo"
REPO_URL="https://github.com/CybroOdoo/CybroAddons.git"
REPO_DIR="$CLONE_BASE_DIR/CybroAddons"
ODOO_USER="odoo"
ODOO_GROUP="odoo"

# Default se setup.sh non definisce CUSTOM_ADDONS_DIR o non è presente
DEFAULT_CUSTOM_ADDONS_DIR="/opt/odoo/custom_addons"
CUSTOM_ADDONS_DIR="${CUSTOM_ADDONS_DIR:-}"

if [ -z "$CUSTOM_ADDONS_DIR" ] && [ -f "$SETUP_SCRIPT" ]; then
    EXTRACTED_CUSTOM_DIR=$(grep -E '^[[:space:]]*(export[[:space:]]+)?CUSTOM_ADDONS_DIR=' "$SETUP_SCRIPT" | head -n 1 | cut -d'=' -f2- | sed -e 's/^[[:space:]]*["'\'']//' -e 's/["'\''][[:space:]]*$//')
    if [ -n "$EXTRACTED_CUSTOM_DIR" ]; then
        CUSTOM_ADDONS_DIR=$(eval echo "$EXTRACTED_CUSTOM_DIR")
    fi
fi

CUSTOM_ADDONS_DIR="${CUSTOM_ADDONS_DIR:-$DEFAULT_CUSTOM_ADDONS_DIR}"

# ==============================================================================
# FUNZIONI DI LOG
# ==============================================================================
log_info()  { echo -e "\033[0;34m[INFO]\033[0m $1"; }
log_ok()    { echo -e "\033[0;32m[OK]\033[0m $1"; }
log_warn()  { echo -e "\033[1;33m[AVVISO]\033[0m $1"; }
log_error() { echo -e "\033[0;31m[ERRORE]\033[0m $1" >&2; }

# ==============================================================================
# RILEVAMENTO VERSIONE ODOO
# ==============================================================================
detect_odoo_version() {
    local detected=""

    # 1. Cerca release.py nei percorsi più comuni di Odoo
    for release_file in \
        "/opt/odoo/odoo-server/odoo/release.py" \
        "/opt/odoo/odoo/odoo/release.py" \
        "/opt/odoo18/odoo-server/odoo/release.py" \
        "/usr/lib/python3/dist-packages/odoo/release.py"
    do
        if [ -f "$release_file" ]; then
            detected=$(python3 -c "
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
            if [ -n "$detected" ]; then
                echo "$detected"
                return 0
            fi
        fi
    done

    # 2. Cerca eseguibile odoo / odoo-bin nel venv o nel PATH
    for odoo_bin in \
        "/opt/odoo/venv/bin/odoo" \
        "/opt/odoo/odoo-server/odoo-bin" \
        "/opt/odoo18/venv/bin/odoo" \
        "$(command -v odoo 2>/dev/null || true)" \
        "$(command -v odoo-bin 2>/dev/null || true)"
    do
        if [ -n "$odoo_bin" ] && [ -x "$odoo_bin" ]; then
            detected=$("$odoo_bin" --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+' | head -n 1 || true)
            if [ -n "$detected" ]; then
                echo "$detected"
                return 0
            fi
        fi
    done

    return 1
}

# ==============================================================================
# CREAZIONE LINK SIMBOLICI PER I MODULI
# ==============================================================================
is_hidden_or_git_path() {
    local rel_path="$1"
    # Esclude qualsiasi segmento che inizia con '.' (inclusi .git, .github, ecc.)
    local IFS='/'
    local parts=($rel_path)
    for part in "${parts[@]}"; do
        [ -z "$part" ] && continue
        if [[ "$part" == .* ]]; then
            return 0
        fi
    done
    return 1
}

link_modules_from_dir() {
    local base_dir="$1"
    local count=0

    while IFS= read -r -d '' manifest_file; do
        local module_dir
        local module_name
        local rel_dir
        local symlink_path

        module_dir="$(dirname "$manifest_file")"
        module_name="$(basename "$module_dir")"
        rel_dir="${module_dir#"$base_dir"/}"

        if is_hidden_or_git_path "$rel_dir"; then
            continue
        fi

        symlink_path="$CUSTOM_ADDONS_DIR/$module_name"

        # Se esiste già qualcosa (link o cartella reale), lo sostituisce in modo pulito
        if [ -L "$symlink_path" ] || [ -e "$symlink_path" ]; then
            rm -rf "$symlink_path"
        fi

        ln -s "$module_dir" "$symlink_path"
        chown -h "${ODOO_USER}:${ODOO_GROUP}" "$symlink_path"
        count=$((count + 1))
    done < <(find "$base_dir" -maxdepth 3 -mindepth 2 \( -name "__manifest__.py" -o -name "__openerp__.py" \) -not -path '*/.git*' -print0)

    echo "$count"
}

# ==============================================================================
# VERIFICHE PRELIMINARI
# ==============================================================================
if [ "${EUID}" -ne 0 ]; then
    log_error "Esegui questo script come root o con sudo (es. sudo ./cybrosys-addons.sh)."
    exit 1
fi

command -v git >/dev/null 2>&1 || { log_error "Il comando 'git' non è installato."; exit 1; }

if ! id "$ODOO_USER" >/dev/null 2>&1; then
    log_error "L'utente di sistema '$ODOO_USER' non esiste."
    exit 1
fi

ODOO_BRANCH="${1:-$(detect_odoo_version || true)}"

if [ -z "$ODOO_BRANCH" ]; then
    log_error "Impossibile rilevare automaticamente la versione di Odoo. Specifica il branch manualmente: sudo ./cybrosys-addons.sh 18.0"
    exit 1
fi

log_info "Branch di destinazione (versione Odoo): $ODOO_BRANCH"
log_info "Directory repository: $REPO_DIR"
log_info "Directory custom addons: $CUSTOM_ADDONS_DIR"

# Verifica esistenza del branch remoto prima di procedere
if ! git ls-remote --exit-code --heads "$REPO_URL" "$ODOO_BRANCH" >/dev/null 2>&1; then
    log_error "Il branch '$ODOO_BRANCH' non esiste su $REPO_URL."
    exit 1
fi

# ==============================================================================
# CLONE O PULL DEL REPOSITORY
# ==============================================================================
mkdir -p "$CLONE_BASE_DIR"
mkdir -p "$CUSTOM_ADDONS_DIR"

git config --global --add safe.directory "$REPO_DIR" >/dev/null 2>&1 || true

if [ -d "$REPO_DIR/.git" ]; then
    log_info "Cartella $REPO_DIR già presente: aggiorno tramite git fetch e git pull su '$ODOO_BRANCH'..."
    git -C "$REPO_DIR" fetch origin "$ODOO_BRANCH"
    git -C "$REPO_DIR" checkout "$ODOO_BRANCH"
    git -C "$REPO_DIR" pull --ff-only origin "$ODOO_BRANCH"
else
    log_info "Clono $REPO_URL (branch: $ODOO_BRANCH) in $REPO_DIR..."
    if [ -d "$REPO_DIR" ]; then
        rm -rf "$REPO_DIR"
    fi
    git clone --branch "$ODOO_BRANCH" --single-branch "$REPO_URL" "$REPO_DIR"
fi

# ==============================================================================
# PERMESSI (odoo:odoo / 775)
# ==============================================================================
log_info "Imposto proprietario ${ODOO_USER}:${ODOO_GROUP} e permessi 775 su $REPO_DIR e $CUSTOM_ADDONS_DIR..."
chown -R "${ODOO_USER}:${ODOO_GROUP}" "$REPO_DIR"
chmod -R 775 "$REPO_DIR"

chown "${ODOO_USER}:${ODOO_GROUP}" "$CUSTOM_ADDONS_DIR"
chmod 775 "$CUSTOM_ADDONS_DIR"

# ==============================================================================
# CREAZIONE LINK SIMBOLICI
# ==============================================================================
log_info "Creo i link simbolici dei moduli in $CUSTOM_ADDONS_DIR..."
TOTAL_LINKS=$(link_modules_from_dir "$REPO_DIR")

# Assicura che anche i link simbolici abbiano proprietario odoo:odoo
find "$CUSTOM_ADDONS_DIR" -maxdepth 1 -type l -exec chown -h "${ODOO_USER}:${ODOO_GROUP}" {} +

log_ok "Operazione completata: $TOTAL_LINKS link simbolici creati/aggiornati in '$CUSTOM_ADDONS_DIR'."

# ==============================================================================
# AVVISO PER MODULI GIÀ IN USO
# ==============================================================================
echo ""
log_warn "ATTENZIONE: Se uno o più moduli di CybroAddons erano già installati o in uso, devi effettuare uno STOP del servizio Odoo e lanciare un UPDATE da linea di comando prima di riavviare il servizio (es. fermare il servizio odoo, eseguire odoo-bin -c /etc/odoo/odoo.conf -d NOME_DATABASE -u nome_modulo --stop-after-init e poi riavviare il servizio)."
