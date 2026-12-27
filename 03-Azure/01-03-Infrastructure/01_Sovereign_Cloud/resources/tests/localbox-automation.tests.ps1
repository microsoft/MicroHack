BeforeAll {
    $resourceRoot = (Resolve-Path "$PSScriptRoot/..").Path
    . "$resourceRoot/../labautomation/localbox-automation.ps1"
    . "$resourceRoot/invoke-localbox-automation.ps1"
    function Update-MhhToken {}
    function az {}
    function Invoke-AzRestMethod { param($Path, $Method, $Payload) }
    function Get-AzAccessToken { param($ResourceUrl) }
    function Get-AzRoleAssignment { param($ObjectId, $RoleDefinitionName, $Scope) }
    function New-AzRoleAssignment { param($ObjectId, $RoleDefinitionName, $Scope) }
    $subscription = '10000000-0000-0000-0000-000000000001'
    $group = '20000000-0000-0000-0000-000000000001'
    $identity = '30000000-0000-0000-0000-000000000001'
    $scope = "/subscriptions/$subscription/resourceGroups/rg-localbox-shared"
    $vmId = "$scope/providers/Microsoft.Compute/virtualMachines/LocalBox-Client"
    $storageId = "$scope/providers/Microsoft.Storage/storageAccounts/localbox123"
    $suite = @{ Passed = 1; Failed = 0; Skipped = 0; NotRun = 0 }
    $xml = '<test-results name="Pester"><test-suite><results><test-case name="ready" executed="True" result="Success" /></results></test-suite></test-results>'
}

Describe 'Token-aware LocalBox polling' {
    BeforeEach { Mock Update-MhhToken {}; Mock Start-Sleep {} }
    It 'refreshes credentials on every poll, including completion' {
        $counter = @{ Value = 0 }
        Wait-LocalBoxAutomation -Phase test -TimeoutSeconds 60 -Probe {
            $counter.Value++
            @{ Ready = $counter.Value -eq 3; Detail = 'waiting' }
        } | Out-Null
        Should -Invoke Update-MhhToken -Times 3 -Exactly
        Should -Invoke Start-Sleep -Times 2 -Exactly
    }
    It 'fails instead of returning success on timeout' {
        { Wait-LocalBoxAutomation -Phase test -TimeoutSeconds 0 -Probe { @{ Ready = $false } } } | Should -Throw '*Timed out*'
    }
    It 'does not continue with failed token refresh' {
        Mock Update-MhhToken { throw 'Token refresh failed' }
        { Wait-LocalBoxAutomation -Phase test -TimeoutSeconds 60 -Probe { throw 'Should not run' } } | Should -Throw '*Token refresh failed*'
        Should -Invoke Start-Sleep -Times 0
    }
    It 'propagates CLI errors and malformed JSON' {
        Mock az { $global:LASTEXITCODE = 1; 'AuthorizationFailed' }
        { Invoke-LocalBoxAutomationAz @('resource', 'list') } | Should -Throw '*AuthorizationFailed*'
        Mock az { $global:LASTEXITCODE = 0; 'not JSON' }
        { Invoke-LocalBoxAutomationAz @('resource', 'list') } | Should -Throw
    }
    It 'separates native stderr progress from JSON and surfaces it as a warning' {
        Mock Write-Warning {}
        Mock az {
            $global:LASTEXITCODE = 0
            [System.Management.Automation.ErrorRecord]::new([Exception]::new('Alive[###] 100%'), 'NativeCommandError',
                [System.Management.Automation.ErrorCategory]::NotSpecified, $null)
            '{"state":"Succeeded"}'
        }
        (Invoke-LocalBoxAutomationAz @('resource', 'show')).state | Should -Be 'Succeeded'
        Should -Invoke Write-Warning -Times 1 -Exactly -ParameterFilter { $Message -like '*Alive*' }
    }
    It 'does not parse or return command metadata in explicit no-output mode' {
        Mock az { $global:LASTEXITCODE = 0; 'Non-JSON command output' }
        @(Invoke-LocalBoxAutomationAz @('storage', 'blob', 'download') -NoOutput).Count | Should -Be 0
        Should -Invoke az -Times 1 -Exactly -ParameterFilter {
            $args[[array]::IndexOf($args, '--output') + 1] -eq 'none'
        }
    }
    It 'still propagates failed commands in no-output mode' {
        Mock az { $global:LASTEXITCODE = 1; 'AuthorizationPermissionMismatch' }
        { Invoke-LocalBoxAutomationAz @('storage', 'blob', 'download') -NoOutput } |
            Should -Throw '*AuthorizationPermissionMismatch*'
    }
    It 'adds operation context to malformed JSON without echoing raw output' {
        Mock az { $global:LASTEXITCODE = 0; 'private diagnostic payload' }
        $failure = { Invoke-LocalBoxAutomationAz @('resource', 'list') } | Should -Throw '*az resource list*invalid JSON*' -PassThru
        $failure.Exception.Message | Should -Not -Match 'private diagnostic payload'
    }
    It 'treats only an allowed 404 as absence' {
        Mock Invoke-AzRestMethod { @{ StatusCode = 404; Content = '' } }
        Invoke-LocalBoxAutomationRequest -Path '/test' -AllowNotFound | Should -BeNullOrEmpty
        { Invoke-LocalBoxAutomationRequest -Path '/test' } | Should -Throw '*404*'
        Mock Invoke-AzRestMethod { @{ StatusCode = 403; Content = 'Denied' } }
        { Invoke-LocalBoxAutomationRequest -Path '/test' -AllowNotFound } | Should -Throw '*403*'
    }
}

Describe 'Nested deployment gate' {
    BeforeEach {
        Mock Update-MhhToken {}
        Mock Start-Sleep {}
        Mock Invoke-LocalBoxAutomationAz {
            switch ($Arguments[0]) {
                'deployment' { @{ name = 'localcluster-deploy'; properties = @{ provisioningState = 'Succeeded' } } }
                'resource' {
                    if ($Arguments[1] -eq 'list') {
                        foreach ($type in @('Microsoft.AzureStackHCI/clusters', 'Microsoft.ResourceConnector/appliances', 'Microsoft.ExtendedLocation/customLocations')) {
                            @{ type = $type; id = "/$type/test" }
                        }
                    }
                    else {
                        @{ properties = @{ provisioningState = 'Succeeded'; connectivityStatus = 'Connected'; status = 'Running'
                            clusterExtensionIds = @('/test/hybridaksextension') } }
                    }
                }
            }
        }
    }
    It 'requires cluster deployment, connectivity, bridge, custom location and extension' {
        Wait-LocalBoxNestedDeployment -SubscriptionId $subscription -ResourceGroupName rg-localbox-shared -TimeoutSeconds 1
        Should -Invoke Invoke-LocalBoxAutomationAz -Times 6 -Exactly
    }
    It 'rejects a failed nested deployment rather than continuing preparation' {
        Mock Invoke-LocalBoxAutomationAz { @{ name = 'localcluster-deploy'; properties = @{ provisioningState = 'Failed' } } } -ParameterFilter { $Arguments[0] -eq 'deployment' }
        { Wait-LocalBoxNestedDeployment -SubscriptionId $subscription -ResourceGroupName rg-localbox-shared -TimeoutSeconds 0 } | Should -Throw '*Nested deployment*failed*'
    }
    It 'does not equate ARM success with cluster connectivity' {
        Mock Invoke-LocalBoxAutomationAz { @{ properties = @{ provisioningState = 'Succeeded'; connectivityStatus = 'Disconnected' } } } -ParameterFilter {
            $Arguments[1] -eq 'show' -and $Arguments[3] -match 'AzureStackHCI'
        }
        { Wait-LocalBoxNestedDeployment -SubscriptionId $subscription -ResourceGroupName rg-localbox-shared -TimeoutSeconds 0 } | Should -Throw '*connectivity*'
    }
    It 'stops on failed hybrid extension' {
        Mock Invoke-LocalBoxAutomationAz { @{ properties = @{ provisioningState = 'Failed' } } } -ParameterFilter {
            $Arguments[1] -eq 'show' -and $Arguments[3] -match 'hybridaksextension'
        }
        { Wait-LocalBoxNestedDeployment -SubscriptionId $subscription -ResourceGroupName rg-localbox-shared -TimeoutSeconds 0 } | Should -Throw '*hybridaksextension*failed*'
    }
}

Describe 'Imported-content package and PS7 bootstrap' {
    BeforeEach { Mock Invoke-WebRequest { throw 'Unexpected download for a complete local checkout.' } }
    It 'packages local content without fetching a moving GitHub branch' {
        $one = New-Item -ItemType Directory -Path "$TestDrive/one"
        $two = New-Item -ItemType Directory -Path "$TestDrive/two"
        $first = New-LocalBoxAutomationPackage $resourceRoot $one.FullName
        $second = New-LocalBoxAutomationPackage $resourceRoot $two.FullName
        $first.Hash | Should -Be $second.Hash
        $first.Hash | Should -Match '^[a-f0-9]{64}$'
        Expand-Archive "$TestDrive/one/package.zip" "$TestDrive/extracted"
        Test-Path "$TestDrive/extracted/tests/localbox.health.tests.ps1" | Should -BeTrue
        (Get-FileHash "$TestDrive/extracted/prepare-localbox.ps1").Hash | Should -Be (Get-FileHash "$resourceRoot/prepare-localbox.ps1").Hash
        $command = New-LocalBoxGuestCommand -Configuration @{ RunId = [guid]::NewGuid().ToString(); AksAdminGroupObjectId = $group } -Archive $first.Archive
        $errors = $null
        [void][Management.Automation.Language.Parser]::ParseInput($command, [ref]$null, [ref]$errors)
        $errors.Count | Should -Be 0
        $command | Should -Match 'PowerShell\\7\\pwsh.exe'
        $command | Should -Match 'exit \$LASTEXITCODE'
        $command | Should -Not -Match 'raw.githubusercontent|__CONFIG__|__ARCHIVE__'
        [Text.Encoding]::UTF8.GetByteCount($command) | Should -BeLessThan 262144
    }
    It 'changes the package identity when a source file changes' {
        Copy-Item -Path "$resourceRoot/prepare-localbox.ps1", "$resourceRoot/invoke-localbox-automation.ps1", "$resourceRoot/test-sovereign-cloud.ps1" -Destination $TestDrive
        New-Item -ItemType Directory "$TestDrive/tests" | Out-Null
        Copy-Item "$resourceRoot/tests/*.health.tests.ps1" "$TestDrive/tests"
        New-Item -ItemType Directory "$TestDrive/before", "$TestDrive/after" | Out-Null
        $before = New-LocalBoxAutomationPackage $TestDrive "$TestDrive/before"
        Add-Content "$TestDrive/prepare-localbox.ps1" '# changed content'
        $after = New-LocalBoxAutomationPackage $TestDrive "$TestDrive/after"
        $before.Hash | Should -Not -Be $after.Hash
    }
}

