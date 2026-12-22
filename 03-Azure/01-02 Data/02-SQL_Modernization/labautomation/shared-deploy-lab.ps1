<#
.SYNOPSIS
Hook that runs once per subscription before any deploy-lab.ps1 run starts.
.DESCRIPTION
Hook that runs before the per-user deploy-lab.ps1 runs are started. It can be used to deploy shared resources on a subscription level
(e.g. a hub VNet) or to prepare the subscription once instead of once per lab (e.g. registering resource providers).
If it fails for any subscription, no deploy-lab.ps1 runs at all. Emitted HackboxCredential entries are stored for every lab in this subscription.
.PARAMETER SubscriptionId
Specifies the Azure subscription that contains the lab resources.
.PARAMETER PreferredLocation
Specifies the preferred Azure regions (ordered by preference) for resource deployment.
.PARAMETER AllowedEntraUserIds
Entra user object IDs of every participant holding a lab in this subscription.
#>
param(  
    [Parameter(Mandatory=$true)]
    [string]$SubscriptionId,

    [Parameter(Mandatory=$true)]
    [string[]]$PreferredLocation = @(),

    [Parameter(Mandatory=$false)]
    [string[]]$AllowedEntraUserIds = @()
)

$ErrorActionPreference = 'Stop'

# Step timings. Only Write-Host is used here: the pipeline output of this script carries the HackboxCredential entries.
$script:sharedTimings = [System.Collections.Generic.List[object]]::new()
$script:sharedStep = $null
$script:sharedStart = Get-Date

function Format-SharedDuration([timespan]$Duration) {
    '{0}:{1:00}:{2:00}' -f [int][math]::Floor($Duration.TotalHours), $Duration.Minutes, $Duration.Seconds
}

function Stop-SharedStep {
    if ($script:sharedStep) {
        $duration = (Get-Date) - $script:sharedStep.Start
        $script:sharedTimings.Add([pscustomobject]@{ Step = $script:sharedStep.Name; Duration = $duration })
        Write-Host "[Timing] $($script:sharedStep.Name) took $(Format-SharedDuration $duration)"
        $script:sharedStep = $null
    }
}

function Start-SharedStep([string]$Name) {
    Stop-SharedStep
    $script:sharedStep = @{ Name = $Name; Start = Get-Date }
}

function Write-SharedTimings {
    Stop-SharedStep
    if ($script:sharedTimings.Count -eq 0) { return }
    Write-Host "[Timing] Summary of shared-deploy-lab.ps1 (h:mm:ss):"
    foreach ($timing in $script:sharedTimings) {
        Write-Host ('[Timing]   {0}  {1}' -f (Format-SharedDuration $timing.Duration), $timing.Step)
    }
    Write-Host ('[Timing]   {0}  Total' -f (Format-SharedDuration ((Get-Date) - $script:sharedStart)))
}

# Show the timings also if a step fails
trap {
    Write-SharedTimings
    break
}

$scriptPath = Split-Path -Parent $MyInvocation.MyCommand.Definition
Write-Host "[$SubscriptionId] Running shared-deploy-lab.ps1 in $scriptPath"

Start-SharedStep 'Register resource providers'
# EXAMPLE: Register Resource Providers here if needed
$requiredProviders = @(
    "Microsoft.Compute",
    "Microsoft.Network",
    "Microsoft.Storage",
    "Microsoft.Sql",
    "Microsoft.SqlVirtualMachine",
    "Microsoft.DevTestLab",
    "Microsoft.OperationalInsights",
    "Microsoft.Insights",
    "Microsoft.HybridCompute",
    "Microsoft.GuestConfiguration",
    "Microsoft.HybridConnectivity",
    "Microsoft.AzureArcData"
)
foreach($provider in $requiredProviders) {
    $state = (Get-AzResourceProvider -ProviderNamespace $provider -ErrorAction SilentlyContinue | Select-Object -First 1).RegistrationState
    if($state -ne "Registered") {
        Write-Host "[$SubscriptionId] Registering resource provider: $provider"
        Register-AzResourceProvider -ProviderNamespace $provider -ErrorAction Stop
    }
    else {
        Write-Host "[$SubscriptionId] Resource provider $provider is already registered."
    }
}

