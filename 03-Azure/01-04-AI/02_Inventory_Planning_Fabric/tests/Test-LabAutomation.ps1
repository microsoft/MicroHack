$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$tokens = $null
$errors = $null
$deployAst = $null
foreach ($path in @(
    "$root\labautomation\deploy-lab.ps1",
    "$root\labautomation\shared-deploy-lab.ps1",
    "$root\dev\run-local.ps1"
)) {
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
    if ($errors.Count) { throw "Parse errors in ${path}: $errors" }
    if ($path -like '*\deploy-lab.ps1') { $deployAst = $ast }
}
function Assert-True($Condition, $Message) {
    if (-not $Condition) { throw $Message }
}
function Start-Sleep { param($Seconds) }
function Update-LabToken { }
function Write-Warning { param($Message) $script:warnings.Add($Message) }

# Load the pieces of deploy-lab.ps1 that choose the region and capacity tier, without running the script.
function Get-DeployNode([scriptblock]$Predicate, [string]$What) {
    $node = $deployAst.Find($Predicate, $true)
    if (-not $node) { throw "$What not found in deploy-lab.ps1." }
    $node.Extent.Text
}
$tiersText = Get-DeployNode { param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$modelTiers' } 'Model tier assignment'
$variationsText = Get-DeployNode { param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$capacityVariations' } 'Variations scriptblock'
$blockerText = Get-DeployNode { param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-LabFabricBlocker' } 'Get-LabFabricBlocker'

$ModelName = 'gpt-5.4-mini'; $ModelVersion = '2026-03-17'; $ModelCapacity = 200; $ModelMinCapacity = 50
$SubscriptionId = 'sub'; $ResourceGroupName = 'rg'; $fabricCapacityName = 'invcapself'
$FabricSkuName = 'F4'; $fabricCu = 4; $fabricApi = 'api-version=2023-11-01'
$fabricLocations = @('swedencentral', 'norwayeast', 'francecentral')
. ([scriptblock]::Create($tiersText))
. ([scriptblock]::Create($variationsText))
. ([scriptblock]::Create($blockerText))
Assert-True (($modelTiers -join ',') -eq '200,100,50') "Unexpected model tiers: $($modelTiers -join ',')."

function Get-MhhFoundryModelCapacity {
    param($Location, $Model, $Version, $Sku, $Target, $Minimum, $AccountKind)
    $script:modelChecks++
    Assert-True ($Target -eq 200 -and $Minimum -eq 50 -and $Sku -eq 'GlobalStandard') 'Model check used the wrong tiers.'
    $script:plan
}
function Invoke-AzRestMethod {
    param($Method, $Path, $Payload)
    if ($Path -like '*/usages?*') {
        if ($script:usageStatus -ne 200) { return @{ StatusCode = $script:usageStatus; Content = '{}' } }
        return @{ StatusCode = 200; Content = (@{ value = @(@{ name = @{ value = 'CapacityQuota' }; limit = $script:fabricLimit; currentValue = $script:fabricUsed }) } | ConvertTo-Json -Depth 4) }
    }
    if ($Path -like '*/capacities/*') {
        if (-not $script:ownCapacity) { return @{ StatusCode = 404; Content = '{}' } }
        return @{ StatusCode = 200; Content = (@{ location = 'Sweden Central'; sku = @{ name = 'F4' } } | ConvertTo-Json) }
    }
    throw "Unexpected REST call: $Path"
}
function Test-Variations {
    param($Location = 'swedencentral', $Status = 'Fits', $Capacity = 200, $FabricLimit = 512, $FabricUsed = 0,
          $UsageStatus = 200, [switch]$OwnCapacity, [string]$Expected, [switch]$ExpectWarning, [switch]$ExpectNoModelCheck)
    $script:plan = @{ Status = $Status; Capacity = $Capacity; Reason = @{ Message = 'quota exhausted' } }
    $script:fabricLimit = $FabricLimit; $script:fabricUsed = $FabricUsed; $script:usageStatus = $UsageStatus
    $script:ownCapacity = [bool]$OwnCapacity; $script:modelChecks = 0
    $script:warnings = [System.Collections.Generic.List[string]]::new()
    $tiers = @(& $capacityVariations $Location | ForEach-Object { $_.chatCapacity }) -join ','
    Assert-True ($tiers -eq $Expected) "Expected tiers '$Expected'; got '$tiers' ($Location, $Status)."
    Assert-True ((@($script:warnings | Where-Object { $_ -like "Skipping region*" }).Count -gt 0) -eq [bool]$ExpectWarning) "Unexpected skip warning state: $($script:warnings -join ' | ')"
    if ($ExpectNoModelCheck) { Assert-True ($script:modelChecks -eq 0) 'Model quota was checked for a region without Fabric.' }
}
Test-Variations -Expected '200,100,50'
Test-Variations -Capacity 120 -Expected '100,50'
Test-Variations -Status 'Blocked' -Capacity 0 -Expected '' -ExpectWarning
Test-Variations -Status 'Unknown' -Capacity $null -Expected '200,100,50'
Test-Variations -Location 'westeurope' -Expected '' -ExpectWarning -ExpectNoModelCheck
Test-Variations -FabricLimit 8 -FabricUsed 6 -Expected '' -ExpectWarning -ExpectNoModelCheck
Test-Variations -FabricLimit 8 -FabricUsed 6 -OwnCapacity -Expected '200,100,50'
Test-Variations -UsageStatus 403 -Expected '200,100,50'
Write-Host 'PASS: PowerShell parsing and 8 region and capacity tier cases.'
Remove-Item Function:\Write-Warning
function Get-AzContext { @{ Subscription = @{ Id = 'test-subscription' } } }
function Get-AzResourceProvider {
    param($ProviderNamespace)
    @{ RegistrationState = if ($global:InventoryLabProviderTest.NeverReady) { 'Registering' } elseif (
        $global:InventoryLabProviderTest.Registered.Contains($ProviderNamespace)) { 'Registered' } else { 'NotRegistered' } }
}
function Register-AzResourceProvider {
    param($ProviderNamespace)
    $global:InventoryLabProviderTest.Registrations++
    [void]$global:InventoryLabProviderTest.Registered.Add($ProviderNamespace)
}
$global:InventoryLabProviderTest = @{
    Registered = [System.Collections.Generic.HashSet[string]]::new()
    Registrations = 0
    NeverReady = $false
}
& "$root\labautomation\shared-deploy-lab.ps1" -SubscriptionId 'test-subscription' -PreferredLocation @('test')
Assert-True ($global:InventoryLabProviderTest.Registered.Contains('Microsoft.BotService')) 'BotService was not registered.'
Assert-True ($global:InventoryLabProviderTest.Registrations -eq 5) 'Expected five provider registrations.'
& "$root\labautomation\shared-deploy-lab.ps1" -SubscriptionId 'test-subscription' -PreferredLocation @('test')
Assert-True ($global:InventoryLabProviderTest.Registrations -eq 5) 'Second run registered providers again.'
$caught = ''
try { & "$root\labautomation\shared-deploy-lab.ps1" -SubscriptionId 'wrong' -PreferredLocation @('test') }
catch { $caught = $_.Exception.Message }
Assert-True ($caught -like '*does not match*') 'Wrong subscription was not rejected.'
$global:InventoryLabProviderTest.NeverReady = $true
$caught = ''
try { & "$root\labautomation\shared-deploy-lab.ps1" -SubscriptionId 'test-subscription' -PreferredLocation @('test') }
catch { $caught = $_.Exception.Message }
Assert-True ($caught -like '*within 300 seconds*') 'Provider registration did not time out.'
Write-Host 'PASS: Provider registration, idempotency, context and timeout cases.'
Remove-Variable -Name InventoryLabProviderTest -Scope Global