Describe 'Console mount without guest resources' {
    BeforeEach {
        $originalGuestRoot = $resourceRoot
        $mount = Join-Path $TestDrive ([guid]::NewGuid().ToString())
        New-Item -ItemType Directory "$mount/labautomation" | Out-Null
        foreach ($file in @('localbox-automation.ps1', 'localbox-automation-source.json', 'localbox-validation-retry.ps1')) {
            Copy-Item "$resourceRoot/../labautomation/$file" "$mount/labautomation"
        }
        $sourceManifestPath = "$mount/labautomation/localbox-automation-source.json"
        $pin = Get-Content $sourceManifestPath -Raw | ConvertFrom-Json -AsHashtable
        Mock Invoke-WebRequest {
            $prefix = "https://raw.githubusercontent.com/$($pin.repository)/$($pin.commit)/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/resources/"
            $url = $Uri.AbsoluteUri
            $url.StartsWith($prefix) | Should -BeTrue
            Copy-Item -LiteralPath (Join-Path $originalGuestRoot $url.Substring($prefix.Length)) -Destination $OutFile
        }
    }
    It 'keeps the pin synchronized with the guest sources in this checkout' {
        $pin.commit | Should -Match '^[a-f0-9]{40}$'
        $pin.files.Count | Should -Be 5
        foreach ($file in $pin.files.Keys) {
            (Get-FileHash -LiteralPath (Join-Path $resourceRoot $file) -Algorithm SHA256).Hash |
                Should -Be $pin.files[$file]
        }
    }
    It 'packages the actual labautomation-only layout using default paths' {
        . "$mount/labautomation/localbox-automation.ps1"
        $package = New-LocalBoxAutomationPackage
        $local = New-LocalBoxAutomationPackage -ResourceRoot $resourceRoot
        $package.Hash | Should -Be $local.Hash
        Test-Path "$mount/resources" | Should -BeFalse
        Should -Invoke Invoke-WebRequest -Times 5 -Exactly
    }
    It 'uses the whole pinned set rather than mixing partial local files with downloads' {
        New-Item -ItemType Directory "$mount/resources" | Out-Null
        Set-Content "$mount/resources/prepare-localbox.ps1" 'incomplete checkout - must not be used'
        $package = New-LocalBoxAutomationPackage -ResourceRoot "$mount/resources" -SourceManifestPath $sourceManifestPath
        $local = New-LocalBoxAutomationPackage -ResourceRoot $resourceRoot
        $package.Hash | Should -Be $local.Hash
        Should -Invoke Invoke-WebRequest -Times 5 -Exactly
    }
    It 'rejects mutable refs or incomplete checksums before downloading' -TestCases @(
        @{ Invalid = 'branch' }; @{ Invalid = 'checksum' }; @{ Invalid = 'extra-file' }
    ) {
        param($Invalid)
        switch ($Invalid) {
            'branch' { $pin.commit = 'main' }
            'checksum' { $pin.files['prepare-localbox.ps1'] = 'bad' }
            'extra-file' { $pin.files['unwanted.ps1'] = '0' * 64 }
        }
        $pin | ConvertTo-Json -Depth 5 | Set-Content $sourceManifestPath
        { New-LocalBoxAutomationPackage -ResourceRoot "$mount/resources" -SourceManifestPath $sourceManifestPath } | Should -Throw
        Should -Invoke Invoke-WebRequest -Times 0
    }
    It 'rejects downloaded content that does not match the pinned SHA256' {
        Mock Invoke-WebRequest { Set-Content -LiteralPath $OutFile 'incorrect content' }
        { New-LocalBoxAutomationPackage -ResourceRoot "$mount/resources" -SourceManifestPath $sourceManifestPath } |
            Should -Throw '*SHA256 mismatch*'
    }
    It 'propagates download failures without a success-shaped package' {
        Mock Invoke-WebRequest { throw 'Source download failed: HTTP 404' }
        { New-LocalBoxAutomationPackage -ResourceRoot "$mount/resources" -SourceManifestPath $sourceManifestPath } |
            Should -Throw '*HTTP 404*'
    }
}

Describe 'Guest readiness result contract' {
    BeforeEach {
        $result = @{
            RunId = 'run'; PackageHash = 'hash'; SubscriptionId = $subscription; ResourceGroupName = 'rg-localbox-shared'
            AksAdminGroupObjectId = $group; State = 'Succeeded'; Upstream = $suite.Clone(); Sovereign = $suite.Clone()
            UpdateAssessment = @{ Status = 'Succeeded'; Timestamp = '2026-11-02T00:00:00Z' }
        }
    }
    It 'accepts the exact run and both successful test suites' {
        Assert-LocalBoxAutomationResult $result run hash $group $subscription rg-localbox-shared
    }
    It 'rejects incorrect <Field>' -TestCases @(
        @{ Field = 'RunId' }; @{ Field = 'PackageHash' }; @{ Field = 'SubscriptionId' }; @{ Field = 'ResourceGroupName' }
        @{ Field = 'AksAdminGroupObjectId' }; @{ Field = 'State' }
    ) {
        param($Field)
        $result[$Field] = 'wrong'
        { Assert-LocalBoxAutomationResult $result run hash $group $subscription rg-localbox-shared } | Should -Throw '*stale*'
    }
    It 'rejects failed, skipped, absent or empty suites' -TestCases @(
        @{ Field = 'Passed'; Value = 0 }; @{ Field = 'Failed'; Value = 1 }; @{ Field = 'Skipped'; Value = 1 }
        @{ Field = 'NotRun'; Value = 1 }; @{ Field = 'Failed'; Value = $null }
    ) {
        param($Field, $Value)
        $result.Sovereign[$Field] = $Value
        { Assert-LocalBoxAutomationResult $result run hash $group $subscription rg-localbox-shared } | Should -Throw '*tests*'
    }
    It 'requires a successful update assessment with a timestamp' {
        $result.UpdateAssessment.Timestamp = $null
        { Assert-LocalBoxAutomationResult $result run hash $group $subscription rg-localbox-shared } | Should -Throw '*assessment*'
    }
    It 'validates XML test cases rather than trusting a success-shaped summary' {
        Set-Content "$TestDrive/good.xml" $xml
        Assert-LocalBoxAutomationXml "$TestDrive/good.xml" $suite
        Set-Content "$TestDrive/bad.xml" ($xml.Replace('Success', 'Failure'))
        { Assert-LocalBoxAutomationXml "$TestDrive/bad.xml" $suite } | Should -Throw '*XML*'
        Set-Content "$TestDrive/empty.xml" '<test-results />'
        { Assert-LocalBoxAutomationXml "$TestDrive/empty.xml" $suite } | Should -Throw '*XML*'
    }
    It 'rejects skipped upstream tests and returns real Pester counts' {
        $pester = @{ TotalCount = 1; PassedCount = 1; FailedCount = 0; SkippedCount = 0; NotRunCount = 0 }
        (Assert-LocalBoxAutomationTests $pester).Passed | Should -Be 1
        $pester.SkippedCount = 1
        { Assert-LocalBoxAutomationTests $pester } | Should -Throw '*skipped*'
    }
}

Describe 'Console LocalBox test summary formatting' {
    BeforeEach { Mock Write-Host {} }
    It 'prints supplied counts rather than fixed expected totals' {
        Write-LocalBoxAutomationSuiteSummary -Name Sovereign -Counts @{ Passed = 27; Failed = 2; Skipped = 1; NotRun = 3 }
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter {
            $Object -eq '[LocalBox] Sovereign tests: 27 passed, 2 failed, 1 skipped, 3 not run.'
        }
    }
    It 'does not emit success-stream objects that change the orchestration return value' {
        @(Write-LocalBoxAutomationSuiteSummary -Name Upstream -Counts $suite).Count | Should -Be 0
    }
    It 'rejects missing, negative and nonnumeric counts without printing fabricated totals' -TestCases @(
        @{ Value = $null }; @{ Value = -1 }; @{ Value = 'unknown' }
    ) {
        param($Value)
        $counts = $suite.Clone()
        $counts.Failed = $Value
        { Write-LocalBoxAutomationSuiteSummary -Name Sovereign -Counts $counts } | Should -Throw '*invalid Failed count*'
        Should -Invoke Write-Host -Times 0
    }
}

