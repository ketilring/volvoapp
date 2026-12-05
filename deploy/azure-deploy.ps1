<#
.SYNOPSIS
  Deploys VolvoSoc.Proxy to Azure Container Apps (consumption, scale-to-zero) with an
  Azure Files share for tokens.json. Secrets are read from the project's user-secrets
  and passed to Azure as Container App secrets; nothing is printed or written to disk.

.PREREQUISITES
  - az login (interactive) and the containerapp extension
  - The image exists and is public: ghcr.io/ketilring/volvosoc-proxy:latest
    (built by .github/workflows/proxy-image.yml)
  - Optional: a seed tokens.json from a separate console login (can be uploaded later), e.g.
      $env:Volvo__TokenPath = "$env:TEMP\tokens.azure.json"
      dotnet run --project src\VolvoSoc.Console -- login
#>
param(
    [string] $SeedTokens = '',
    [string] $ResourceGroup = 'rg-volvoapp',
    [string] $Location = 'northeurope',
    [string] $Environment = 'cae-volvoapp',
    [string] $App = 'volvosoc-proxy',
    [string] $StorageAccount = '',
    [string] $Share = 'volvodata',
    [string] $Image = 'ghcr.io/ketilring/volvosoc-proxy:latest'
)
$ErrorActionPreference = 'Stop'
function Run-Az {
    $ErrorActionPreference = 'Continue'   # az writes warnings to stderr
    $out = & az.cmd @args --only-show-errors 2>$null
    if ($LASTEXITCODE -ne 0) { throw "az $($args[0..2] -join ' ') failed (exit $LASTEXITCODE)" }
    $out
}
function Exists { $ErrorActionPreference = 'Continue'; & az.cmd @args --only-show-errors -o none 2>$null; $LASTEXITCODE -eq 0 }

if ($SeedTokens -and -not (Test-Path $SeedTokens)) { throw "Seed tokens not found: $SeedTokens" }
$secretsFile = "$env:APPDATA\Microsoft\UserSecrets\bb7af28b-d65b-4d6f-b442-10fd490d8479\secrets.json"
$us = Get-Content $secretsFile -Raw | ConvertFrom-Json
function Secret([string] $k) {
    $v = ($us.PSObject.Properties | Where-Object { $_.Name -ieq $k }).Value
    if ([string]::IsNullOrWhiteSpace($v)) { throw "User-secret '$k' is missing" }
    $v
}
$cfg = [ordered]@{
    'volvo-client-id'     = Secret 'Volvo:ClientId'
    'volvo-client-secret' = Secret 'Volvo:ClientSecret'
    'volvo-vcc-api-key'   = Secret 'Volvo:VccApiKey'
    'volvo-vin'           = Secret 'Volvo:Vin'
    'proxy-api-key'       = Secret 'Proxy:ApiKey'
    'proxy-command-key'   = Secret 'Proxy:CommandKey'
}

if (-not $StorageAccount) {
    $sub = Run-Az account show --query id -o tsv
    $hash = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes("$sub/$ResourceGroup"))).Replace('-', '').ToLower()
    $StorageAccount = 'stvolvoapp' + $hash.Substring(0, 8)
}

Write-Host "Registering resource providers..."
Run-Az provider register -n Microsoft.App --wait | Out-Null
Run-Az provider register -n Microsoft.Storage --wait | Out-Null

Write-Host "Resource group $ResourceGroup ($Location)"
Run-Az group create -n $ResourceGroup -l $Location -o none

Write-Host "Storage account $StorageAccount + share $Share"
Run-Az storage account create -g $ResourceGroup -n $StorageAccount -l $Location --sku Standard_LRS --kind StorageV2 `
    --min-tls-version TLS1_2 --https-only true --allow-blob-public-access false -o none
if (-not (Exists storage share-rm show -g $ResourceGroup --storage-account $StorageAccount -n $Share)) { Run-Az storage share-rm create -g $ResourceGroup --storage-account $StorageAccount -n $Share --quota 1 -o none }
$storageKey = Run-Az storage account keys list -g $ResourceGroup -n $StorageAccount --query '[0].value' -o tsv
if ($SeedTokens) {
    Run-Az storage file upload --account-name $StorageAccount --account-key $storageKey --share-name $Share `
        --source $SeedTokens --path tokens.json --only-show-errors -o none
} else { Write-Host "  (no -SeedTokens: upload tokens.json to the share later)" }