try {
    $registrationState = Get-AzProviderFeature -ProviderNamespace Microsoft.Network -FeatureName AllowBringYourOwnPublicIpAddress
    If ($registrationState.RegistrationState -ne "Registered") {
        Register-AzProviderFeature -ProviderNamespace Microsoft.Network -FeatureName AllowBringYourOwnPublicIpAddress
    }
}
catch {
    Write-Host "Could not register AllowBringYourOwnPublicIpAddress." -ForegroundColor Red
}

# EXAMPLE: shared resources, e.g. hub networks, bastion host, etc. can be deployed here...
# no resource group is pre-created for this hook, so pick your own name and never use a participant's resource group
$environmentName = "sqlhack"  # template produces rg-sqlhack-shared
$sharedResourceGroup = "rg-${environmentName}-shared"
$adminUsername = "DemoUser"
$adminPassword = New-MhhStablePassword -Purpose 'vm-admin' -SubscriptionId $SubscriptionId -ResourceGroupName "Default"
$sqlMiAdminUsername = "DemoUser"
$sqlMiAdminPassword = New-MhhStablePassword -Purpose 'sqlmi-admin' -SubscriptionId $SubscriptionId -ResourceGroupName "Default"
$modernSQLName = "modernSQL2022"
$sharedDatabases = @("LocalMasterDataDB.bak", "SharedMasterDataDB.bak", "TenantDataDB.bak", "GlobalDataDB.bak", "TenantCRM.bak")
$backupContainerName = "backups"

# The managed instance is only reachable from inside the virtual network. T-SQL against it is therefore run on a VM
# of the shared resource group via Azure Run Command. The script must end with SCRIPT_RESULT=Success.
function Invoke-SharedVmScript {
    param(
        [Parameter(Mandatory)][string]$VmName,
        [Parameter(Mandatory)][string]$ScriptPath,
        [hashtable]$Parameter = @{}
    )

    $runCommandParameters = @{}
    if ($Parameter.Count -gt 0) { $runCommandParameters.Parameter = $Parameter }

    $maxAttempts = 5
    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
        try {
            Write-Host "Running $(Split-Path -Leaf $ScriptPath) on $VmName (attempt $attempt/$maxAttempts)..."
            $runResult = Invoke-AzVMRunCommand -ResourceGroupName $sharedResourceGroup -VMName $VmName -CommandId 'RunPowerShellScript' -ScriptPath $ScriptPath @runCommandParameters -ErrorAction Stop
            $output = ($runResult.Value | ForEach-Object { $_.Message }) -join [Environment]::NewLine
            Write-Host $output
            if ($output -notmatch 'SCRIPT_RESULT=Success') {
                throw "$(Split-Path -Leaf $ScriptPath) did not finish successfully."
            }
            return
        }
        catch {
            if ($attempt -eq $maxAttempts) { throw }
            Write-Host "Run command failed: $($_.Exception.Message). Retrying in 60 seconds..." -ForegroundColor Yellow
            Start-Sleep -Seconds 60
        }
    }
}


# deploy shared resources in the shared resource group (do not forget to assign the correct rbac roles to the allowed Entra users)
# Invoke-MhhDeploymentWithRegionFallback creates/recreates the resource group, re-grants Owner and falls back to the next region
$templatePath = Join-Path $scriptPath "infra"
$template = Join-Path $templatePath "main-shared.bicep"
Write-Host "[$SubscriptionId] Deploying shared resources from template $template to resource group $sharedResourceGroup"

Write-Host $AllowedEntraUserIds

#Check if shared-rg was successfully deployed already
$SkipSharedDeployment = $false
$rg = Get-AzResourceGroup -Name $sharedResourceGroup -ErrorAction SilentlyContinue
if ($rg) {
    if ($null -eq $rg.Tags) {
        $tags = @{}
    }
    else {
        $tags = $rg.Tags
    }
    if ($tags["microhack-shared-deployment"] -eq "Succeeded") {
        $SkipSharedDeployment = $true
    }
}

