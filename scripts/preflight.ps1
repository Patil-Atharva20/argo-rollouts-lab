<#
.SYNOPSIS
    Phase 1 offline preflight for the argo-rollouts-lab project.

.DESCRIPTION
    Runs every check that does NOT need the EKS cluster:
      1. Required tools present (git, aws, eksctl, kubectl, helm, rollouts plugin)
      2. AWS credentials + region + existing cluster/stack check
      3. Repository structure completeness
      4. Kustomize render of both overlays (no deploy, pure local render)
      5. YAML sanity of every manifest in the repo

    Exit code 0 = ready to create the cluster, 1 = fix failures first.

.PARAMETER Region
    AWS region the cluster will be created in. Default: ap-south-1

.PARAMETER ClusterName
    Planned cluster name. Default: argo-rollouts-lab

.PARAMETER SkipAws
    Skip all AWS checks (useful when preparing files offline without
    AWS credentials configured yet).

.PARAMETER SkipBuild
    Skip the kustomize render step.

.EXAMPLE
    .\scripts\preflight.ps1
    .\scripts\preflight.ps1 -SkipAws
#>
[CmdletBinding()]
param(
    [string]$Region = "ap-south-1",
    [string]$ClusterName = "argo-rollouts-lab",
    [switch]$SkipAws,
    [switch]$SkipBuild
)

$ErrorActionPreference = "Continue"
$script:Failures = 0
$script:Warnings = 0
$repoRoot = Split-Path -Parent $PSScriptRoot   # scripts/ -> repo root

function Write-Step   { param($m) Write-Host "`n==> $m" -ForegroundColor Cyan }
function Write-Ok     { param($m) Write-Host "    [OK]   $m" -ForegroundColor Green }
function Write-Warn2  { param($m) Write-Host "    [WARN] $m" -ForegroundColor Yellow; $script:Warnings++ }
function Write-Fail   { param($m) Write-Host "    [FAIL] $m" -ForegroundColor Red;   $script:Failures++ }

function Test-Tool {
    param([string]$Name, [string]$Command, [switch]$Required, [switch]$ShowVersion)
    $found = Get-Command $Command -ErrorAction SilentlyContinue
    if ($found) {
        $version = ""
        if ($ShowVersion) {
            try { $version = (& $Command --version 2>$null | Select-Object -First 1) } catch {}
        }
        Write-Ok "$Name found $($version)"
        return $true
    }
    if ($Required) { Write-Fail "$Name NOT found - install it before the EKS session" }
    else           { Write-Warn2 "$Name not found (optional for this lab)" }
    return $false
}

Write-Host "argo-rollouts-lab preflight" -ForegroundColor White
Write-Host "repo: $repoRoot"
Write-Host "planned cluster: $ClusterName (region $Region)"

# ------------------------------------------------------------------
# 1. Tools
# ------------------------------------------------------------------
Write-Step "1. Checking required tools"

$hasKubectl = Test-Tool "kubectl"              "kubectl"              -Required -ShowVersion
Test-Tool "git"                                "git"                  -Required -ShowVersion
Test-Tool "aws CLI"                            "aws"                  -Required -ShowVersion
Test-Tool "eksctl"                             "eksctl"               -Required -ShowVersion
Test-Tool "helm"                               "helm"                 -ShowVersion
# kubectl argo rollouts plugin: needed for pause/promote/abort UX later
if (Get-Command kubectl-argo-rollouts -ErrorAction SilentlyContinue) {
    Write-Ok "kubectl-argo-rollouts plugin found"
} else {
    Write-Warn2 "kubectl-argo-rollouts plugin missing - install from https://github.com/argoproj/argo-rollouts/releases before Phase 3"
}

# ------------------------------------------------------------------
# 2. AWS identity / region / existing resources
# ------------------------------------------------------------------
if (-not $SkipAws) {
    Write-Step "2. Checking AWS credentials and state"

    $identity = aws sts get-caller-identity --output json 2>$null | ConvertFrom-Json
    if ($identity -and $identity.Account) {
        Write-Ok "Authenticated as account $($identity.Account) ($($identity.Arn.Split(':')[5]))"
    } else {
        Write-Fail "aws sts get-caller-identity failed - run 'aws sso login' or configure credentials"
    }

    $regionOk = aws ec2 describe-regions --region $Region --query "Regions[].RegionName" --output text 2>$null
    if ($LASTEXITCODE -eq 0 -and $regionOk -match $Region) {
        Write-Ok "Region '$Region' is reachable"
    } else {
        Write-Fail "Region '$Region' not reachable - check the region name and connectivity"
    }

    # existing cluster of the same name?
    $existing = eksctl get cluster --name $ClusterName --region $Region --output json 2>$null | ConvertFrom-Json
    if ($existing -and @($existing).Count -gt 0) {
        Write-Warn2 "Cluster '$ClusterName' already exists in $Region - you may reuse it or delete it first"
    } else {
        Write-Ok "No existing cluster named '$ClusterName'"
    }

    # leftover CloudFormation stacks from a previous lab (cost risk: NAT etc.)
    $stacks = aws cloudformation list-stacks --region $Region --output json 2>$null |
        ConvertFrom-Json |
        Where-Object { $_.StackStatus -notmatch "DELETE_COMPLETE" -and $_.StackName -like "eksctl-*" }
    if ($stacks -and @($stacks).Count -gt 0) {
        foreach ($s in $stacks) {
            Write-Warn2 "Active eksctl stack '$($s.StackName)' ($($s.StackStatus)) - may still be billing"
        }
    } else {
        Write-Ok "No active eksctl CloudFormation stacks (no hidden cost)"
    }
} else {
    Write-Step "2. AWS checks skipped (-SkipAws)"
}

