#!/usr/bin/env bash
# mod-item-affixes -- INSTALL Step 1 of 3: Create DB Schema
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS_ROOT="$SCRIPT_DIR/.."
MODULE_ROOT="$SCRIPT_DIR/../.."
SQL_CHARS="$MODULE_ROOT/data/sql/db-characters"
SQL_AUTH="$MODULE_ROOT/data/sql/db-auth"

echo "============================================================"
echo " mod-item-affixes -- INSTALL Step 1 of 3: Create DB Schema"
echo " Creates mod tables in the characters database."
echo "============================================================"
echo

CONFIG="$SCRIPTS_ROOT/config.sh"
if [ ! -f "$CONFIG" ]; then
    echo "ERROR: scripts/config.sh not found."
    echo "       Copy scripts/config.sh.example to scripts/config.sh and fill it in."
    exit 1
fi
source "$CONFIG"

echo "Creating character DB tables in $DB_CHAR..."
mysql -h "$MYSQL_HOST" -u "$MYSQL_USER" -p"$MYSQL_PASS" "$DB_CHAR" < "$SQL_CHARS/item_affix.sql"
mysql -h "$MYSQL_HOST" -u "$MYSQL_USER" -p"$MYSQL_PASS" "$DB_CHAR" < "$SQL_CHARS/item_talent_affix.sql"
mysql -h "$MYSQL_HOST" -u "$MYSQL_USER" -p"$MYSQL_PASS" "$DB_CHAR" < "$SQL_CHARS/item_imprint.sql"
mysql -h "$MYSQL_HOST" -u "$MYSQL_USER" -p"$MYSQL_PASS" "$DB_CHAR" < "$SQL_CHARS/item_gem_affix.sql"
mysql -h "$MYSQL_HOST" -u "$MYSQL_USER" -p"$MYSQL_PASS" "$DB_CHAR" < "$SQL_CHARS/item_reforge_state.sql"
mysql -h "$MYSQL_HOST" -u "$MYSQL_USER" -p"$MYSQL_PASS" "$DB_CHAR" < "$SQL_CHARS/character_affix_settings.sql"
echo "  item_affix, item_talent_affix, item_imprint, item_gem_affix, item_reforge_state, character_affix_settings created."
echo

echo "Creating Player Progression tables..."
mysql -h "$MYSQL_HOST" -u "$MYSQL_USER" -p"$MYSQL_PASS" "$DB_AUTH" < "$SQL_AUTH/account_meta_progression.sql"
mysql -h "$MYSQL_HOST" -u "$MYSQL_USER" -p"$MYSQL_PASS" "$DB_CHAR" < "$SQL_CHARS/character_meta_progression.sql"
mysql -h "$MYSQL_HOST" -u "$MYSQL_USER" -p"$MYSQL_PASS" "$DB_CHAR" < "$SQL_CHARS/character_progression_nodes.sql"
echo "  account_meta_progression, character_meta_progression, character_progression_nodes created."
echo

echo "============================================================"
echo " Step 1 complete."
echo " Next: run install/2-load-data.sh"
echo "============================================================"