if ($SkipSharedDeployment) {
    $managedInstance = Get-AzSqlInstance -ResourceGroupName $sharedResourceGroup -ErrorAction SilentlyContinue | Select-Object -First 1
    $managedInstanceName = $managedInstance.ManagedInstanceName
    $managedInstanceFQDN = $managedInstance.FullyQualifiedDomainName

    @{"HackboxCredential" = @{name = 'SQLMI FQDN'; value = $managedInstanceFQDN; note = 'FQDN of SQLMI'; group = 'Lab-General'}}
    @{"HackboxCredential" = @{name = 'Modern SQL Server Name'; value = $modernSQLName; note = 'Name of the SQL Server 2022 VM (prepared for Azure Arc onboarding via the Azure portal)'; group = 'Lab-General'}}

    @{"HackboxCredential" = @{name = 'VM User Name'; value = $adminUsername; note = 'Username to connect for every VM'; group = 'Lab-Credentials'}}
    @{"HackboxCredential" = @{name = 'VM User Password'; value = $adminPassword; note = 'Password to connect to every VM'; group = 'Lab-Credentials'}}
    @{"HackboxCredential" = @{name = 'SQLMI User Name'; value = $sqlMiAdminUsername; note = 'Username to connect to SQLMI'; group = 'Lab-Credentials'}}
    @{"HackboxCredential" = @{name = 'SQLMI User Password'; value = $sqlMiAdminPassword; note = 'Password to connect to SQLMI'; group = 'Lab-Credentials'}}

    return
}


# SQL MI reports a missing vCore quota only at the end of a long deployment.
# Regions that cannot host the deployment are therefore skipped up front.
function Get-ManagedInstanceVCoreQuotaLeft {
    param([string]$SubscriptionId, [string]$Location)

    $response = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$SubscriptionId/providers/Microsoft.Sql/locations/$Location/usages?api-version=2021-11-01" -ErrorAction Stop
    if ($response.StatusCode -ne 200) { throw "HTTP $($response.StatusCode)" }

    $usage = ($response.Content | ConvertFrom-Json).value | Where-Object { $_.name -eq 'SubscriptionSQLManagedInstanceStandardSeriesVCoreQuota' } | Select-Object -First 1
    if (-not $usage) { throw 'quota entry not found' }
    [double]$usage.properties.limit - [double]$usage.properties.currentValue
}

function Get-ProviderResourceTypeLocations {
    param([string]$SubscriptionId, [string]$Namespace, [string]$ResourceType)

    $response = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$SubscriptionId/providers/${Namespace}?api-version=2021-04-01" -ErrorAction Stop
    if ($response.StatusCode -ne 200) { throw "HTTP $($response.StatusCode)" }

    $type = ($response.Content | ConvertFrom-Json).resourceTypes | Where-Object { $_.resourceType -eq $ResourceType } | Select-Object -First 1
    if (-not $type) { throw "resource type $Namespace/$ResourceType not found" }
    @($type.locations | ForEach-Object { ($_ -replace '\s', '').ToLowerInvariant() })
}

Start-SharedStep 'Preflight (region checks, quota)'
$vCoresMatch = Select-String -Path $template -Pattern '^\s*param\s+managedInstanceVCores\s+int\s*=\s*(\d+)' | Select-Object -First 1
$requiredVCores = if ($vCoresMatch) { [int]$vCoresMatch.Matches[0].Groups[1].Value } else { 8 }

# The SQL Server 2022 VM needs the SQL IaaS extension (the VM is registered with it first), which is not available in every region
$sqlVmLocations = $null
try { $sqlVmLocations = Get-ProviderResourceTypeLocations -SubscriptionId $SubscriptionId -Namespace 'Microsoft.SqlVirtualMachine' -ResourceType 'sqlVirtualMachines' }
catch { Write-Host "[$SubscriptionId] Availability of Microsoft.SqlVirtualMachine could not be checked ($($_.Exception.Message))." -ForegroundColor Yellow }

$usableLocations = @()
foreach ($candidate in $PreferredLocation) {
    $apiLocation = ($candidate -replace '\s', '').ToLowerInvariant()
    if ($sqlVmLocations -and $sqlVmLocations -notcontains $apiLocation) {
        Write-Host "[$SubscriptionId] $candidate`: skipped, Microsoft.SqlVirtualMachine/sqlVirtualMachines is not available in this region." -ForegroundColor Yellow
        continue
    }
    try {
        $quotaLeft = Get-ManagedInstanceVCoreQuotaLeft -SubscriptionId $SubscriptionId -Location $apiLocation
        if ($quotaLeft -ge $requiredVCores) {
            Write-Host "[$SubscriptionId] $candidate`: SQL MI vCore quota left $quotaLeft (need $requiredVCores)."
            $usableLocations += $candidate
        }
        else {
            Write-Host "[$SubscriptionId] $candidate`: skipped, SQL MI vCore quota left $quotaLeft but $requiredVCores needed." -ForegroundColor Yellow
        }
    }
    catch {
        Write-Host "[$SubscriptionId] $candidate`: quota could not be checked ($($_.Exception.Message)), keeping the region." -ForegroundColor Yellow
        $usableLocations += $candidate
    }
}
if ($usableLocations.Count -eq 0) {
    throw "None of the preferred regions ($($PreferredLocation -join ', ')) can host the shared deployment (SQL Managed Instance vCore quota of $requiredVCores vCores and SQL IaaS extension availability). Request quota or add another region."
}
$PreferredLocation = $usableLocations

