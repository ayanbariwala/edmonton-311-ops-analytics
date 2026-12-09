# Windows/PowerShell version of deploy.sh. Creates the Azure resources for the ingestion
# pipeline (everything except the SQL database, which you create in the portal to get
# the free offer).
#
#   az login
#   .\infra\deploy.ps1 -SqlServer <name>.database.windows.net
#
# Re-runnable: resource names are saved to infra\.names.json on the first run and reused.
param(
    [Parameter(Mandatory = $true)][string]$SqlServer,
    [string]$SqlDatabase = "yeg311",
    [string]$Location = "swedencentral",
    [string]$PythonVersion = "3.11"
)
# Not "Stop": Windows PowerShell 5.1 treats any stderr text from az as a fatal error.
# Commands that must succeed go through Invoke-Az, which checks the exit code instead.
$ErrorActionPreference = "Continue"

function Invoke-Az {
    # az is a native command: PowerShell doesn't stop on its errors, so check the exit code.
    az @args
    if ($LASTEXITCODE -ne 0) { throw "Command failed: az $($args -join ' ')" }
}

$namesFile = Join-Path $PSScriptRoot ".names.json"
if (Test-Path $namesFile) {
    $names = Get-Content $namesFile -Raw | ConvertFrom-Json
} else {
    $suffix = -join ((97..122) + (48..57) | Get-Random -Count 5 | ForEach-Object { [char]$_ })
    $names = [pscustomobject]@{
        RG       = "rg-yeg311"
        STORAGE  = "styeg311$suffix"       # 3-24 lowercase letters/digits, globally unique
        FUNC_APP = "func-yeg311-$suffix"
    }
    $names | ConvertTo-Json | Set-Content $namesFile
}
$RG = $names.RG; $STORAGE = $names.STORAGE; $FUNC_APP = $names.FUNC_APP
Write-Host "Resource group: $RG | storage: $STORAGE | function app: $FUNC_APP | region: $Location"

Write-Host "==> Resource group"
# Reuse the group if it exists: a group's own region doesn't limit where its resources go,
# and "az group create" fails if the group already exists in a different region.
if ((az group exists --name $RG) -eq "false") {
    Invoke-Az group create --name $RG --location $Location --output none
}

Write-Host "==> Storage account (raw landing zone + Functions runtime storage)"
Invoke-Az storage account create --name $STORAGE --resource-group $RG --location $Location `
    --sku Standard_LRS --kind StorageV2 --min-tls-version TLS1_2 `
    --allow-blob-public-access false --output none
$storageId = az storage account show -n $STORAGE -g $RG --query id -o tsv
$storageKey = az storage account keys list -n $STORAGE -g $RG --query "[0].value" -o tsv
Invoke-Az storage container create --name raw --account-name $STORAGE --account-key $storageKey --output none

Write-Host "==> Function app (tries Flex Consumption, falls back to Linux Consumption)"
az functionapp show -n $FUNC_APP -g $RG --output none 2>$null
if ($LASTEXITCODE -ne 0) {
    az functionapp create --name $FUNC_APP --resource-group $RG --storage-account $STORAGE `
        --flexconsumption-location $Location --runtime python --runtime-version $PythonVersion --output none
    if ($LASTEXITCODE -ne 0) {
        Write-Host "Flex Consumption unavailable for this subscription/region; using the Linux Consumption plan."
        Invoke-Az functionapp create --name $FUNC_APP --resource-group $RG --storage-account $STORAGE `
            --consumption-plan-location $Location --os-type Linux --functions-version 4 `
            --runtime python --runtime-version $PythonVersion --output none
    }
}

Write-Host "==> Managed identity + storage permissions (no secrets in app settings)"
$funcPrincipal = az functionapp identity assign -n $FUNC_APP -g $RG --query principalId -o tsv
az role assignment create --assignee-object-id $funcPrincipal --assignee-principal-type ServicePrincipal `
    --role "Storage Blob Data Contributor" --scope $storageId --output none 2>$null

# You also need blob access to run the backfill from your laptop.
$me = az ad signed-in-user show --query id -o tsv
az role assignment create --assignee-object-id $me --assignee-principal-type User `
    --role "Storage Blob Data Contributor" --scope $storageId --output none 2>$null

Write-Host "==> App settings"
Invoke-Az functionapp config appsettings set -n $FUNC_APP -g $RG --output none --settings `
    "INGEST_SCHEDULE=0 0 10 * * *" `
    "SODA_DATASET_ID=q7ua-agfg" `
    "STORAGE_ACCOUNT_URL=https://$STORAGE.blob.core.windows.net" `
    "RAW_CONTAINER=raw" `
    "SQL_SERVER=$SqlServer" `
    "SQL_DATABASE=$SqlDatabase" `
    "CREATED_LOOKBACK_DAYS=14" `
    "CLOSED_LOOKBACK_DAYS=7"

Write-Host @"

Done. Next steps:
  1. AFTER scripts/apply_sql.py has created the warehouse, run in the SQL Query editor (as the Entra admin):
       CREATE USER [$FUNC_APP] FROM EXTERNAL PROVIDER;
       ALTER ROLE db_datareader ADD MEMBER [$FUNC_APP];
       ALTER ROLE db_datawriter ADD MEMBER [$FUNC_APP];
       GRANT EXECUTE ON SCHEMA::dw TO [$FUNC_APP];
  2. Set these in your PowerShell window for the local scripts:
       `$env:STORAGE_ACCOUNT_URL = "https://$STORAGE.blob.core.windows.net"
       `$env:SQL_SERVER = "$SqlServer"
       `$env:SQL_DATABASE = "$SqlDatabase"
  3. Deploy the code:   func azure functionapp publish $FUNC_APP
"@