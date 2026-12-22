<#
.SYNOPSIS
Uploads the shared database backups from the repository to the backup storage account.

.DESCRIPTION
Runs on a VM of the shared resource group (started by shared-deploy-lab.ps1 via Azure Run Command). The VM is part of
the shared virtual network and resolves the storage account through the private endpoint and the private DNS zone,
which is not possible from the deployment runner outside the virtual network.
The VM authenticates with its system-assigned managed identity (Storage Blob Data Contributor on the storage account),
so neither a storage key nor a SAS token is needed. The backups are downloaded from the repository.
Existing blobs are overwritten.
#>

param(
    [Parameter(Mandatory)]
    [string] $StorageAccountName,

    [Parameter(Mandatory)]
    [string] $RepoBaseUrl,

    # Comma separated list of backup file names
    [Parameter(Mandatory)]
    [string] $BackupFileList,

    [string] $ContainerName = 'backups'
)

$logPath = 'C:\Windows\Temp\Upload-MIBackups.log'
Start-Transcript -Path $logPath -Append

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# Windows PowerShell 5.1 can otherwise negotiate an older TLS version.
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$blobHost = "$StorageAccountName.blob.core.windows.net"
$downloadDirectory = Join-Path $env:TEMP 'mh-sqlmod-databases'
New-Item -ItemType Directory -Path $downloadDirectory -Force | Out-Null

$addresses = [System.Net.Dns]::GetHostAddresses($blobHost) | ForEach-Object { $_.IPAddressToString }
Write-Host "$blobHost resolves to: $($addresses -join ', ')"

# The role assignment of the VM identity on the storage account can need a few minutes to propagate (HTTP 403 until then)
function Invoke-WithRetry {
    param([string] $Description, [scriptblock] $Action, [int] $MaxAttempts = 15)

    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        try {
            & $Action
            return
        }
        catch {
            if ($attempt -eq $MaxAttempts) { throw "$Description failed: $($_.Exception.Message)" }
            Write-Warning "$Description failed (attempt $attempt/$MaxAttempts): $($_.Exception.Message)"
            Start-Sleep -Seconds 30
        }
    }
}

function Get-StorageAccessToken {
    (Invoke-RestMethod -Headers @{ Metadata = 'true' } -UseBasicParsing `
        -Uri 'http://169.254.169.254/metadata/identity/oauth2/token?api-version=2018-02-01&resource=https%3A%2F%2Fstorage.azure.com%2F').access_token
}

foreach ($backupFile in ($BackupFileList -split ',' | Where-Object { $_ })) {
    $localFile = Join-Path $downloadDirectory $backupFile

    Write-Host "Downloading $backupFile ..."
    Invoke-WithRetry "Download of $backupFile" {
        Invoke-WebRequest -Uri "$($RepoBaseUrl.TrimEnd('/'))/Databases/$backupFile" -OutFile $localFile -UseBasicParsing
        if ((Get-Item -LiteralPath $localFile).Length -eq 0) { throw 'The downloaded file is empty.' }
    }

    Write-Host "Uploading $backupFile ..."
    Invoke-WithRetry "Upload of $backupFile" {
        Invoke-WebRequest -Method Put -Uri "https://$blobHost/$ContainerName/$backupFile" -InFile $localFile -UseBasicParsing `
            -Headers @{ Authorization = "Bearer $(Get-StorageAccessToken)"; 'x-ms-blob-type' = 'BlockBlob'; 'x-ms-version' = '2022-11-02' } | Out-Null
    }

    Remove-Item -LiteralPath $localFile -Force -ErrorAction SilentlyContinue
}

Write-Host 'All backups uploaded.'
Write-Output 'SCRIPT_RESULT=Success'

Stop-Transcript