New-AzResourceGroup -Name $sharedResourceGroup -Location $PreferredLocation[0] -Force -ErrorAction Stop

$tags = @{
    SecurityControl = "Ignore"
}

Write-Host "Calling Invoke-MhhDeploymentWithRegionFallback ..."
Start-SharedStep 'Shared infrastructure deployment (Invoke-MhhDeploymentWithRegionFallback)'

# VM sizes in order of preference. The helper passes the parameter hashtable by reference and runs the PreDeployHook after the
# resource group was (re)created in a region, so the hook can set the region and the first size that is available there.
$modernSqlVmSizes = @('Standard_D2s_v5', 'Standard_D2s_v4', 'Standard_D2as_v5')

$sharedDeploymentParameters = @{
    environmentName                     = $environmentName  # z.B. "sqlhack"
    location                            = $PreferredLocation[0]
    modernSqlVmSize                     = $modernSqlVmSizes[0]
    adminUsername                       = $adminUsername
    adminPassword                       = $adminPassword
    sqlMiAdminUsername                  = $sqlMiAdminUsername
    sqlMiAdminPassword                  = $sqlMiAdminPassword
    modernSQLName                       = $modernSQLName
}

$result = Invoke-MhhDeploymentWithRegionFallback `
    -PreferredLocations      $PreferredLocation `
    -RgOwnerEntraObjectIds   @($AllowedEntraUserIds) `
    -ResourceGroupName       $sharedResourceGroup `
    -CleanupTimeoutSeconds   1800 `
    -TemplateFile            $template `
    -Tag                     $tags `
    -TemplateParameterObject $sharedDeploymentParameters `
    -PreDeployHook {
        param($Location)

        $sharedDeploymentParameters.location = $Location

        $vmSkus = @(Get-AzComputeResourceSku -Location $Location | Where-Object { $_.ResourceType -eq 'virtualMachines' -and $_.Name -in $modernSqlVmSizes })
        $vmUsages = @(Get-AzVMUsage -Location $Location)
        $totalCores = $vmUsages | Where-Object { $_.Name.Value -eq 'cores' }

        $chosenSize = $null
        foreach ($size in $modernSqlVmSizes) {
            $sku = $vmSkus | Where-Object { $_.Name -eq $size } | Select-Object -First 1
            if (-not $sku -or ($sku.Restrictions | Where-Object { $_.Type -eq 'Location' })) { continue }

            $vCpus = [int](($sku.Capabilities | Where-Object { $_.Name -eq 'vCPUs' }).Value)
            $family = $vmUsages | Where-Object { $_.Name.Value -eq $sku.Family }
            if ($family -and ($family.Limit - $family.CurrentValue) -lt $vCpus) { continue }
            if ($totalCores -and ($totalCores.Limit - $totalCores.CurrentValue) -lt $vCpus) { continue }

            $chosenSize = $size
            break
        }

        if ($chosenSize) {
            $sharedDeploymentParameters.modernSqlVmSize = $chosenSize
            Write-Host "[$SubscriptionId] $Location`: Modern SQL VM size $chosenSize."
        }
        else {
            Write-Warning "[$SubscriptionId] $Location`: none of the VM sizes ($($modernSqlVmSizes -join ', ')) is available with enough quota; the deployment will fail and the next region is tried."
        }
    }

Write-Host "[$SubscriptionId] Result: $($result)"

# You can send back information to the hackbox console (credentials) - Simply return a hashtable like this:
# Note: everything returned here is shown to EVERY participant in this subscription, so never emit per-participant secrets.
# @{"HackboxCredential" = @{ name = "AdminPassword" ; value = "TopSecret"; note = "Useful info here" }}