Write-Host "Container Apps environment $Environment"
if (-not (Exists containerapp env show -g $ResourceGroup -n $Environment)) { Run-Az containerapp env create -g $ResourceGroup -n $Environment -l $Location --logs-destination none -o none }
Run-Az containerapp env storage set -g $ResourceGroup -n $Environment --storage-name tokens `
    --storage-type AzureFile --azure-file-account-name $StorageAccount --azure-file-account-key $storageKey `
    --azure-file-share-name $Share --access-mode ReadWrite -o none

Write-Host "Container app $App"
$secretArgs = $cfg.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }
if (-not (Exists containerapp show -g $ResourceGroup -n $App)) { Run-Az containerapp create -g $ResourceGroup -n $App --environment $Environment --image $Image `
    --ingress external --target-port 8080 --transport auto `
    --cpu 0.25 --memory 0.5Gi --min-replicas 0 --max-replicas 1 `
    --secrets @secretArgs -o none }
else { Run-Az containerapp secret set -g $ResourceGroup -n $App --secrets @secretArgs -o none }

# Template with env vars (secretref) and the Azure Files volume; the CLI has no volume flags.
$template = @{
    properties = @{
        template = @{
            # Unique suffix forces a new revision, so a re-pushed :latest is actually pulled.
            revisionSuffix = 'r' + (Get-Date -Format 'yyMMddHHmmss')
            containers = @(@{
                name      = $App
                image     = $Image
                resources = @{ cpu = 0.25; memory = '0.5Gi' }
                env       = @(
                    @{ name = 'Volvo__ClientId';     secretRef = 'volvo-client-id' }
                    @{ name = 'Volvo__ClientSecret'; secretRef = 'volvo-client-secret' }
                    @{ name = 'Volvo__VccApiKey';    secretRef = 'volvo-vcc-api-key' }
                    @{ name = 'Volvo__Vin';          secretRef = 'volvo-vin' }
                    @{ name = 'Proxy__ApiKey';       secretRef = 'proxy-api-key' }
                    @{ name = 'Proxy__CommandKey';   secretRef = 'proxy-command-key' }
                    @{ name = 'Volvo__TokenPath';    value = '/data/tokens.json' }
                )
                volumeMounts = @(@{ volumeName = 'tokens'; mountPath = '/data' })
                probes = @(@{ type = 'Readiness'; httpGet = @{ path = '/health'; port = 8080 }; initialDelaySeconds = 1; periodSeconds = 1; timeoutSeconds = 1; failureThreshold = 48 })
            })
            volumes = @(@{ name = 'tokens'; storageType = 'AzureFile'; storageName = 'tokens'; mountOptions = 'uid=1654,gid=1654,dir_mode=0700,file_mode=0600' })
            scale   = @{ minReplicas = 0; maxReplicas = 1 }
        }
    }
}
$body = Join-Path $env:TEMP 'volvosoc-template.json'
$template | ConvertTo-Json -Depth 10 | Set-Content $body -Encoding utf8
$appId = Run-Az containerapp show -g $ResourceGroup -n $App --query id -o tsv
try { Run-Az rest --method patch --url "https://management.azure.com${appId}?api-version=2024-03-01" --body "@$body" -o none }
finally { Remove-Item $body -ErrorAction SilentlyContinue }

$fqdn = Run-Az containerapp show -g $ResourceGroup -n $App --query properties.configuration.ingress.fqdn -o tsv
Write-Host "`nDeployed: https://$fqdn/soc  (header X-Api-Key, or ?key=)"
Write-Host "Health:   https://$fqdn/health"
