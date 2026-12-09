#!/usr/bin/env bash
# Creates the Azure resources for the ingestion pipeline (everything except the SQL
# database, which you create in the portal to get the free offer - see README step 2).
#
#   az login
#   SQL_SERVER=<name>.database.windows.net SQL_DATABASE=yeg311 ./infra/deploy.sh
#
# Re-runnable: resource names are saved to infra/.names.env on the first run and reused.
set -euo pipefail
export MSYS_NO_PATHCONV=1   # Git Bash on Windows: stop it rewriting /subscriptions/... paths

: "${SQL_SERVER:?Set SQL_SERVER, e.g. sql-yeg311-ayan.database.windows.net}"
: "${SQL_DATABASE:=yeg311}"
: "${LOCATION:=swedencentral}"
: "${PYTHON_VERSION:=3.11}"

NAMES_FILE="$(dirname "$0")/.names.env"
if [[ -f "$NAMES_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$NAMES_FILE"
else
  SUFFIX="$(LC_ALL=C tr -dc 'a-z0-9' </dev/urandom | head -c 5)"
  RG="rg-yeg311"
  STORAGE="styeg311${SUFFIX}"     # 3-24 lowercase letters/digits, globally unique
  FUNC_APP="func-yeg311-${SUFFIX}"
  printf 'RG=%s\nSTORAGE=%s\nFUNC_APP=%s\n' "$RG" "$STORAGE" "$FUNC_APP" > "$NAMES_FILE"
fi
echo "Resource group: $RG | storage: $STORAGE | function app: $FUNC_APP | region: $LOCATION"

echo "==> Resource group"
# Reuse the group if it exists (az group create fails if it exists in another region).
if [[ "$(az group exists --name "$RG")" == "false" ]]; then
  az group create --name "$RG" --location "$LOCATION" --output none
fi

echo "==> Storage account (raw landing zone + Functions runtime storage)"
az storage account create --name "$STORAGE" --resource-group "$RG" --location "$LOCATION" \
  --sku Standard_LRS --kind StorageV2 --min-tls-version TLS1_2 \
  --allow-blob-public-access false --output none
STORAGE_ID="$(az storage account show -n "$STORAGE" -g "$RG" --query id -o tsv)"
STORAGE_KEY="$(az storage account keys list -n "$STORAGE" -g "$RG" --query '[0].value' -o tsv)"
az storage container create --name raw --account-name "$STORAGE" --account-key "$STORAGE_KEY" --output none

echo "==> Function app (tries Flex Consumption, falls back to Linux Consumption)"
if ! az functionapp show -n "$FUNC_APP" -g "$RG" --output none 2>/dev/null; then
  if ! az functionapp create --name "$FUNC_APP" --resource-group "$RG" --storage-account "$STORAGE" \
        --flexconsumption-location "$LOCATION" --runtime python --runtime-version "$PYTHON_VERSION" \
        --output none; then
    echo "Flex Consumption unavailable for this subscription/region; using the Linux Consumption plan."
    az functionapp create --name "$FUNC_APP" --resource-group "$RG" --storage-account "$STORAGE" \
      --consumption-plan-location "$LOCATION" --os-type Linux --functions-version 4 \
      --runtime python --runtime-version "$PYTHON_VERSION" --output none
  fi
fi

echo "==> Managed identity + storage permissions (no secrets in app settings)"
FUNC_PRINCIPAL="$(az functionapp identity assign -n "$FUNC_APP" -g "$RG" --query principalId -o tsv)"
az role assignment create --assignee-object-id "$FUNC_PRINCIPAL" --assignee-principal-type ServicePrincipal \
  --role "Storage Blob Data Contributor" --scope "$STORAGE_ID" --output none 2>/dev/null || true

# You also need blob access to run the backfill from your laptop.
ME="$(az ad signed-in-user show --query id -o tsv)"
az role assignment create --assignee-object-id "$ME" --assignee-principal-type User \
  --role "Storage Blob Data Contributor" --scope "$STORAGE_ID" --output none 2>/dev/null || true

echo "==> App settings"
az functionapp config appsettings set -n "$FUNC_APP" -g "$RG" --output none --settings \
  INGEST_SCHEDULE="0 0 10 * * *" \
  SODA_DATASET_ID="q7ua-agfg" \
  STORAGE_ACCOUNT_URL="https://${STORAGE}.blob.core.windows.net" \
  RAW_CONTAINER="raw" \
  SQL_SERVER="$SQL_SERVER" \
  SQL_DATABASE="$SQL_DATABASE" \
  CREATED_LOOKBACK_DAYS="14" \
  CLOSED_LOOKBACK_DAYS="7"

cat <<EOF

Done. Next steps (README steps 4-6):
  1. AFTER scripts/apply_sql.py has created the warehouse, run in the SQL Query editor (as the Entra admin):
       CREATE USER [$FUNC_APP] FROM EXTERNAL PROVIDER;
       ALTER ROLE db_datareader ADD MEMBER [$FUNC_APP];
       ALTER ROLE db_datawriter ADD MEMBER [$FUNC_APP];
       GRANT EXECUTE ON SCHEMA::dw TO [$FUNC_APP];
  2. Export for local scripts:
       export STORAGE_ACCOUNT_URL=https://${STORAGE}.blob.core.windows.net
       export SQL_SERVER=$SQL_SERVER SQL_DATABASE=$SQL_DATABASE
  3. Deploy the code:   func azure functionapp publish $FUNC_APP
EOF