$managedInstance = Get-AzSqlInstance -ResourceGroupName $sharedResourceGroup -ErrorAction SilentlyContinue | Select-Object -First 1
$managedInstanceName = $managedInstance.ManagedInstanceName
$managedInstanceFQDN = $managedInstance.FullyQualifiedDomainName

@{"HackboxCredential" = @{name = 'SQLMI FQDN'; value = $managedInstanceFQDN; note = 'FQDN of SQLMI'; group = 'Lab-General'}}
@{"HackboxCredential" = @{name = 'Modern SQL Server Name'; value = $modernSQLName; note = 'Name of the SQL Server 2022 VM (prepared for Azure Arc onboarding via the Azure portal)'; group = 'Lab-General'}}

@{"HackboxCredential" = @{name = 'VM User Name'; value = $adminUsername; note = 'Username to connect for every VM'; group = 'Lab-Credentials'}}
@{"HackboxCredential" = @{name = 'VM User Password'; value = $adminPassword; note = 'Password to connect to every VM'; group = 'Lab-Credentials'}}
@{"HackboxCredential" = @{name = 'SQLMI User Name'; value = $sqlMiAdminUsername; note = 'Username to connect to SQLMI'; group = 'Lab-Credentials'}}
@{"HackboxCredential" = @{name = 'SQLMI User Password'; value = $sqlMiAdminPassword; note = 'Password to connect to SQLMI'; group = 'Lab-Credentials'}}

#Restore the shared databases and configure the SQLMI (the SQL Server 2016 legacy VM is replaced by SQL Server 2017 on every team VM)
Start-SharedStep 'Upload database backups to the storage account'
Write-Host "Uploading database backups to the storage account..."
$storageAccountName = (Get-AzStorageAccount -ResourceGroupName $sharedResourceGroup -ErrorAction Stop | Select-Object -First 1).StorageAccountName

# The deployment runner cannot resolve the name of the storage account (private endpoint setup), so the upload runs on the VM
# inside the virtual network. The VM uses its managed identity (Storage Blob Data Contributor), so no key or SAS is involved.

# The backups are downloaded from the repoBaseURL default of main-shared.bicep, so the URL is maintained in the Bicep files only
$repoBaseURL = $null
$repoBaseUrlMatch = Select-String -Path $template -Pattern "^\s*param\s+repoBaseURL\s+string\s*=\s*'([^']+)'" | Select-Object -First 1
if ($repoBaseUrlMatch) { $repoBaseURL = $repoBaseUrlMatch.Matches[0].Groups[1].Value.TrimEnd('/') }
if (-not $repoBaseURL) { throw "No repoBaseURL default found in $template." }

Invoke-SharedVmScript -VmName $modernSQLName -ScriptPath (Join-Path $scriptPath "scripts\Upload-MIBackups.ps1") -Parameter @{
    StorageAccountName = $storageAccountName
    RepoBaseUrl        = $repoBaseURL
    BackupFileList     = ($sharedDatabases -join ',')
    ContainerName      = $backupContainerName
}

Start-SharedStep 'Restore the databases on the managed instance'
Invoke-SharedVmScript -VmName $modernSQLName -ScriptPath (Join-Path $scriptPath "scripts\Restore-MIDatabases.ps1") -Parameter @{
    StorageAccountName    = $storageAccountName
    ManagedInstanceServer = $managedInstanceFQDN
    sqlusername           = $sqlMiAdminUsername
    sqlpassword           = $sqlMiAdminPassword
}
Start-SharedStep 'Configure the managed instance (Configure-SQLMI.ps1)'
Invoke-SharedVmScript -VmName $modernSQLName -ScriptPath (Join-Path $scriptPath "scripts\Configure-SQLMI.ps1") -Parameter @{
    ManagedInstanceServer = $managedInstanceFQDN
    sqlusername           = $sqlMiAdminUsername
    sqlpassword           = $sqlMiAdminPassword
}

Start-SharedStep 'Directory Readers for the managed identity of the MI'
[string]$managedInstanceResourceId = $managedInstance.Id
#$managedInstancePrincipalId = $managedInstance.Identity.PrincipalId