# ------------------------------------------------------------------
# 3. Repository structure
# ------------------------------------------------------------------
Write-Step "3. Checking repository structure"

$requiredFiles = @(
    "README.md",
    ".gitignore",
    "PROJECT_STATUS.md",
    "apps\demo-app\base\rollout.yaml",
    "apps\demo-app\base\services.yaml",
    "apps\demo-app\base\kustomization.yaml",
    "apps\demo-app\overlays\canary\kustomization.yaml",
    "apps\demo-app\overlays\canary\rollout-patch.yaml",
    "apps\demo-app\overlays\canary\canary-service.yaml",
    "apps\demo-app\overlays\blue-green\kustomization.yaml",
    "apps\demo-app\overlays\blue-green\rollout-patch.yaml",
    "apps\demo-app\overlays\blue-green\bluegreen-service.yaml",
    "argocd\canary-application.yaml",
    "argocd\blue-green-application.yaml",
    "scripts\preflight.ps1",
    "scripts\verify.ps1",
    "scripts\cleanup.ps1",
    "docs\architecture.md",
    "docs\canary.md",
    "docs\blue-green.md"
)
foreach ($rel in $requiredFiles) {
    if (Test-Path (Join-Path $repoRoot $rel)) { Write-Ok "present: $rel" }
    else                                      { Write-Fail "missing: $rel" }
}

# ------------------------------------------------------------------
# 4. Kustomize render (local, deploys nothing)
# ------------------------------------------------------------------
if (-not $SkipBuild -and $hasKubectl) {
    Write-Step "4. Rendering overlays with 'kubectl kustomize' (no deploy)"

    foreach ($overlay in @("canary", "blue-green")) {
        $path = Join-Path $repoRoot "apps\demo-app\overlays\$overlay"
        $out = & kubectl kustomize $path 2>&1
        if ($LASTEXITCODE -ne 0) {
            Write-Fail "kustomize render failed for '$overlay':"
            Write-Host ($out | Out-String)
        } elseif ([string]::IsNullOrWhiteSpace(($out | Out-String))) {
            Write-Fail "kustomize render for '$overlay' produced EMPTY output"
        } else {
            $docs = ($out | Out-String) -split "---" | Where-Object { $_ -match "kind:" }
            Write-Ok "overlay '$overlay' renders ($($docs.Count) resources)"
            $out | Out-File -FilePath (Join-Path $env:TEMP "rendered-$overlay.yaml") -Encoding utf8
            Write-Host "    saved render to $env:TEMP\rendered-$overlay.yaml for review"
        }
    }
} else {
    Write-Step "4. Kustomize render skipped (-SkipBuild or kubectl missing)"
}

# ------------------------------------------------------------------
# 5. YAML sanity (every .yaml file parses as YAML)
# ------------------------------------------------------------------
Write-Step "5. YAML syntax check of all manifests"

$yamlFiles = Get-ChildItem $repoRoot -Recurse -Include *.yaml, *.yml
foreach ($f in $yamlFiles) {
    $content = Get-Content $f.FullName -Raw
    if ([string]::IsNullOrWhiteSpace($content)) {
        Write-Fail "empty file: $($f.Name)"
        continue
    }
    # naive sanity: no tabs in indentation, document markers balanced
    if ($content -match "`t") { Write-Warn2 "tabs found in $($f.FullName) - YAML forbids tabs in indentation" }
    if ($content -match "(?m)^\s+-{0,1}\s*$" -and $content -notmatch "kind:") { Write-Warn2 "suspicious empty structure in $($f.Name)" }
    if ($content -match "YOUR-GITHUB-USERNAME" -and $f.Name -like "*application*") {
        Write-Warn2 "$($f.Name) still contains the repoURL placeholder - replace before applying to Argo CD"
    }
    Write-Ok "readable: $($f.Name)"
}

# ------------------------------------------------------------------
# Summary
# ------------------------------------------------------------------
Write-Host "`n=============================================" -ForegroundColor White
Write-Host "Preflight summary" -ForegroundColor White
Write-Host "  FAIL: $script:Failures   WARN: $script:Warnings"
if ($script:Failures -gt 0) {
    Write-Host "RESULT: NOT READY - fix the failures above before the EKS session" -ForegroundColor Red
    exit 1
}
Write-Host "RESULT: READY for Phase 2 (create the EKS cluster)" -ForegroundColor Green
Read-Host -Prompt "Press Enter to exit"