Describe 'Hosted LocalBox automation lifecycle' {
    BeforeEach {
        $tracking = @{ Body = $null; Polls = 0; Existing = $null; ExitCode = 0; ExecutionState = 'Succeeded' }
        Mock Update-MhhToken {}
        Mock Write-Host {}
        Mock Write-Warning {}
        Mock Start-Sleep {}
        Mock Wait-LocalBoxNestedDeployment {}
        Mock New-LocalBoxAutomationPackage { @{ Hash = 'package'; Archive = 'UEs=' } }
        Mock New-LocalBoxGuestCommand { 'guest code' }
        Mock Get-AzAccessToken {
            @{ Token = ('head.' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("{`"oid`":`"$identity`"}")).TrimEnd('=') + '.signature') }
        }
        Mock Get-AzRoleAssignment { @{ RoleDefinitionName = 'Storage Blob Data Contributor' } }
        Mock New-AzRoleAssignment {}
        Mock Invoke-LocalBoxAutomationRequest {
            if ($Path -like '*runCommands*') {
                if ($Method -eq 'PUT') { $tracking.Body = $Body; return @{} }
                if (-not $tracking.Body) { return $tracking.Existing }
                $tracking.Polls++
                return @{ properties = @{
                    provisioningState = 'Succeeded'; parameters = $tracking.Body.properties.parameters
                    instanceView = @{ executionState = $tracking.ExecutionState; exitCode = $tracking.ExitCode; startTime = [datetime]::UtcNow.ToString('o') }
                } }
            }
            if ($Path -like '*containers*') { return @{} }
            @{ location = 'spaincentral'; identity = @{ principalId = $identity } }
        }
        Mock Invoke-LocalBoxAutomationAz {
            if ($Arguments[0..2] -join ' ' -eq 'storage account list') {
                return @{ name = 'localbox123'; id = $storageId; primaryEndpoints = @{ blob = 'https://localbox123.blob.core.windows.net/' } }
            }
            if ($Arguments[0..2] -join ' ' -eq 'storage blob download') {
                $file = $Arguments[[array]::IndexOf($Arguments, '--file') + 1]
                if ($file.EndsWith('.xml')) { Set-Content $file $xml }
                else {
                    $id = ($tracking.Body.properties.parameters | Where-Object name -eq RunId).value
                    @{
                        RunId = $id; PackageHash = 'package'; AksAdminGroupObjectId = $group; SubscriptionId = $subscription
                        ResourceGroupName = 'rg-localbox-shared'; State = 'Succeeded'; Upstream = $suite; Sovereign = $suite
                        UpdateAssessment = @{ Status = 'Succeeded'; Timestamp = [datetime]::UtcNow.ToString('o') }
                    } | ConvertTo-Json -Depth 8 | Set-Content $file
                }
                return @{}
            }
            if ($Arguments[0..2] -join ' ' -eq 'storage blob list') { return }
            throw "Unexpected CLI request: $Arguments"
        }
    }
    It 'submits an asynchronous bounded guest command and verifies both XML suites' {
        $result = Invoke-LocalBoxHostedAutomation $subscription rg-localbox-shared $group
        $tracking.Body.properties.asyncExecution | Should -BeTrue
        $tracking.Body.properties.timeoutInSeconds | Should -Be 43200
        ($tracking.Body.properties.parameters | Where-Object name -eq GroupId).value | Should -Be $group
        $result.ResultsUri | Should -Match 'https://localbox123.blob.core.windows.net/microhack-automation/'
        Should -Invoke Wait-LocalBoxNestedDeployment -Times 1
        Should -Invoke New-AzRoleAssignment -Times 0
        Should -Invoke Invoke-LocalBoxAutomationAz -Times 4 -ParameterFilter { $Arguments[2] -eq 'download' }
        Should -Invoke Invoke-LocalBoxAutomationAz -Times 4 -Exactly -ParameterFilter {
            $Arguments[2] -eq 'download' -and $Arguments -contains '--no-progress' -and $NoOutput
        }
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { $Object -eq '[LocalBox] Infrastructure health: PASSED' }
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { $Object -eq '[LocalBox] Upstream tests: 1 passed, 0 failed, 0 skipped, 0 not run.' }
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { $Object -eq '[LocalBox] Sovereign tests: 1 passed, 0 failed, 0 skipped, 0 not run.' }
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { $Object -like '[[]LocalBox] Update assessment: Succeeded*' }
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { $Object -like '*subsequent participant deployment stages are not covered*' }
        Should -Invoke Write-Warning -Times 1 -Exactly -ParameterFilter { $Message -like '*Remaining manual checks*Defender cloud reporting*participant sign-in*' }
    }
    It 'does not claim readiness when report verification fails' -TestCases @(
        @{ Gate = 'Assert-LocalBoxAutomationResult' }; @{ Gate = 'Assert-LocalBoxAutomationXml' }
    ) {
        param($Gate)
        Mock $Gate { throw 'Report verification failed' }
        { Invoke-LocalBoxHostedAutomation $subscription rg-localbox-shared $group } | Should -Throw '*Report verification failed*'
        Should -Invoke Write-Host -Times 0 -ParameterFilter { $Object -like '*Infrastructure health: PASSED*' }
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { $Object -like '*Readiness gate: FAILED*NOT VERIFIED*' }
    }
    It 'reports an unavailable result download as unverified, not healthy' {
        Mock Invoke-LocalBoxAutomationAz { throw 'Diagnostic download denied' } -ParameterFilter { $Arguments[2] -eq 'download' }
        { Invoke-LocalBoxHostedAutomation $subscription rg-localbox-shared $group } | Should -Throw '*Diagnostic download denied*'
        Should -Invoke Write-Host -Times 0 -ParameterFilter { $Object -like '*Infrastructure health: PASSED*' }
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { $Object -like '*Readiness gate: FAILED*NOT VERIFIED*' }
    }
    It 'uses the already validated preflight package without downloading it again' {
        Invoke-LocalBoxHostedAutomation $subscription rg-localbox-shared $group -Package @{ Hash = 'package'; Archive = 'UEs=' } | Out-Null
        Should -Invoke New-LocalBoxAutomationPackage -Times 0
        Should -Invoke New-LocalBoxGuestCommand -Times 1 -ParameterFilter { $Archive -eq 'UEs=' }
    }
    It 'fails on nonzero, absent or failed guest execution results' -TestCases @(
        @{ Code = 1; State = 'Succeeded' }; @{ Code = $null; State = 'Succeeded' }; @{ Code = 0; State = 'Failed' }
        @{ Code = 1; State = 'Canceled' }; @{ Code = 1; State = 'TimedOut' }
    ) {
        param($Code, $State)
        $tracking.ExitCode = $Code
        $tracking.ExecutionState = $State
        { Invoke-LocalBoxHostedAutomation $subscription rg-localbox-shared $group } | Should -Throw '*LocalBox guest*'
        Should -Invoke Invoke-LocalBoxAutomationAz -Times 3 -Exactly -ParameterFilter {
            $Arguments[2] -eq 'download' -and $Arguments -contains '--no-progress' -and $NoOutput
        }
        Should -Invoke Write-Host -Times 0 -ParameterFilter { $Object -like '*Infrastructure health: PASSED*' }
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { $Object -like '*Readiness gate: FAILED*NOT VERIFIED*' }
    }
    It 'preserves the original guest failure if diagnostic retrieval also fails' {
        $tracking.ExecutionState = 'Failed'
        Mock Invoke-LocalBoxAutomationAz { throw 'Blob access denied' } -ParameterFilter { $Arguments[2] -eq 'download' }
        { Invoke-LocalBoxHostedAutomation $subscription rg-localbox-shared $group } | Should -Throw '*LocalBox guest automation failed*'
        Should -Invoke Write-Warning -Times 3 -Exactly -ParameterFilter { $Message -like '*Could not retrieve*Blob access denied*' }
        Should -Invoke Write-Host -Times 0 -ParameterFilter { $Object -like '*Infrastructure health: PASSED*' }
    }
    It 'does not overwrite an active command from another revision or group' {
        $tracking.Existing = @{ properties = @{ instanceView = @{ executionState = 'Running' }; parameters = @(@{ name = 'PackageHash'; value = 'old' }) } }
        { Invoke-LocalBoxHostedAutomation $subscription rg-localbox-shared $group } | Should -Throw '*different content or group*'
        Should -Invoke Invoke-LocalBoxAutomationRequest -Times 0 -ParameterFilter { $Method -eq 'PUT' }
    }
    It 'resumes an existing matching execution without restarting guest work' {
        $id = [guid]::NewGuid().ToString()
        $tracking.Existing = @{ properties = @{ provisioningState = 'Succeeded'; instanceView = @{ executionState = 'Running' }
            parameters = @(
                @{ name = 'RunId'; value = $id }; @{ name = 'PackageHash'; value = 'package' }
                @{ name = 'GroupId'; value = $group }; @{ name = 'StartedAfter'; value = '2026-01-01T00:00:00Z' }
            )
        } }
        Mock Invoke-LocalBoxAutomationRequest {
            if (-not $tracking.Body) {
                $tracking.Body = $tracking.Existing
                return $tracking.Existing
            }
            @{ properties = @{
                provisioningState = 'Succeeded'; parameters = $tracking.Body.properties.parameters
                instanceView = @{ executionState = 'Succeeded'; exitCode = 0; startTime = [datetime]::UtcNow.ToString('o') }
            } }
        } -ParameterFilter { $Path -like '*runCommands*' -and $Method -ne 'PUT' }
        (Invoke-LocalBoxHostedAutomation $subscription rg-localbox-shared $group).RunId | Should -Be $id
        Should -Invoke Wait-LocalBoxNestedDeployment -Times 0
        Should -Invoke Invoke-LocalBoxAutomationRequest -Times 0 -ParameterFilter { $Method -eq 'PUT' -and $Path -like '*runCommands*' }
    }
    It 'ignores a previous execution instance view while a new command starts' {
        Mock Invoke-LocalBoxAutomationRequest {
            $tracking.Polls++
            $start = if ($tracking.Polls -eq 1) { '2020-01-01T00:00:00Z' } else { [datetime]::UtcNow.ToString('o') }
            @{ properties = @{
                provisioningState = 'Succeeded'; parameters = $tracking.Body.properties.parameters
                instanceView = @{ executionState = 'Succeeded'; exitCode = 0; startTime = $start }
            } }
        } -ParameterFilter { $Path -like '*runCommands*' -and $Method -ne 'PUT' -and $null -ne $tracking.Body }
        Invoke-LocalBoxHostedAutomation $subscription rg-localbox-shared $group | Out-Null
        $tracking.Polls | Should -Be 2
        Should -Invoke Start-Sleep -Times 1
    }
}

Describe 'Unattended kubectl provisioning' {
    BeforeAll {
        function Invoke-LocalBoxAz { param($Arguments, $TimeoutSeconds, [switch]$NoOutput) }
        function Get-LocalBoxResource { param($Id) }
    }
    BeforeEach {
        $clientDirectory = Join-Path $TestDrive ([guid]::NewGuid().ToString())
        $clientRun = Join-Path $clientDirectory 'run'
        $clientPath = Join-Path $clientDirectory 'tools/kubectl-1.31.5/kubectl.exe'
        $originalPath = $env:PATH
        Mock Get-LocalBoxResource { @{ properties = @{ kubernetesVersion = '1.31.5' } } }
        Mock Get-Command { $null } -ParameterFilter { $Name -eq 'kubectl' }
        Mock Get-LocalBoxKubectlClientVersion { [version]'1.31.5' }
        Mock Invoke-LocalBoxAz {}
    }
    AfterEach { $env:PATH = $originalPath }
    It 'installs a matching client privately when SYSTEM cannot resolve kubectl' {
        Initialize-LocalBoxAutomationKubectl '/aks/instance' $clientRun | Should -Be $clientPath
        Should -Invoke Get-LocalBoxResource -Times 1 -Exactly -ParameterFilter { $Id -eq '/aks/instance' }
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter {
            $Arguments[0..1] -join ' ' -eq 'aks install-cli' -and
            $Arguments[$Arguments.IndexOf('--client-version') + 1] -eq '1.31.5' -and
            $Arguments[$Arguments.IndexOf('--install-location') + 1] -eq $clientPath -and
            $Arguments[$Arguments.IndexOf('--kubelogin-install-location') + 1] -eq (Join-Path (Split-Path $clientPath) 'kubelogin.exe') -and
            $TimeoutSeconds -eq 900 -and $NoOutput
        }
        Should -Invoke Get-LocalBoxKubectlClientVersion -Times 1 -Exactly -ParameterFilter { $Path -eq $clientPath }
        $env:PATH.Split([IO.Path]::PathSeparator)[0] | Should -Be (Split-Path $clientPath)
    }
    It 'reuses an existing same-minor client without upgrading or installing anything' {
        Mock Get-Command { @{ Path = '/existing/kubectl.exe' } } -ParameterFilter { $Name -eq 'kubectl' }
        Mock Get-LocalBoxKubectlClientVersion { [version]'1.31.4' }
        Initialize-LocalBoxAutomationKubectl '/aks/instance' $clientRun | Should -Be '/existing/kubectl.exe'
        Should -Invoke Invoke-LocalBoxAz -Times 0
        $env:PATH | Should -Be $originalPath
    }
    It 'does not overwrite an existing client from a different minor release' {
        Mock Get-Command { @{ Path = '/existing/kubectl.exe' } } -ParameterFilter { $Name -eq 'kubectl' }
        Mock Get-LocalBoxKubectlClientVersion { [version]'1.35.0' } -ParameterFilter { $Path -eq '/existing/kubectl.exe' }
        Initialize-LocalBoxAutomationKubectl '/aks/instance' $clientRun | Should -Be $clientPath
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly
    }
    It 'revalidates and reuses a private client on retry' {
        New-Item -ItemType Directory -Path (Split-Path $clientPath) -Force | Out-Null
        Set-Content $clientPath 'fixture'
        Initialize-LocalBoxAutomationKubectl '/aks/instance' $clientRun | Should -Be $clientPath
        Should -Invoke Invoke-LocalBoxAz -Times 0
        Should -Invoke Get-LocalBoxKubectlClientVersion -Times 1 -Exactly -ParameterFilter { $Path -eq $clientPath }
    }
    It 'never falls back to latest when the cluster version is missing or invalid' -TestCases @(
        @{ Version = $null }; @{ Version = 'latest' }; @{ Version = '../other' }
    ) {
        param($Version)
        Mock Get-LocalBoxResource { @{ properties = @{ kubernetesVersion = $Version } } }
        { Initialize-LocalBoxAutomationKubectl '/aks/instance' $clientRun } | Should -Throw '*valid Kubernetes version*'
        Should -Invoke Invoke-LocalBoxAz -Times 0
    }
    It 'propagates installation errors without adding a broken directory to PATH' {
        Mock Invoke-LocalBoxAz { throw 'Download failed' }
        { Initialize-LocalBoxAutomationKubectl '/aks/instance' $clientRun } | Should -Throw '*Download failed*'
        $env:PATH | Should -Be $originalPath
    }
    It 'rejects an incorrect installed version before running health tests' {
        Mock Get-LocalBoxKubectlClientVersion { [version]'1.35.0' }
        { Initialize-LocalBoxAutomationKubectl '/aks/instance' $clientRun } | Should -Throw '*does not match requested version*'
        $env:PATH | Should -Be $originalPath
    }
}

Describe 'kubectl client version validation' {
    BeforeAll {
        function Test-KubectlProcess {
            $global:LASTEXITCODE = $script:kubectlExit
            $script:kubectlOutput
        }
    }
    BeforeEach { $script:kubectlExit = 0; $script:kubectlOutput = '{"clientVersion":{"gitVersion":"v1.31.5"}}' }
    It 'reads the actual client version' {
        Get-LocalBoxKubectlClientVersion Test-KubectlProcess | Should -Be ([version]'1.31.5')
    }
    It 'rejects a failing executable' {
        $script:kubectlExit = 1
        { Get-LocalBoxKubectlClientVersion Test-KubectlProcess } | Should -Throw '*client version check failed*'
    }
    It 'rejects malformed or missing version output' -TestCases @(
        @{ Output = 'not JSON' }; @{ Output = '{}' }; @{ Output = '{"clientVersion":{"gitVersion":"latest"}}' }
    ) {
        param($Output)
        $script:kubectlOutput = $Output
        { Get-LocalBoxKubectlClientVersion Test-KubectlProcess } | Should -Throw
    }
}

Describe 'Temporary AKS API routing for hosted health checks' {
    BeforeAll {
        . "$resourceRoot/prepare-localbox.ps1"
        function kubectl {}
        function Get-NetIPAddress { param($AddressFamily, $InterfaceAlias) }
        function Get-NetRoute { param($AddressFamily, $PolicyStore) }
        function New-NetRoute { param($DestinationPrefix, $InterfaceIndex, $NextHop, $PolicyStore) }
        function Remove-NetRoute {
            [CmdletBinding(SupportsShouldProcess)]
            param([Parameter(ValueFromPipeline)]$InputObject)
            process {}
        }
    }
    BeforeEach {
        $previousLocalConfig = $env:LocalBoxConfigFile
        $env:LocalBoxConfigFile = "$TestDrive/route-config.psd1"
        Set-Content $env:LocalBoxConfigFile '@{}'
        $routeConfig = @{
            AKSControlPlaneIP = '10.10.0.5'; PhysicalHostInternalIP = '192.168.1.20'
            SDNLABRoute = '192.168.1.1'; InternalSwitch = 'InternalSwitch'
        }
        $routeState = @{ Active = @(); HealthCalls = 0 }
        $expectedRoute = [pscustomobject]@{ DestinationPrefix = '10.10.0.5/32'; InterfaceIndex = 42; NextHop = '192.168.1.1' }
        Mock Import-PowerShellDataFile { $routeConfig }
        Mock kubectl { $global:LASTEXITCODE = 0; 'https://10.10.0.5:6443' }
        Mock Get-NetIPAddress {
            [pscustomobject]@{ IPAddress = '192.168.1.20'; PrefixLength = 24; InterfaceIndex = 42; InterfaceAlias = 'vEthernet (InternalSwitch)' }
        }
        Mock Get-NetRoute { $routeState.Active }
        Mock New-NetRoute { $routeState.Active = @($expectedRoute); $expectedRoute }
        Mock Remove-NetRoute { $routeState.Active = @() }
        Mock Invoke-LocalBoxAutomationHealthProcess {
            $routeState.Active.Count | Should -Be 1
            $routeState.HealthCalls++
        }
        Mock Sync-LocalBoxAutomationMetalLbRuntime { $routeState.Active.Count | Should -Be 1 }
    }
    AfterEach { $env:LocalBoxConfigFile = $previousLocalConfig }
    It 'runs optional recovery within the owned route before invoking health tests' {
        $manifestPath = "$TestDrive/manifest.json"
        '{}' | Set-Content $manifestPath
        Invoke-LocalBoxAutomationRoutedHealth 'source' "$TestDrive/input.json" $manifestPath 'private.kubeconfig' -RecoverMetalLb
        Should -Invoke Sync-LocalBoxAutomationMetalLbRuntime -Times 1 -Exactly -ParameterFilter {
            $StatePath -eq "$TestDrive/metallb-recovery.json" -and $Kubeconfig -eq 'private.kubeconfig'
        }
        Should -Invoke Invoke-LocalBoxAutomationHealthProcess -Times 1 -Exactly
        $routeState.Active.Count | Should -Be 0
    }
    It 'removes the owned route and skips health when recovery fails' {
        $manifestPath = "$TestDrive/manifest.json"
        '{}' | Set-Content $manifestPath
        Mock Sync-LocalBoxAutomationMetalLbRuntime { throw 'MetalLB recovery exhausted' }
        { Invoke-LocalBoxAutomationRoutedHealth 'source' "$TestDrive/input.json" $manifestPath 'private.kubeconfig' -RecoverMetalLb } |
            Should -Throw '*MetalLB recovery exhausted*'
        Should -Invoke Remove-NetRoute -Times 1 -Exactly
        Should -Invoke Invoke-LocalBoxAutomationHealthProcess -Times 0
        $routeState.Active.Count | Should -Be 0
    }
    It 'adds only a nonpersistent API host route while health checks run and verifies cleanup' {
        Invoke-LocalBoxAutomationRoutedHealth 'source' 'input.json' 'manifest.json' 'private.kubeconfig'
        Should -Invoke kubectl -Times 1
        Should -Invoke Sync-LocalBoxAutomationMetalLbRuntime -Times 0
        Should -Invoke New-NetRoute -Times 1 -Exactly -ParameterFilter {
            $DestinationPrefix -eq '10.10.0.5/32' -and $InterfaceIndex -eq 42 -and
            $NextHop -eq '192.168.1.1' -and $PolicyStore -eq 'ActiveStore'
        }
        Should -Invoke Invoke-LocalBoxAutomationHealthProcess -Times 1 -Exactly -ParameterFilter {
            $ResourceRoot -eq 'source' -and $InputPath -eq 'input.json' -and $ManifestPath -eq 'manifest.json'
        }
        Should -Invoke Remove-NetRoute -Times 1 -Exactly -ParameterFilter { $InputObject -eq $expectedRoute }
        Should -Invoke Get-NetRoute -Times 2 -Exactly -ParameterFilter { $PolicyStore -eq 'ActiveStore' }
        $routeState.Active.Count | Should -Be 0
    }
    It 'cleans up an owned route when the health child fails' {
        Mock Invoke-LocalBoxAutomationHealthProcess { throw 'Health child failed' }
        { Invoke-LocalBoxAutomationRoutedHealth 'source' 'input' 'manifest' 'kubeconfig' } | Should -Throw '*Health child failed*'
        Should -Invoke Remove-NetRoute -Times 1
        $routeState.Active.Count | Should -Be 0
    }
    It 'preserves an existing matching route' {
        $routeState.Active = @($expectedRoute)
        Invoke-LocalBoxAutomationRoutedHealth 'source' 'input' 'manifest' 'kubeconfig'
        Should -Invoke New-NetRoute -Times 0
        Should -Invoke Remove-NetRoute -Times 0
        $routeState.Active.Count | Should -Be 1
    }
    It 'preserves an existing matching route even when tests fail' {
        $routeState.Active = @($expectedRoute)
        Mock Invoke-LocalBoxAutomationHealthProcess { throw 'Health child failed' }
        { Invoke-LocalBoxAutomationRoutedHealth 'source' 'input' 'manifest' 'kubeconfig' } | Should -Throw '*Health child failed*'
        Should -Invoke Remove-NetRoute -Times 0
    }
    It 'rejects conflicting and ambiguous routes without replacing them' -TestCases @(
        @{ Ambiguous = $false }; @{ Ambiguous = $true }
    ) {
        param($Ambiguous)
        $routeState.Active = if ($Ambiguous) { @($expectedRoute, $expectedRoute) } else {
            @([pscustomobject]@{ DestinationPrefix = '10.10.0.5/32'; InterfaceIndex = 5; NextHop = '172.16.1.1' })
        }
        { Invoke-LocalBoxAutomationRoutedHealth 'source' 'input' 'manifest' 'kubeconfig' } | Should -Throw '*conflicting route*'
        Should -Invoke New-NetRoute -Times 0
        Should -Invoke Remove-NetRoute -Times 0
        Should -Invoke Invoke-LocalBoxAutomationHealthProcess -Times 0
    }
    It 'fails explicitly on route creation failure without deleting an unowned route' {
        Mock New-NetRoute { throw 'Route creation denied' }
        { Invoke-LocalBoxAutomationRoutedHealth 'source' 'input' 'manifest' 'kubeconfig' } | Should -Throw '*Route creation denied*'
        Should -Invoke Remove-NetRoute -Times 0
        Should -Invoke Invoke-LocalBoxAutomationHealthProcess -Times 0
    }
    It 'fails the gate if route removal fails' {
        Mock Remove-NetRoute { throw 'Route removal denied' }
        { Invoke-LocalBoxAutomationRoutedHealth 'source' 'input' 'manifest' 'kubeconfig' } | Should -Throw '*Route removal denied*'
    }
    It 'verifies removal rather than trusting a successful removal command' {
        Mock Remove-NetRoute {}
        { Invoke-LocalBoxAutomationRoutedHealth 'source' 'input' 'manifest' 'kubeconfig' } | Should -Throw '*remains after cleanup*'
    }
    It 'reports both health and cleanup failures' {
        Mock Invoke-LocalBoxAutomationHealthProcess { throw 'Health child failed' }
        Mock Remove-NetRoute { throw 'Route removal denied' }
        { Invoke-LocalBoxAutomationRoutedHealth 'source' 'input' 'manifest' 'kubeconfig' } | Should -Throw '*Health child failed*Route removal denied*'
    }
    It 'rejects kubeconfig endpoints that do not match the configured private IPv4 API' -TestCases @(
        @{ Endpoint = 'https://10.10.0.6:6443' }; @{ Endpoint = 'http://10.10.0.5:6443' }; @{ Endpoint = 'not a URI' }
    ) {
        param($Endpoint)
        Mock kubectl { $global:LASTEXITCODE = 0; $Endpoint }
        { Invoke-LocalBoxAutomationRoutedHealth 'source' 'input' 'manifest' 'kubeconfig' } | Should -Throw '*endpoint does not match*'
        Should -Invoke New-NetRoute -Times 0
    }
    It 'propagates kubeconfig inspection failure' {
        Mock kubectl { $global:LASTEXITCODE = 1 }
        { Invoke-LocalBoxAutomationRoutedHealth 'source' 'input' 'manifest' 'kubeconfig' } | Should -Throw '*Cannot read the AKS API endpoint*'
        Should -Invoke New-NetRoute -Times 0
    }
    It 'rejects invalid IP configuration' -TestCases @(
        @{ Key = 'AKSControlPlaneIP'; Value = '10.10.0.0/24' }
        @{ Key = 'PhysicalHostInternalIP'; Value = '::1' }
        @{ Key = 'SDNLABRoute'; Value = '' }
    ) {
        param($Key, $Value)
        $routeConfig[$Key] = $Value
        { Invoke-LocalBoxAutomationRoutedHealth 'source' 'input' 'manifest' 'kubeconfig' } | Should -Throw '*canonical IPv4*'
        Should -Invoke New-NetRoute -Times 0
    }
    It 'rejects missing or ambiguous internal interfaces' -TestCases @(
        @{ Count = 0 }; @{ Count = 2 }
    ) {
        param($Count)
        Mock Get-NetIPAddress {
            for ($i = 0; $i -lt $Count; $i++) { @{ IPAddress = '192.168.1.20'; PrefixLength = 24; InterfaceIndex = 42 } }
        }
        { Invoke-LocalBoxAutomationRoutedHealth 'source' 'input' 'manifest' 'kubeconfig' } | Should -Throw '*uniquely resolve*'
        Should -Invoke New-NetRoute -Times 0
    }
    It 'rejects unusable internal gateways' -TestCases @(
        @{ Gateway = '172.16.1.1' }; @{ Gateway = '192.168.1.20' }
        @{ Gateway = '192.168.1.0' }; @{ Gateway = '192.168.1.255' }
    ) {
        param($Gateway)
        $routeConfig.SDNLABRoute = $Gateway
        { Invoke-LocalBoxAutomationRoutedHealth 'source' 'input' 'manifest' 'kubeconfig' } | Should -Throw '*usable peer*'
        Should -Invoke New-NetRoute -Times 0
    }
}

Describe 'Guest default preparation and health orchestration' {
    BeforeAll {
        function Invoke-LocalBoxAz { param($Arguments, $TimeoutSeconds, [switch]$NoOutput) }
        . "$resourceRoot/test-sovereign-cloud.ps1"
        $realWaitSovereignCheck = ${function:Wait-SovereignCheck}
        $realWriteAutomationStatus = ${function:Write-LocalBoxAutomationStatus}
        function Get-LocalBoxReferenceVmReadiness { param($MachineId) }
        function Invoke-TestPreparation { param($SubscriptionId, $ResourceGroupName, $AksAdminGroupObjectId) }
        $guestFixture = Join-Path $TestDrive 'guest'
        New-Item -ItemType Directory $guestFixture | Out-Null
        @'
[CmdletBinding(SupportsShouldProcess)]
param($SubscriptionId, $ResourceGroupName, $AksAdminGroupObjectId, $ManifestPath)
Invoke-TestPreparation -SubscriptionId $SubscriptionId -ResourceGroupName $ResourceGroupName -AksAdminGroupObjectId $AksAdminGroupObjectId
'@ | Set-Content "$guestFixture/prepare-localbox.ps1"
    }
    BeforeEach {
        $guestDirectory = Join-Path $TestDrive ([guid]::NewGuid().ToString())
        New-Item -ItemType Directory $guestDirectory | Out-Null
        $guestConfig = @{
            RunId = [guid]::NewGuid().ToString(); PackageHash = 'content'
            SubscriptionId = $subscription; ResourceGroupName = 'rg-localbox-shared'; AksAdminGroupObjectId = $group
            StorageAccountName = 'localbox123'; Container = 'microhack-automation'
        }
        $oldSubscription = $env:subscriptionId
        $oldResourceGroup = $env:resourceGroup
        $oldProfile = $env:AZURE_CONFIG_DIR
        $env:subscriptionId = $subscription
        $env:resourceGroup = 'rg-localbox-shared'
        $env:AZURE_CONFIG_DIR = 'caller-profile'
        Mock Start-Transcript {}
        Mock Stop-Transcript {}
        Mock Initialize-LocalBoxAutomationEnvironment {}
        Mock Initialize-LocalBoxAutomationKubectl { 'private/kubectl.exe' }
        Mock Invoke-LocalBoxAutomationRoutedHealth {
            Invoke-LocalBoxAutomationHealthProcess -ResourceRoot $ResourceRoot -InputPath $InputPath -ManifestPath $ManifestPath
        }
        Mock Invoke-TestPreparation {}
        Mock Send-LocalBoxAutomationFiles {}
        Mock Write-LocalBoxAutomationStatus {}
        Mock Wait-SovereignCheck { & $Check }
        Mock Get-LocalBoxReferenceVmReadiness { @{ PowerState = 'Running'; ArcStatus = 'Connected'; MdeProvisioningState = 'Succeeded' } }
        Mock Wait-LocalBoxAutomationPrerequisites {}
        Mock Invoke-LocalBoxAz {
            if ($Arguments[0..1] -join ' ' -eq 'extension list') { return @{ name = 'connectedmachine' } }
            if ($Arguments[0..1] -join ' ' -eq 'connectedmachine assess-patches') {
                return @{ status = 'Succeeded'; lastModifiedDateTime = '2026-11-02T01:00:00Z'; assessmentActivityId = 'assessment' }
            }
        }
        $manifestFile = Join-Path $guestDirectory 'manifest.json'
        @{ AksPreparationSkipped = $false; AksAdminGroupObjectId = $group; AksInstanceId = '/aks/instance'; ReferenceVm = @{ MachineId = 'reference' } } |
            ConvertTo-Json -Depth 6 | Set-Content $manifestFile
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like 'C:\LocalBox\Tests\*' }
        Mock Get-Module { @{ Version = [version]'5.7.1' } } -ParameterFilter { $Name -eq 'Pester' }
        Mock Import-Module {} -ParameterFilter { $Name -eq 'Pester' }
        Mock Invoke-Pester { @{ TotalCount = 1; PassedCount = 1; FailedCount = 0; SkippedCount = 0; NotRunCount = 0 } }
        Mock Invoke-LocalBoxAutomationHealthProcess {
            @{ FullReadiness = $true; Passed = 1; Failed = 0; Skipped = 0; NotRun = 0 } | ConvertTo-Json | Set-Content "$guestDirectory/health.json"
        }
    }
    AfterEach {
        $env:subscriptionId = $oldSubscription
        $env:resourceGroup = $oldResourceGroup
        $env:AZURE_CONFIG_DIR = $oldProfile
    }
    It 'prepares defaults with the exact event group and gates on assessment and both test suites' {
        Invoke-LocalBoxGuestAutomation $guestConfig $guestDirectory $guestFixture 'input.json' -ManifestPath $manifestFile
        Should -Invoke Invoke-TestPreparation -Times 1 -Exactly -ParameterFilter {
            $AksAdminGroupObjectId -eq $group -and $SubscriptionId -eq $subscription
        }
        Should -Invoke Invoke-LocalBoxAz -Times 1 -ParameterFilter { $Arguments[0..1] -join ' ' -eq 'connectedmachine assess-patches' }
        Should -Invoke Invoke-LocalBoxAutomationHealthProcess -Times 1
        Should -Invoke Invoke-LocalBoxAutomationRoutedHealth -Times 1 -Exactly -ParameterFilter {
            $Kubeconfig -eq "$guestDirectory/aks.kubeconfig" -and $ManifestPath -eq $manifestFile -and $RecoverMetalLb
        }
        Should -Invoke Initialize-LocalBoxAutomationKubectl -Times 1 -Exactly -ParameterFilter {
            $InstanceId -eq '/aks/instance' -and $Directory -eq $guestDirectory
        }
        Should -Invoke Send-LocalBoxAutomationFiles -Times 1
        $status = Get-Content "$guestDirectory/status.json" -Raw | ConvertFrom-Json
        $status.State | Should -Be 'Succeeded'
        $status.UpdateAssessment.Status | Should -Be 'Succeeded'
        $status.DefenderCloudReporting | Should -Be 'NotVerified'
        $env:AZURE_CONFIG_DIR | Should -Be 'caller-profile'
    }
    It 'waits for the in-VM Azure Local deployment before preparation when the hosted pipeline requests it' {
        $guestConfig.AzureLocalTimeoutSeconds = 28800
        $order = [Collections.Generic.List[string]]::new()
        Mock Wait-LocalBoxAzureLocalReady { $order.Add('azure-local') }
        Mock Invoke-TestPreparation { $order.Add('prepare') }
        Mock Write-LocalBoxAutomationStatus { $order.Add("status:$($Status.Phase)") }
        Invoke-LocalBoxGuestAutomation $guestConfig $guestDirectory $guestFixture 'input.json' -ManifestPath $manifestFile
        ($order | Where-Object { $_ -notlike 'status:*' -or $_ -eq 'status:AzureLocalDeployment' }) -join ',' | Should -Be 'status:AzureLocalDeployment,azure-local,prepare'
        Should -Invoke Wait-LocalBoxAutomationPrerequisites -Times 1 -Exactly
        Should -Invoke Wait-LocalBoxAzureLocalReady -Times 1 -Exactly -ParameterFilter {
            $TimeoutSeconds -eq 28800 -and $ProbeParameters.RetryScriptPath -like '*localbox-validation-retry.ps1'
        }
    }
    It 'records a failed Azure Local wait without running preparation' {
        $guestConfig.AzureLocalTimeoutSeconds = 28800
        Mock Wait-LocalBoxAzureLocalReady { throw 'Azure Local deployment localcluster-deploy ended as Failed.' }
        { Invoke-LocalBoxGuestAutomation $guestConfig $guestDirectory $guestFixture 'input.json' -ManifestPath $manifestFile } |
            Should -Throw '*localcluster-deploy ended as Failed*'
        Should -Invoke Invoke-TestPreparation -Times 0
        $status = Get-Content "$guestDirectory/status.json" -Raw | ConvertFrom-Json
        $status.State | Should -Be 'Failed'
        $status.Phase | Should -Be 'AzureLocalDeployment'
        Should -Invoke Send-LocalBoxAutomationFiles -Times 1
    }
    It 'does not wait for Azure Local when the caller already verified it' {
        Mock Wait-LocalBoxAzureLocalReady {}
        Invoke-LocalBoxGuestAutomation $guestConfig $guestDirectory $guestFixture 'input.json' -ManifestPath $manifestFile
        Should -Invoke Wait-LocalBoxAzureLocalReady -Times 0
        Should -Invoke Wait-LocalBoxAutomationPrerequisites -Times 0
    }
    Context 'Blob read and write readiness' {
        BeforeEach {
            $script:blobWriteAttempts = 0
            $script:blobRetrySleeps = 0
            Mock Start-Sleep {
                $script:blobRetrySleeps++
                if ($script:blobRetrySleeps -gt 3) { throw 'Unexpected additional Blob readiness retries in test.' }
            }
            Mock Wait-SovereignCheck { & $realWaitSovereignCheck -TimeoutSeconds $TimeoutSeconds -Check $Check }
            Mock Write-LocalBoxAutomationStatus { & $realWriteAutomationStatus $Configuration $Directory $Status }
        }
        It 'waits for the initial status upload even after listing succeeds' {
            Mock Invoke-LocalBoxAz {
                $script:blobWriteAttempts++
                if ($script:blobWriteAttempts -le 3) {
                    Should -Invoke Invoke-TestPreparation -Times 0
                }
                if ($script:blobWriteAttempts -le 2) {
                    throw 'Azure CLI storage blob failed: You do not have the required permissions needed to perform this operation.'
                }
            } -ParameterFilter { $Arguments[0..2] -join ' ' -eq 'storage blob upload' }

            Invoke-LocalBoxGuestAutomation $guestConfig $guestDirectory $guestFixture 'input.json' -ManifestPath $manifestFile

            Should -Invoke Invoke-TestPreparation -Times 1 -Exactly
            Should -Invoke Start-Sleep -Times 2 -Exactly -ParameterFilter { $Seconds -eq 15 }
            Should -Invoke Wait-SovereignCheck -Times 1 -Exactly -ParameterFilter { $TimeoutSeconds -eq 600 }
            Should -Invoke Invoke-LocalBoxAz -Times 3 -Exactly -ParameterFilter {
                $Arguments[0..2] -join ' ' -eq 'storage blob list'
            }
            (Get-Content "$guestDirectory/status.json" -Raw | ConvertFrom-Json).State | Should -Be 'Succeeded'
        }
        It 'does not provision or run health tests when Blob writes never become ready' {
            Mock Wait-SovereignCheck { & $realWaitSovereignCheck -TimeoutSeconds 0 -Check $Check }
            Mock Invoke-LocalBoxAz { throw 'Blob upload permissions are not ready' } -ParameterFilter {
                $Arguments[0..2] -join ' ' -eq 'storage blob upload'
            }

            { Invoke-LocalBoxGuestAutomation $guestConfig $guestDirectory $guestFixture 'input.json' -ManifestPath $manifestFile } |
                Should -Throw '*Blob upload permissions are not ready*'

            Should -Invoke Wait-SovereignCheck -Times 1 -Exactly -ParameterFilter { $TimeoutSeconds -eq 600 }
            Should -Invoke Invoke-TestPreparation -Times 0
            Should -Invoke Invoke-LocalBoxAutomationHealthProcess -Times 0
            $status = Get-Content "$guestDirectory/status.json" -Raw | ConvertFrom-Json
            $status.State | Should -Be 'Failed'
            $status.Error | Should -Be 'Blob upload permissions are not ready'
        }
        It 'retains fail-fast handling for explicit authorization errors' {
            Mock Invoke-LocalBoxAz { throw 'AuthorizationFailed: access denied' } -ParameterFilter {
                $Arguments[0..2] -join ' ' -eq 'storage blob upload'
            }

            { Invoke-LocalBoxGuestAutomation $guestConfig $guestDirectory $guestFixture 'input.json' -ManifestPath $manifestFile } |
                Should -Throw '*AuthorizationFailed*'

            Should -Invoke Start-Sleep -Times 0
            Should -Invoke Invoke-TestPreparation -Times 0
        }
    }
    Context 'Reference VM MDE recovery' {
        BeforeEach {
            Mock Start-Sleep {}
            Mock Wait-SovereignCheck { & $realWaitSovereignCheck -TimeoutSeconds 600 -Check $Check }
            $script:mdeStates = [Collections.Generic.Queue[string]]::new()
            Mock Get-LocalBoxReferenceVmReadiness {
                $state = if ($script:mdeStates.Count) { $script:mdeStates.Dequeue() } else { 'Succeeded' }
                @{ PowerState = 'Running'; ArcStatus = 'Connected'; MdeProvisioningState = $state
                   MdeExtensionId = if ($state -eq 'Pending') { $null } else { 'reference/extensions/MDE.Windows' }
                   MdeStatusMessage = if ($state -eq 'Failed') { 'Onboarding blob unreachable' } else { $null } }
            }
        }
        It 'removes a failed MDE.Windows once and continues when Defender redeploys it' {
            'Failed', 'Pending', 'Creating', 'Succeeded' | ForEach-Object { $script:mdeStates.Enqueue($_) }

            Invoke-LocalBoxGuestAutomation $guestConfig $guestDirectory $guestFixture 'input.json' -ManifestPath $manifestFile

            Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter {
                $Arguments[0..1] -join ' ' -eq 'resource delete' -and $Arguments -contains 'reference/extensions/MDE.Windows'
            }
            $status = Get-Content "$guestDirectory/status.json" -Raw | ConvertFrom-Json
            $status.State | Should -Be 'Succeeded'
            $status.MdeRecovery.FailureMessage | Should -Be 'Onboarding blob unreachable'
        }
        It 'stops with the detailed status when MDE fails again after the reinstallation' {
            'Failed', 'Pending', 'Failed' | ForEach-Object { $script:mdeStates.Enqueue($_) }

            { Invoke-LocalBoxGuestAutomation $guestConfig $guestDirectory $guestFixture 'input.json' -ManifestPath $manifestFile } |
                Should -Throw '*MDE provisioning failed again after one reinstallation attempt. Detailed status: Onboarding blob unreachable*'

            Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter { $Arguments[0..1] -join ' ' -eq 'resource delete' }
            Should -Invoke Invoke-LocalBoxAutomationHealthProcess -Times 0
            (Get-Content "$guestDirectory/status.json" -Raw | ConvertFrom-Json).Phase | Should -Be 'ReferenceVmOnboarding'
        }
        It 'stops immediately when the failed extension cannot be removed' {
            $script:mdeStates.Enqueue('Failed')
            Mock Invoke-LocalBoxAz { throw 'Azure CLI resource delete failed: Conflict' } -ParameterFilter {
                $Arguments[0..1] -join ' ' -eq 'resource delete'
            }

            { Invoke-LocalBoxGuestAutomation $guestConfig $guestDirectory $guestFixture 'input.json' -ManifestPath $manifestFile } |
                Should -Throw '*MDE provisioning failed and the failed extension could not be removed*Conflict*'

            Should -Invoke Get-LocalBoxReferenceVmReadiness -Times 1 -Exactly
            Should -Invoke Invoke-LocalBoxAutomationHealthProcess -Times 0
        }
    }
    It 'captures prerequisite failures locally even before Azure authentication' {
        Mock Initialize-LocalBoxAutomationEnvironment { throw 'Get-VM unavailable' }
        { Invoke-LocalBoxGuestAutomation $guestConfig $guestDirectory $guestFixture 'input.json' -ManifestPath $manifestFile } | Should -Throw '*Get-VM unavailable*'
        $status = Get-Content "$guestDirectory/status.json" -Raw | ConvertFrom-Json
        $status.State | Should -Be 'Failed'
        $status.Phase | Should -Be 'Prerequisites'
        $status.Error | Should -Be 'Get-VM unavailable'
        Should -Invoke Start-Transcript -Times 1
        Should -Invoke Stop-Transcript -Times 1
        Should -Invoke Send-LocalBoxAutomationFiles -Times 0
        Should -Invoke Invoke-TestPreparation -Times 0
    }
    It 'reports kubectl provisioning failures and restores the caller PATH' {
        $callerPath = $env:PATH
        Mock Initialize-LocalBoxAutomationKubectl { $env:PATH = 'broken'; throw 'kubectl install failed' }
        { Invoke-LocalBoxGuestAutomation $guestConfig $guestDirectory $guestFixture 'input.json' -ManifestPath $manifestFile } | Should -Throw '*kubectl install failed*'
        $env:PATH | Should -Be $callerPath
        $status = Get-Content "$guestDirectory/status.json" -Raw | ConvertFrom-Json
        $status.State | Should -Be 'Failed'
        $status.Phase | Should -Be 'KubernetesClient'
        Should -Invoke Send-LocalBoxAutomationFiles -Times 1
        Should -Invoke Invoke-LocalBoxAutomationHealthProcess -Times 0
    }
    It 'preserves the original error if diagnostic upload also fails' {
        Mock Invoke-TestPreparation { throw 'Preparation failed' }
        Mock Send-LocalBoxAutomationFiles { throw 'Blob upload failed' }
        { Invoke-LocalBoxGuestAutomation $guestConfig $guestDirectory $guestFixture 'input.json' -ManifestPath $manifestFile } | Should -Throw '*Preparation failed*Blob upload failed*'
    }
    It 'records and uploads preparation failure without running tests or deleting the lab' {
        Mock Invoke-TestPreparation { throw 'Storage validation failed' }
        { Invoke-LocalBoxGuestAutomation $guestConfig $guestDirectory $guestFixture 'input.json' -ManifestPath $manifestFile } | Should -Throw '*Storage validation failed*'
        $status = Get-Content "$guestDirectory/status.json" -Raw | ConvertFrom-Json
        $status.State | Should -Be 'Failed'
        $status.Phase | Should -Be 'Preparation'
        Should -Invoke Send-LocalBoxAutomationFiles -Times 1
        Should -Invoke Invoke-LocalBoxAutomationHealthProcess -Times 0
        $env:AZURE_CONFIG_DIR | Should -Be 'caller-profile'
    }
    It 'fails on unsuccessful update assessment instead of claiming readiness' {
        Mock Invoke-LocalBoxAz { @{ status = 'Failed' } } -ParameterFilter { $Arguments[0..1] -join ' ' -eq 'connectedmachine assess-patches' }
        { Invoke-LocalBoxGuestAutomation $guestConfig $guestDirectory $guestFixture 'input.json' -ManifestPath $manifestFile } | Should -Throw '*assessment*'
        Should -Invoke Invoke-LocalBoxAutomationHealthProcess -Times 0
    }
    It 'propagates Full health process failure and cleans up the private kubeconfig' {
        Set-Content "$guestDirectory/aks.kubeconfig" 'private test fixture'
        Mock Invoke-LocalBoxAutomationHealthProcess { throw 'Full health failed' }
        { Invoke-LocalBoxGuestAutomation $guestConfig $guestDirectory $guestFixture 'input.json' -ManifestPath $manifestFile } | Should -Throw '*Full health failed*'
        Test-Path "$guestDirectory/aks.kubeconfig" | Should -BeFalse
        (Get-Content "$guestDirectory/status.json" -Raw | ConvertFrom-Json).State | Should -Be 'Failed'
    }
    It 'fails explicitly if diagnostic upload is unavailable' {
        Mock Send-LocalBoxAutomationFiles { throw 'Blob upload failed' }
        { Invoke-LocalBoxGuestAutomation $guestConfig $guestDirectory $guestFixture 'input.json' -ManifestPath $manifestFile } | Should -Throw '*Blob upload failed*'
        $env:AZURE_CONFIG_DIR | Should -Be 'caller-profile'
    }
}

Describe 'Non-blocking hosted LocalBox handoff' {
    BeforeEach {
        $lbHandoff = @{ Body = $null; Existing = $null; ExecutionState = 'Running'; ExitCode = $null; Downloads = 0; StatusRunId = $null }
        Mock Update-MhhToken {}
        Mock Write-Host {}
        Mock Write-Warning {}
        Mock Start-Sleep {}
        Mock Wait-LocalBoxNestedDeployment { throw 'The hook must not wait for the nested deployment.' }
        Mock Write-LocalBoxAutomationFailureDiagnostics {}
        Mock New-LocalBoxGuestCommand { 'guest code' }
        Mock Initialize-LocalBoxAutomationResults {
            @{ Vm = @{ location = 'spaincentral' }; Account = @{ name = 'localbox123'; primaryEndpoints = @{ blob = 'https://localbox123.blob.core.windows.net/' } }
               Container = 'microhack-automation' }
        }
        Mock Invoke-LocalBoxAutomationRequest {
            if ($Method -eq 'PUT') { $lbHandoff.Body = $Body; return @{} }
            if (-not $lbHandoff.Body) { return $lbHandoff.Existing }
            @{ properties = @{
                provisioningState = 'Succeeded'; parameters = $lbHandoff.Body.properties.parameters
                instanceView = @{ executionState = $lbHandoff.ExecutionState; exitCode = $lbHandoff.ExitCode; startTime = [datetime]::UtcNow.AddSeconds(5).ToString('o') }
            } }
        }
        Mock Invoke-LocalBoxAutomationAz {
            if ($Arguments[0..2] -join ' ' -eq 'storage blob list') { return }
            if ($Arguments[0..2] -join ' ' -eq 'storage blob download') {
                $lbHandoff.Downloads++
                $file = $Arguments[[array]::IndexOf($Arguments, '--file') + 1]
                @{
                    RunId = $lbHandoff.StatusRunId; PackageHash = 'package'; AksAdminGroupObjectId = $group; SubscriptionId = $subscription
                    ResourceGroupName = 'rg-localbox-shared'; State = 'Succeeded'; Upstream = $suite; Sovereign = $suite
                    UpdateAssessment = @{ Status = 'Succeeded'; Timestamp = [datetime]::UtcNow.ToString('o') }
                } | ConvertTo-Json -Depth 8 | Set-Content $file
                return
            }
            throw "Unexpected CLI request: $Arguments"
        }
        $package = @{ Hash = 'package'; Archive = 'UEs=' }
        function New-ExistingCommand([string]$ExecutionState, $ExitCode, [string]$Attempt, [string]$PackageHash = 'package') {
            $parameters = @(
                @{ name = 'RunId'; value = $lbHandoff.StatusRunId }; @{ name = 'PackageHash'; value = $PackageHash }
                @{ name = 'GroupId'; value = $group }; @{ name = 'StartedAfter'; value = '2026-12-27T00:00:00Z' }
            )
            if ($Attempt) { $parameters += @{ name = 'Attempt'; value = $Attempt } }
            @{ properties = @{ provisioningState = 'Succeeded'; parameters = $parameters
                instanceView = @{ executionState = $ExecutionState; exitCode = $ExitCode; startTime = '2026-12-27T00:01:00Z' } } }
        }
        $lbHandoff.StatusRunId = [guid]::NewGuid().ToString()
    }
    It 'submits one asynchronous pipeline that waits for Azure Local inside the VM and returns once it runs' {
        $result = Start-LocalBoxHostedAutomation $subscription rg-localbox-shared $group -Package $package
        $result.State | Should -Be 'Running'
        $result.Attempt | Should -Be 1
        $result.CommandName | Should -Be 'sovereign-localbox-prepare'
        $result.StatusUri | Should -Be "https://localbox123.blob.core.windows.net/microhack-automation/$($result.RunId)/status.json"
        $lbHandoff.Body.properties.asyncExecution | Should -BeTrue
        $lbHandoff.Body.properties.timeoutInSeconds | Should -Be (28800 + 43200)
        ($lbHandoff.Body.properties.parameters | Where-Object name -eq Attempt).value | Should -Be '1'
        Should -Invoke New-LocalBoxGuestCommand -Times 1 -Exactly -ParameterFilter {
            $Configuration.AzureLocalTimeoutSeconds -eq 28800 -and $Configuration.RunId -eq $result.RunId -and $Archive -eq 'UEs='
        }
        Should -Invoke Wait-LocalBoxNestedDeployment -Times 0
        Should -Invoke Invoke-LocalBoxAutomationAz -Times 0 -ParameterFilter { $Arguments[2] -eq 'download' }
    }
    It 'does not resubmit a pipeline that is still running' {
        $lbHandoff.Existing = New-ExistingCommand 'Running' $null '1'
        $result = Start-LocalBoxHostedAutomation $subscription rg-localbox-shared $group -Package $package
        $result.State | Should -Be 'Running'
        $result.RunId | Should -Be $lbHandoff.StatusRunId
        Should -Invoke Invoke-LocalBoxAutomationRequest -Times 0 -ParameterFilter { $Method -eq 'PUT' }
    }
    It 'keeps the existing guard against replacing an active run from other content' {
        $lbHandoff.Existing = New-ExistingCommand 'Running' $null '1' 'old-package'
        { Start-LocalBoxHostedAutomation $subscription rg-localbox-shared $group -Package $package } | Should -Throw '*different content or group*'
        Should -Invoke Invoke-LocalBoxAutomationRequest -Times 0 -ParameterFilter { $Method -eq 'PUT' }
    }
    It 'does not resubmit a pipeline that already succeeded and reports verified readiness' {
        $lbHandoff.Existing = New-ExistingCommand 'Succeeded' 0 '1'
        $result = Start-LocalBoxHostedAutomation $subscription rg-localbox-shared $group -Package $package
        $result.State | Should -Be 'Ready'
        Should -Invoke Invoke-LocalBoxAutomationRequest -Times 0 -ParameterFilter { $Method -eq 'PUT' }
        Should -Invoke Invoke-LocalBoxAutomationAz -Times 1 -Exactly -ParameterFilter { $Arguments[0..2] -join ' ' -eq 'storage blob list' }
    }
    It 'resubmits a failed first attempt once as attempt 2 after printing its diagnostics' {
        $lbHandoff.Existing = New-ExistingCommand 'Failed' 1 $null
        $result = Start-LocalBoxHostedAutomation $subscription rg-localbox-shared $group -Package $package
        $result.Attempt | Should -Be 2
        $result.RunId | Should -Not -Be $lbHandoff.StatusRunId
        ($lbHandoff.Body.properties.parameters | Where-Object name -eq Attempt).value | Should -Be '2'
        Should -Invoke Write-LocalBoxAutomationFailureDiagnostics -Times 1 -Exactly -ParameterFilter { $RunId -eq $lbHandoff.StatusRunId }
    }
    It 'stops after the second failed attempt without resubmitting' {
        $lbHandoff.Existing = New-ExistingCommand 'TimedOut' 1 '2'
        { Start-LocalBoxHostedAutomation $subscription rg-localbox-shared $group -Package $package } | Should -Throw '*failed on attempt 2 of 2*No further automatic resubmission*'
        Should -Invoke Invoke-LocalBoxAutomationRequest -Times 0 -ParameterFilter { $Method -eq 'PUT' }
    }
    It 'resubmits once when the first run fails right after submission' {
        $puts = @{ Count = 0 }
        Mock Invoke-LocalBoxAutomationRequest {
            if ($Method -eq 'PUT') { $puts.Count++; $lbHandoff.Body = $Body; return @{} }
            if (-not $lbHandoff.Body) { return $null }
            $state = if ($puts.Count -eq 1) { 'Failed' } else { 'Running' }
            @{ properties = @{ provisioningState = 'Succeeded'; parameters = $lbHandoff.Body.properties.parameters
                instanceView = @{ executionState = $state; exitCode = 1; startTime = [datetime]::UtcNow.AddSeconds(5).ToString('o') } } }
        }
        $result = Start-LocalBoxHostedAutomation $subscription rg-localbox-shared $group -Package $package
        $result.State | Should -Be 'Running'
        $result.Attempt | Should -Be 2
        $puts.Count | Should -Be 2
        Should -Invoke Write-LocalBoxAutomationFailureDiagnostics -Times 1 -Exactly
    }
    It 'fails the hook when the pipeline fails right after submission twice' {
        $lbHandoff.ExecutionState = 'Failed'
        $lbHandoff.ExitCode = 1
        { Start-LocalBoxHostedAutomation $subscription rg-localbox-shared $group -Package $package } | Should -Throw '*failed right after submission on attempt 2 of 2*'
        Should -Invoke Invoke-LocalBoxAutomationRequest -Times 2 -Exactly -ParameterFilter { $Method -eq 'PUT' }
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { $Object -like '*Pipeline handoff: FAILED*' }
        Should -Invoke Write-LocalBoxAutomationFailureDiagnostics -Times 2 -Exactly
    }
    It 'returns Submitted without failing when the Client has not started the command yet' {
        $lbHandoff.ExecutionState = 'Pending'
        $result = Start-LocalBoxHostedAutomation $subscription rg-localbox-shared $group -Package $package -HandoffTimeoutSeconds 0
        $result.State | Should -Be 'Submitted'
        Should -Invoke Write-Warning -Times 1 -Exactly -ParameterFilter { $Message -like '*has not reported Running*' }
    }
}

Describe 'Results Blob access propagation' {
    BeforeEach {
        $blob = @{ Calls = 0; FailUntil = 2; Message = 'You do not have the required permissions needed to perform this operation.' }
        Mock Write-Host {}
        Mock Start-Sleep {}
        Mock Invoke-LocalBoxAutomationAz {
            $blob.Calls++
            if ($blob.Calls -le $blob.FailUntil) { throw "LocalBox automation Azure CLI failed: $($blob.Message)" }
        }
    }
    It 'waits for role propagation and logs the wait once instead of each failed read' {
        Wait-LocalBoxBlobAccess -StorageAccountName localbox123 -Container microhack-automation
        $blob.Calls | Should -Be 3
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { $Object -like '*Waiting up to*Storage Blob Data Contributor*' }
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { $Object -like '*now effective*' }
    }
    It 'fails with a clear message when access never becomes effective' {
        $blob.FailUntil = 100
        { Wait-LocalBoxBlobAccess -StorageAccountName localbox123 -Container microhack-automation -TimeoutSeconds 0 } |
            Should -Throw '*did not become effective*'
    }
    It 'does not wait on errors that are not permission propagation' {
        $blob.Message = 'StorageAccountNotFound'
        { Wait-LocalBoxBlobAccess -StorageAccountName localbox123 -Container microhack-automation } | Should -Throw '*StorageAccountNotFound*'
        Should -Invoke Start-Sleep -Times 0
    }
}

Describe 'Guest wait for the in-VM Azure Local deployment' {
    BeforeAll {
        if (-not (Get-Command Invoke-LocalBoxAz -ErrorAction SilentlyContinue)) {
            function Invoke-LocalBoxAz { param($Arguments, $TimeoutSeconds, [switch]$NoOutput) }
        }
        if (-not (Get-Command Get-LocalBoxResource -ErrorAction SilentlyContinue)) {
            function Get-LocalBoxResource { param($Id, $TimeoutSeconds) }
        }
    }
    BeforeEach {
        $azureLocal = @{ Polls = 0; Deployments = @(); Startup = $null; Active = $true; ResourcesReady = $true }
        $startupPath = Join-Path $TestDrive "state-$([guid]::NewGuid()).json"
        $markerPath = Join-Path $TestDrive "retry-$([guid]::NewGuid()).json"
        $retryScript = Join-Path $TestDrive 'localbox-validation-retry.ps1'
        Set-Content $retryScript '# retry helper'
        $probe = @{ StartupStatePath = $startupPath; RetryMarkerPath = $markerPath; RetryScriptPath = $retryScript }
        Mock Start-Sleep {}
        Mock Write-Host {}
        Mock Write-Warning {}
        Mock Test-LocalBoxAutomationStartupActive { $azureLocal.Active }
        Mock Invoke-LocalBoxAutomationValidationRetryProcess {}
        Mock Invoke-LocalBoxAz {
            switch ($Arguments[0..2] -join ' ') {
                'deployment group list' { $azureLocal.Polls++; return $azureLocal.Deployments }
                'resource list --subscription' {
                    foreach ($type in @('Microsoft.AzureStackHCI/clusters', 'Microsoft.ResourceConnector/appliances', 'Microsoft.ExtendedLocation/customLocations')) {
                        @{ type = $type; id = "/$type/test" }
                    }
                    return
                }
                'deployment operation group' {
                    return @(@{ properties = @{ provisioningState = 'Failed'; targetResource = @{ resourceType = 'Microsoft.AzureStackHCI/clusters/deploymentSettings' }
                        statusMessage = @{ error = @{ code = 'UpdateDeploymentSettingsDataFailed'
                            message = 'Name=Download content for deployment; Exception=Timeout of 7200 seconds reached for interface' } } } })
                }
            }
            throw "Unexpected CLI request: $Arguments"
        }
        Mock Get-LocalBoxResource {
            @{ properties = @{ provisioningState = 'Succeeded'; connectivityStatus = 'Connected'; status = 'Running'
                clusterExtensionIds = @('/test/hybridaksextension') } }
        }
        function Set-StartupState([hashtable]$State) { $State | ConvertTo-Json | Set-Content $startupPath }
    }
    It 'follows startup, validation and deployment until Azure Local is ready, publishing each change once' {
        Set-StartupState @{ State = 'Running'; Phase = 'NestedDeployment'; Message = 'Building nested cluster' }
        $validate = @{ name = 'localcluster-validate'; properties = @{ provisioningState = 'Succeeded' } }
        Mock Invoke-LocalBoxAz {
            $azureLocal.Polls++
            if ($azureLocal.Polls -le 2) { return }
            if ($azureLocal.Polls -eq 3) { return @{ name = 'localcluster-validate'; properties = @{ provisioningState = 'Running' } } }
            $validate
            @{ name = 'localcluster-deploy'; properties = @{ provisioningState = $(if ($azureLocal.Polls -eq 4) { 'Running' } else { 'Succeeded' }) } }
        } -ParameterFilter { ($Arguments[0..2] -join ' ') -eq 'deployment group list' }
        $published = [Collections.Generic.List[string]]::new()
        Wait-LocalBoxAzureLocalReady -SubscriptionId $subscription -ResourceGroupName rg-localbox-shared -PollSeconds 1 `
            -ProbeParameters $probe -OnProgress { param($Detail) $published.Add($Detail) }
        $azureLocal.Polls | Should -Be 5
        $published.Count | Should -Be 4
        $published[0] | Should -BeLike '*NestedDeployment*Building nested cluster*'
        $published[-1] | Should -BeLike 'Azure Local is deployed and connected*'
    }
    It 'stops immediately with the upstream message when startup reports Failed' {
        Set-StartupState @{ State = 'Failed'; Phase = 'BaseImages'; Code = 'BaseImageDownloadFailed'; Message = 'AzCopy failed with HTTP 403' }
        { Wait-LocalBoxAzureLocalReady -SubscriptionId $subscription -ResourceGroupName rg-localbox-shared -ProbeParameters $probe } |
            Should -Throw '*startup failed during BaseImages*BaseImageDownloadFailed*HTTP 403*'
        Should -Invoke Start-Sleep -Times 0
    }
    It 'fails when localcluster-deploy fails' {
        $azureLocal.Deployments = @(@{ name = 'localcluster-deploy'; properties = @{ provisioningState = 'Failed' } })
        { Wait-LocalBoxAzureLocalReady -SubscriptionId $subscription -ResourceGroupName rg-localbox-shared -ProbeParameters $probe } |
            Should -Throw '*localcluster-deploy ended as Failed*'
    }
    It 'fails when the startup process exits without starting Azure Local' {
        Set-StartupState @{ State = 'Running'; Phase = 'NestedDeployment'; Message = 'Building' }
        $azureLocal.Active = $false
        { Wait-LocalBoxAzureLocalReady -SubscriptionId $subscription -ResourceGroupName rg-localbox-shared -PollSeconds 1 `
            -ProbeParameters ($probe + @{ ExitGraceSeconds = 0 }) } | Should -Throw '*startup stopped*without starting the Azure Local deployment*'
    }
    It 'tolerates transient Azure CLI errors' {
        $azureLocal.Deployments = @(@{ name = 'localcluster-deploy'; properties = @{ provisioningState = 'Succeeded' } })
        $cliErrors = @{ Count = 0 }
        Mock Invoke-LocalBoxAz {
            $cliErrors.Count++
            if ($cliErrors.Count -le 2) { throw 'Azure CLI timed out.' }
            $azureLocal.Deployments
        } -ParameterFilter { ($Arguments[0..2] -join ' ') -eq 'deployment group list' }
        Wait-LocalBoxAzureLocalReady -SubscriptionId $subscription -ResourceGroupName rg-localbox-shared -PollSeconds 1 -ProbeParameters $probe
        $cliErrors.Count | Should -Be 3
    }
    It 'waits for the upstream startup to install Azure CLI and Hyper-V tools before continuing' {
        $tools = @{ Polls = 0 }
        Mock Get-LocalBoxAutomationMachineVariable { if ($Name -eq 'PATH') { 'C:\Tools' } else { 'value' } }
        Mock Get-Command { $tools.Polls++; if ($tools.Polls -gt 2) { @{ Name = $Name } } } -ParameterFilter { $Name -in @('az', 'Get-VM') }
        Wait-LocalBoxAutomationPrerequisites -StartupStatePath $startupPath -PollSeconds 1
        Should -Invoke Start-Sleep -Times 1 -Exactly
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { $Object -like 'Waiting for the upstream LocalBox startup to install prerequisites*az*Get-VM*' }
    }
    It 'stops waiting for prerequisites when the upstream startup reports Failed' {
        Mock Get-LocalBoxAutomationMachineVariable { $null }
        Set-StartupState @{ State = 'Failed'; Phase = 'Prerequisites'; Code = 'StartupPrerequisitesFailed'; Message = 'WinGet failed' }
        { Wait-LocalBoxAutomationPrerequisites -StartupStatePath $startupPath } | Should -Throw '*Prerequisites*StartupPrerequisitesFailed*WinGet failed*'
        Should -Invoke Start-Sleep -Times 0
    }
    It 'retries a download-timeout validation failure once and records the attempt first' {
        $azureLocal.Deployments = @(@{ name = 'localcluster-validate'; properties = @{ provisioningState = 'Failed'; correlationId = '40000000-0000-0000-0000-000000000001' } })
        Mock Invoke-LocalBoxAutomationValidationRetryProcess { Test-Path $markerPath | Should -BeTrue }
        $first = Get-LocalBoxAzureLocalProgress -SubscriptionId $subscription -ResourceGroupName rg-localbox-shared -Tracking @{ StartedAt = [datetime]::UtcNow } @probe
        $first.Ready | Should -BeFalse
        Should -Invoke Invoke-LocalBoxAutomationValidationRetryProcess -Times 1 -Exactly -ParameterFilter { $CorrelationId -eq '40000000-0000-0000-0000-000000000001' }
        { Get-LocalBoxAzureLocalProgress -SubscriptionId $subscription -ResourceGroupName rg-localbox-shared -Tracking @{ StartedAt = [datetime]::UtcNow } @probe } |
            Should -Throw '*failed again after its one automatic retry*'
        Should -Invoke Invoke-LocalBoxAutomationValidationRetryProcess -Times 1 -Exactly
    }
}