try {
    Write-Host "Connecting to MGraph..."
    $token = (Get-AzAccessToken -ResourceTypeName MSGraph).Token
    Connect-MgGraph -AccessToken $token -NoWelcome -Erroraction Stop
    Write-Host "Calling Set-MhhManagedIdentityRoleMember for $managedInstanceResourceId ..."
    $return = Set-MhhManagedIdentityRoleMember -ResourceId $managedInstanceResourceId
    Write-Host "Calling Set-MhhManagedIdentityRoleMember returned $return ..."
}
catch {
    Write-Host "Failed to grant 'Directory Readers' to Managed Identity of $managedInstanceFQDN." -ForegroundColor Red
    Write-Host $return
    $ErrorString = $_ | format-list -force | Out-String
    Write-Error "ERR: $ErrorString"
}

Start-SharedStep 'Entra ID admin on the managed instance'
Start-Sleep -Seconds 30

try {
    $FirstLabUser = Get-MhhLabUser -UserId @($AllowedEntraUserIds) | Where-Object { $_.ShortName.ToLower() -match "labuser-[0-9]{4}"} | Sort-Object -Property ShortName | Select-Object -First 1
    #Fallback for local testing
    if (!($FirstLabUser) -and @($AllowedEntraUserIds).Count -eq 1) {
        Write-Host "No lab user found, using fallback for local testing..."
        $FirstLabUser = Get-MhhLabUser -UserId @($AllowedEntraUserIds)[0]
    }
    $SQLMiEntraAdmin = Get-AzADUser -ObjectId $FirstLabUser.Id -ErrorAction Stop
    # Entra Admin auf der MI setzen
    #$return = Set-AzSqlInstanceActiveDirectoryAdministrator `
    #    -ResourceGroupName $sharedResourceGroup `
    #    -InstanceName $managedInstance.ManagedInstanceName `
    #    -DisplayName $SQLMiEntraAdmin.DisplayName `
    #    -ObjectId $SQLMiEntraAdmin.Id -ErrorAction Stop
    
    Write-Host "Configuring $($SQLMiEntraAdmin.UserPrincipalName) as Entra ID Admin for SQLMI ..."
    # Concatenate the query string; "$var?api-version=..." interpolates as a scoped variable.
    $adminPath = $managedInstance.Id + '/administrators/ActiveDirectory?api-version=2023-08-01-preview'
    $payload = @{
        properties = @{
            administratorType = 'ActiveDirectory'
            login             = $SQLMiEntraAdmin.UserPrincipalName
            sid               = $SQLMiEntraAdmin.Id
            tenantId          = (Get-AzContext).Tenant.Id
        }
    } | ConvertTo-Json -Depth 5
    $resp = Invoke-AzRestMethod -Method PUT -Path $adminPath -Payload $payload
    Write-Host "Configuring $($SQLMiEntraAdmin.UserPrincipalName) as Entra ID Admin for SQLMI returned $($resp.StatusCode) ..."
    if ($resp.StatusCode -notin 200, 201, 202) {
        throw "Set MI Entra admin failed (HTTP $($resp.StatusCode)): $($resp.Content)"
    }
}
catch {
    Write-Host "Failed to set Entra ID Admin on $managedInstanceFQDN." -ForegroundColor Red
    $ErrorString = $_ | format-list -force | Out-String
    Write-Error "ERR: $ErrorString"
}

