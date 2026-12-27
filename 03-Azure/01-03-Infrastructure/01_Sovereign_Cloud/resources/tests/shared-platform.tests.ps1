BeforeAll {
    $root = (Resolve-Path "$PSScriptRoot/../..").Path
    function Get-MhhStableHash {
        param([Parameter(Mandatory, Position = 0)][string[]]$Value, [int]$Length = 24)
        $joined = (@($Value | ForEach-Object { $_.ToLowerInvariant() } | Sort-Object) -join '|')
        $bytes = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($joined))
        (-join ($bytes | ForEach-Object { $_.ToString('x2') })).Substring(0, $Length)
    }
    function Update-MhhToken {}
    . "$root/labautomation/shared-platform.ps1"
    $candidates = Get-MhhComputeCandidates -Path "$root/labautomation/compute-candidates.json"

    function New-Sku([string]$Name, [string]$Family, [string]$Reason) {
        [pscustomobject]@{ Name = $Name; Family = $Family; Restricted = [bool]$Reason; Reason = $Reason }
    }
    function New-Usage([hashtable]$Limits, [int]$Cores = 1000) {
        $usage = @{ cores = @{ Current = 0; Limit = $Cores } }
        foreach ($key in $Limits.Keys) { $usage[$key.ToLowerInvariant()] = @{ Current = 0; Limit = $Limits[$key] } }
        $usage
    }
}

Describe 'Shared platform compute selection' {
    It 'picks the first offered size with quota for every pool' {
        $skus = @(
            New-Sku 'Standard_DC8as_v6' 'standardDCasv6Family'
            New-Sku 'Standard_D4s_v5' 'standardDSv5Family'
            New-Sku 'Standard_D8s_v5' 'standardDSv5Family'
        )
        $usage = New-Usage @{ standardDCasv6Family = 100; standardDSv5Family = 200 }
        $sizing = Get-MhhSharedPlatformSizing -ParticipantCount 50
        $result = Resolve-MhhSharedPlatformCompute -Location 'swedencentral' -Skus $skus -Usage $usage -Candidates $candidates -Sizing $sizing

        $result.Ready | Should -BeTrue
        $result.Pools.confidential.Size | Should -Be 'Standard_DC8as_v6'
        $result.Pools.confidential.Count | Should -Be 2
        $result.Pools.system.Size | Should -Be 'Standard_D4s_v5'
        $result.Pools.general.Size | Should -Be 'Standard_D8s_v5'
        $result.Pools.general.MaxCount | Should -Be 7
        $result.Pools.general.Count | Should -Be 4
    }

    It 'explains why each skipped candidate was rejected' {
        $skus = @(
            New-Sku 'Standard_DC8as_v6' 'standardDCasv6Family'
            New-Sku 'Standard_DC8ads_v6' 'standardDCadsv6Family' 'NotAvailableForSubscription'
            New-Sku 'Standard_EC8as_v5' 'standardECASv5Family'
            New-Sku 'Standard_EC2as_v5' 'standardECASv5Family'
        )
        $usage = New-Usage @{ standardDCasv6Family = 0; standardECASv5Family = 100 }
        $result = Resolve-MhhSharedPlatformCompute -Location 'northeurope' -Skus $skus -Usage $usage -Candidates $candidates -Sizing (Get-MhhSharedPlatformSizing -ParticipantCount 1)

        $result.Ready | Should -BeTrue
        $rows = $result.Rows | Where-Object Pool -eq 'confidential'
        ($rows | Where-Object Size -eq 'Standard_DC8as_v6').Status | Should -Be 'quota short'
        ($rows | Where-Object Size -eq 'Standard_DC8ads_v6').Status | Should -Be 'restricted'
        ($rows | Where-Object Size -eq 'Standard_DC8ads_v6').Detail | Should -Be 'NotAvailableForSubscription'
        ($rows | Where-Object Size -eq 'Standard_EC8as_v6').Status | Should -Be 'not offered'
        $result.Pools.confidential.Size | Should -Be 'Standard_EC8as_v5'
        $result.Pools.system.Size | Should -Be 'Standard_EC2as_v5'
        $result.Pools.general.Size | Should -Be 'Standard_EC8as_v5'
    }

    It 'counts quota used by earlier pools in the same family' {
        $skus = @(
            New-Sku 'Standard_EC8as_v5' 'standardECASv5Family'
            New-Sku 'Standard_EC2as_v5' 'standardECASv5Family'
        )
        # Confidential needs (1+1)*8 = 16 and system (2+1)*2 = 6; a limit of 22 leaves nothing for general (16).
        $usage = New-Usage @{ standardECASv5Family = 22 }
        $result = Resolve-MhhSharedPlatformCompute -Location 'northeurope' -Skus $skus -Usage $usage -Candidates $candidates -Sizing (Get-MhhSharedPlatformSizing -ParticipantCount 1)

        $result.Ready | Should -BeFalse
        $result.Pools.general | Should -BeNullOrEmpty
        $result.Shortfalls.general.Family | Should -Be 'standardECASv5Family'
        ($result.Rows | Where-Object { $_.Pool -eq 'general' -and $_.Size -eq 'Standard_EC8as_v5' }).Detail | Should -Match '^standardECASv5Family: 0 of 16'
    }

    It 'fails on regional vCPU quota even when every family fits' {
        $skus = @(
            New-Sku 'Standard_DC8as_v6' 'standardDCasv6Family'
            New-Sku 'Standard_D4s_v5' 'standardDSv5Family'
            New-Sku 'Standard_D8s_v5' 'standardDSv5Family'
        )
        $usage = New-Usage @{ standardDCasv6Family = 100; standardDSv5Family = 100 } -Cores 20
        $result = Resolve-MhhSharedPlatformCompute -Location 'swedencentral' -Skus $skus -Usage $usage -Candidates $candidates -Sizing (Get-MhhSharedPlatformSizing -ParticipantCount 1)
        $result.Ready | Should -BeFalse
        ($result.Rows | Where-Object Pool -eq 'all').Detail | Should -Match 'regional vCPUs: 20 of'
    }

    It 'only proposes AMD SEV-SNP sizes for the confidential pool' {
        foreach ($candidate in $candidates.pools.confidential) {
            $candidate.size | Should -Match '^Standard_[DE]C\d+a(d)?s_v[56]$'
        }
    }

    It 'tries the preferred regions first, then the EU and UK fallbacks, once each' {
        $locations = Get-MhhSharedPlatformLocations -PreferredLocation @('NorthEurope, swedencentral') -Candidates $candidates
        $locations[0..1] | Should -Be @('northeurope', 'swedencentral')
        ($locations | Group-Object | Where-Object Count -gt 1) | Should -BeNullOrEmpty
        $locations | Should -Not -Contain 'westus2'
    }

    It 'recognises a region that does not accept the cluster' {
        Test-MhhRegionRejectedFailure "RequestDisallowedByAzure: The selected region is currently not accepting new customers: https://aka.ms/locationineligible." | Should -BeTrue
        Test-MhhRegionRejectedFailure 'QuotaExceeded' | Should -BeFalse
    }
}

