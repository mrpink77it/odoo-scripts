#!/bin/bash
set -e

REPO_URL="https://github.com/mrpink77it/odoo-scripts.git"
TARGET_DIR="/opt/odoo-scripts"

if [ "$EUID" -ne 0 ]; then
    echo "Error: This script must be run as root (sudo)."
    exit 1
fi

apt-get update -qq
apt-get install -y git gh

if [ -d "$TARGET_DIR/.git" ]; then
    echo "Repository already exists in $TARGET_DIR. Updating..."
    git -C "$TARGET_DIR" pull --ff-only
else
    git clone "$REPO_URL" "$TARGET_DIR"
fi

cd "$TARGET_DIR"
find . -type f -name "*.sh" -exec chmod +x {} +

exec ./setup.sh "$@"