$timeoutSeconds = 120
$pollIntervalSeconds = 10
$found = $false
for ($elapsed = 0; $elapsed -lt $timeoutSeconds; $elapsed += $pollIntervalSeconds)
{
    Write-Host "Checking Entra ID Admin ($elapsed seconds)..."
    Update-MhhToken
    try
    {
        $admin = Get-AzSqlInstanceActiveDirectoryAdministrator `
            -ResourceGroupName $sharedResourceGroup `
            -InstanceName $managedInstanceName `
            -ErrorAction Stop
        Write-Host "Expected Admin (ID): $($SQLMiEntraAdmin.Id) - Current Admin (ID): $($admin.ObjectId)"
        if ($admin.ObjectId -eq $SQLMiEntraAdmin.Id)
        {
            Write-Host "Expected Entra ID Admin is configured."

            $found = $true
            break
        }
    }
    catch
    {
        Write-Host "No Entra ID Admin configured yet."
    }
    Start-Sleep -Seconds $pollIntervalSeconds
}
if (-not $found)
{
    throw "Expected Entra ID Admin was not configured within 2 minutes."
}

Start-SharedStep 'Diagnostic settings (Log Analytics)'
# Az.Monitor announces that the -Log/-Metric parameters of New-AzDiagnosticSetting change from arrays to lists. Our arrays
# are converted to either type automatically, so the code needs no change; only the announcement is silenced for this block.
$previousBreakingChangeWarnings = $env:SuppressAzurePowerShellBreakingChangeWarnings
$env:SuppressAzurePowerShellBreakingChangeWarnings = 'true'
#Configure Log Settings for SQLMI
$ErrorOccurred = $false
try {

    $databaseName   = "TenantCRM"
    $workspaceName  = "sqlhack-loganalytics"
    $workspace = Get-AzOperationalInsightsWorkspace -ResourceGroupName $sharedResourceGroup -Name $WorkspaceName -ErrorAction Stop
    $workspaceResourceId = $workspace.ResourceId

    #----------------------------------------------------------
    # Managed Instance
    #----------------------------------------------------------
    $miCategories = Get-AzDiagnosticSettingCategory -ResourceId $managedInstance.Id
    $miLogs = @()
    foreach ($category in $miCategories)
    {
        if ($category.CategoryType -eq "Logs")
        {
            $miLogs += New-AzDiagnosticSettingLogSettingsObject -Enabled $true -Category $category.Name
        }
    }
    $miMetrics = @()
    foreach ($category in $miCategories)
    {
        if ($category.CategoryType -eq "Metrics")
        {
            $miMetrics += New-AzDiagnosticSettingMetricSettingsObject -Enabled $true -Category $category.Name
        }
    }
    New-AzDiagnosticSetting -Name "sqlmi-alllogs" -ResourceId $managedInstance.Id -WorkspaceId $workspaceResourceId -Log $miLogs -Metric $miMetrics -ErrorAction Stop

    #----------------------------------------------------------
    # Datenbank TENANTCRM
    #----------------------------------------------------------
    $db = Get-AzResource -ResourceType "Microsoft.Sql/managedInstances/databases" | Where-Object { $_.Name -eq "$managedInstanceName/$databaseName" }
    if (-not $db)
    {
        throw "Datenbank $databaseName wurde nicht gefunden."
    }
    $dbCategories = Get-AzDiagnosticSettingCategory -ResourceId $db.ResourceId
    $dbLogs = @()
    foreach ($category in $dbCategories)
    {
        if ($category.CategoryType -eq "Logs")
        {
            $dbLogs += New-AzDiagnosticSettingLogSettingsObject -Enabled $true -Category $category.Name
        }
    }
    $dbMetrics = @()
    foreach ($category in $dbCategories)
    {
        if ($category.CategoryType -eq "Metrics")
        {
            $dbMetrics += New-AzDiagnosticSettingMetricSettingsObject -Enabled $true -Category $category.Name
        }
    }
    New-AzDiagnosticSetting -Name "$databaseName-alllogs" -ResourceId $db.ResourceId -WorkspaceId $workspaceResourceId -Log $dbLogs -Metric $dbMetrics -ErrorAction Stop
}
catch {
    Write-Host "Could not configure log settings."
    $ErrorString = $_ | format-list -force | Out-String
    Write-Error "ERR: $ErrorString"
    $ErrorOccurred = $true
}
finally {
    $env:SuppressAzurePowerShellBreakingChangeWarnings = $previousBreakingChangeWarnings
}
if ($ErrorOccurred) {
    throw "Errors occurred during log settings configuration. Please check the logs for details."
}

# Make the SQL Server 2022 VM "Arc ready" so that participants can onboard it with the Azure Arc portal script.
# This is optional and runs separately: remove this call and run tools\Initialize-ArcReadyVm.ps1 by hand later instead.
Start-SharedStep 'Prepare the SQL Server 2022 VM for Azure Arc'
Write-Host "Preparing $modernSQLName for Azure Arc onboarding..."
& (Join-Path $scriptPath "tools\Initialize-ArcReadyVm.ps1") -SubscriptionId $SubscriptionId -SharedResourceGroupName $sharedResourceGroup -VmName $modernSQLName | Out-Null

$rg = Get-AzResourceGroup -Name $sharedResourceGroup -ErrorAction SilentlyContinue
$tags = $rg.Tags
$tags["microhack-shared-deployment"] = "Succeeded"
Set-AzResourceGroup -Name $sharedResourceGroup -Tags $tags | Out-Null

Write-SharedTimings