Describe 'Participant namespaces' {
    It 'derives three stable lowercase namespaces per participant' {
        $first = Get-MhhLabNamespaces -ParticipantObjectId '00000000-0000-0000-0000-000000000001'
        $again = Get-MhhLabNamespaces -ParticipantObjectId '00000000-0000-0000-0000-000000000001'
        $first.Lab | Should -Match '^lab-[0-9a-f]{8}$'
        $first.Azure | Should -Be "$($first.Lab)-azure"
        $first.Edge | Should -Be "$($first.Lab)-edge"
        $again.Lab | Should -Be $first.Lab
        (Get-MhhLabNamespaces -ParticipantObjectId '00000000-0000-0000-0000-000000000002').Lab | Should -Not -Be $first.Lab
    }

    It 'enforces Pod Security baseline with quota room for both LoadBalancers' {
        $yaml = Get-Content "$root/labautomation/shared-platform/lab-namespace.yaml" -Raw
        $yaml | Should -Match 'pod-security.kubernetes.io/enforce: baseline'
        [int]([regex]::Match($yaml, 'services.loadbalancers: "(\d+)"').Groups[1].Value) | Should -Be 2
        [int]([regex]::Match($yaml, 'services.nodeports: "(\d+)"').Groups[1].Value) | Should -BeGreaterOrEqual 2
        $yaml | Should -Match 'values: \[lab\]'
    }

    It 'keeps every participant pod unprivileged and only the organizer agent privileged' {
        $participant = Get-Content "$root/walkthrough/challenge-05/attestation/manifest.yaml" -Raw
        $participant | Should -Not -Match 'privileged: true'
        $participant | Should -Not -Match '(?m)^\s*(- )?hostPath:'
        $participant | Should -Match 'ATTEST_AGENT_URL'
        $voting = Get-Content "$root/walkthrough/challenge-05/Deploy-VotingAppCC.ps1" -Raw
        $voting | Should -Not -Match 'privileged: true'
        $voting | Should -Not -Match '(?m)^\s*(- )?hostPath:'

        $agent = Get-Content "$root/labautomation/shared-platform/attestation-agent.yaml" -Raw
        $agent | Should -Match 'namespace: cc-system'
        $agent | Should -Match 'internalTrafficPolicy: Local'
        $agent | Should -Match 'workload, operator: Equal, value: confidential'
        (Get-Content "$root/labautomation/shared-platform.bicep" -Raw) | Should -Match "'cc-system'"
    }
}

Describe 'In-cluster setup bundle' {
    BeforeAll {
        $labs = @('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000002') | ForEach-Object { Get-MhhLabNamespaces -ParticipantObjectId $_ }
        $bundle = Join-Path ([IO.Path]::GetTempPath()) "shared-platform-tests-$([guid]::NewGuid().ToString('N'))"
        New-MhhSharedPlatformBundle -Labs $labs -Directory $bundle -Platform
    }
    AfterAll { Remove-Item -LiteralPath $bundle -Recurse -Force -ErrorAction SilentlyContinue }

    It 'contains the manifests, the attestation app and an LF-only setup script' {
        foreach ($file in 'setup.sh', 'labs.txt', 'node-reader.yaml', 'lab-namespace.yaml', 'vcluster-values.yaml', 'attestation-agent.yaml', 'app.py', 'config_snp.json', 'index.html') {
            Test-Path (Join-Path $bundle $file) | Should -BeTrue -Because $file
        }
        [IO.File]::ReadAllText((Join-Path $bundle 'setup.sh')) | Should -Not -Match "`r"
    }

    It 'pins the vCluster chart and gives each site its own namespace and local port' {
        $script = Get-Content (Join-Path $bundle 'setup.sh') -Raw
        $script | Should -Match ([regex]::Escape("--version $script:MhhVClusterChartVersion"))
        $script | Should -Match 'helm upgrade --install azure loft/vcluster .* -n "\$azure" .*127\.0\.0\.1:16443'
        $script | Should -Match 'helm upgrade --install edge loft/vcluster .* -n "\$edge" .*127\.0\.0\.1:17443'
        $script | Should -Match 'kubectl apply -f attestation-agent.yaml'
        $script | Should -Match 'LABS_READY'
    }

    It 'lists every participant once and lets each read node labels' {
        (Get-Content (Join-Path $bundle 'labs.txt') | Where-Object { $_ }).Count | Should -Be 2
        $reader = Get-Content (Join-Path $bundle 'node-reader.yaml') -Raw
        $reader | Should -Match 'resources: \[nodes\], verbs: \[get, list, watch\]'
        foreach ($lab in $labs) { $reader | Should -Match $lab.ObjectId }
    }

    It 'leaves the attestation agent alone for later batches' {
        $later = Join-Path ([IO.Path]::GetTempPath()) "shared-platform-tests-$([guid]::NewGuid().ToString('N'))"
        try {
            New-MhhSharedPlatformBundle -Labs @($labs[1]) -Directory $later
            (Get-Content (Join-Path $later 'setup.sh') -Raw) | Should -Not -Match 'attestation-agent.yaml'
        }
        finally { Remove-Item -LiteralPath $later -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'finds the Challenge 5 sources in the MicroHack platform layout (lab + solutions)' {
        $content = Join-Path ([IO.Path]::GetTempPath()) "shared-platform-layout-$([guid]::NewGuid().ToString('N'))"
        try {
            $lab = New-Item -ItemType Directory -Path (Join-Path $content 'lab/shared-platform') -Force
            Copy-Item "$root/labautomation/shared-platform.ps1" (Join-Path $content 'lab')
            Copy-Item "$root/labautomation/shared-platform/*.yaml" $lab
            $c5 = Join-Path $content 'solutions/walkthrough/challenge-05'
            New-Item -ItemType Directory -Path "$c5/attestation", "$c5/resources/azure-voting-app/attestation/templates" -Force | Out-Null
            Copy-Item "$root/walkthrough/challenge-05/attestation/app.py" "$c5/attestation"
            Copy-Item "$root/walkthrough/challenge-05/resources/azure-voting-app/attestation/config_snp.json" "$c5/resources/azure-voting-app/attestation"
            Copy-Item "$root/walkthrough/challenge-05/resources/azure-voting-app/attestation/templates/index.html" "$c5/resources/azure-voting-app/attestation/templates"
            $out = Join-Path $content 'bundle'
            $script = "function Update-MhhToken {}; . '$content/lab/shared-platform.ps1'; " +
                "New-MhhSharedPlatformBundle -Labs @([pscustomobject]@{ ObjectId = 'x'; Lab = 'l'; Azure = 'a'; Edge = 'e' }) -Directory '$out' | Out-Null"
            pwsh -NoProfile -NonInteractive -Command $script
            $LASTEXITCODE | Should -Be 0
            Test-Path (Join-Path $out 'app.py') | Should -BeTrue
        }
        finally { Remove-Item -LiteralPath $content -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Participant lab deployment' {
    It 'deploys no compute and publishes the participant namespaces' {
        $source = Get-Content "$root/labautomation/deploy-lab.ps1" -Raw
        $source | Should -Not -Match 'Invoke-MhhDeploymentWithRegionFallback'
        $source | Should -Not -Match 'sovereign-lab\.bicep'
        foreach ($name in 'Challenge 5 Namespace', 'Challenge 7 Azure Site Namespace', 'Challenge 7 Edge Site Namespace') {
            $source | Should -Match ([regex]::Escape($name))
        }
        Test-Path "$root/labautomation/sovereign-lab.bicep" | Should -BeFalse
    }

    It 'names the subscription deployment per location, so a lab user can return in another region' {
        (Get-Content "$root/labautomation/deploy-lab.ps1" -Raw) | Should -Match '\$deploymentName = "lab-\$stableHash-\$effectiveLocation"'
    }
}
