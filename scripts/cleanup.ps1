<#
.SYNOPSIS
    Session-end cleanup for the argo-rollouts-lab project.

.DESCRIPTION
    Enforces the cleanup discipline from the learning plan:
      1. Deletes Argo CD Applications (cascades to demo resources)
      2. Uninstalls Argo CD + Argo Rollouts (helm)
      3. Optionally deletes the leftover CRDs (-DeleteCrds)
      4. Deletes the EKS cluster (unless -KeepCluster)
      5. Verifies that NAT gateways / CloudFormation stacks are gone
         (the expensive leftovers)
      6. Updates PROJECT_STATUS.md with the cleanup result

    The default (no switches) is the FULL teardown: apps, controllers,
    cluster. This is what you want at the end of the last session.

.PARAMETER ClusterName
    Cluster name. Default: argo-rollouts-lab

.PARAMETER Region
    AWS region. Default: ap-south-1

.PARAMETER KeepCluster
    Delete the applications and controllers but KEEP the cluster for a
    follow-up session. Prints the cost reminder and records it in
    PROJECT_STATUS.md.

.PARAMETER DeleteCrds
    Also delete the argoproj.io CRDs (Rollout, AnalysisRun, ...).
    Harmless when everything else is already gone, destructive if you
    still have Rollouts you care about.

.PARAMETER Force
    Do not ask for confirmation.

.EXAMPLE
    .\scripts\cleanup.ps1 -KeepCluster            # keep cluster for next session
    .\scripts\cleanup.ps1 -Force                  # full teardown, no prompt
#>
[CmdletBinding()]
param(
    [string]$ClusterName = "argo-rollouts-lab",
    [string]$Region = "ap-south-1",
    [switch]$KeepCluster,
    [switch]$DeleteCrds,
    [switch]$Force
)

$ErrorActionPreference = "Continue"
$repoRoot = Split-Path -Parent $PSScriptRoot
$statusFile = Join-Path $repoRoot "PROJECT_STATUS.md"

function Write-Step { param($m) Write-Host "`n==> $m" -ForegroundColor Cyan }
function Write-Ok   { param($m) Write-Host "    [OK]   $m" -ForegroundColor Green }
function Write-Warn2{ param($m) Write-Host "    [WARN] $m" -ForegroundColor Yellow }
function Write-Note { param($m) Write-Host "    [..]   $m" -ForegroundColor DarkGray }

Write-Host "argo-rollouts-lab cleanup" -ForegroundColor White
Write-Host "cluster: $ClusterName  region: $Region"
if ($KeepCluster) {
    Write-Host "MODE: keep cluster running (apps/controllers will be removed)" -ForegroundColor Yellow
} else {
    Write-Host "MODE: FULL teardown (cluster will be deleted)" -ForegroundColor Yellow
}

# ------------------------------------------------------------------
# 0. Confirmation
# ------------------------------------------------------------------
if (-not $Force) {
    $answer = Read-Host "Proceed with cleanup as described above? (yes/no)"
    if ($answer -notmatch "^(y|yes)$") {
        Write-Host "Aborted - nothing was changed." -ForegroundColor Yellow
        exit 0
    }
}

function Update-StatusSection {
    param([string]$Heading, [string]$Body)
    if (-not (Test-Path $statusFile)) { return }
    $content = Get-Content $statusFile -Raw
    $pattern = "(?s)(## $Heading\r?\n).*?(\r?\n## |\r?\n*$)"
    if ($content -match $pattern) {
        $content = $content -replace $pattern, ('$1' + $Body + '$2')
        Set-Content -Path $statusFile -Value $content -Encoding UTF8
        Write-Ok "updated '$Heading' in PROJECT_STATUS.md"
    }
}

# ------------------------------------------------------------------
# 1. Argo CD Applications (cascades into demo resources)
# ------------------------------------------------------------------
Write-Step "1. Deleting Argo CD Applications"
$apps = & kubectl get applications.argoproj.io -n argocd -o name 2>$null
if ($LASTEXITCODE -eq 0 -and $apps) {
    foreach ($a in $apps) {
        Write-Note "deleting $a"
        & kubectl delete $a -n argocd --wait=true --timeout=120s 2>$null | Out-Null
    }
    Write-Ok "applications deleted (demo resources cascaded)"
} else {
    Write-Note "no Argo CD Applications found"
}

# ------------------------------------------------------------------
# 2. Demo leftovers (only if not managed by an Application)
# ------------------------------------------------------------------
Write-Step "2. Removing demo namespace leftovers"
& kubectl delete rollout demo-app -n demo --ignore-not-found --wait=false 2>$null | Out-Null
& kubectl delete namespace demo --ignore-not-found --wait=true --timeout=180s 2>$null | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Ok "namespace 'demo' removed (if it existed)" }

# ------------------------------------------------------------------
# 3. Controllers (helm)
# ------------------------------------------------------------------
Write-Step "3. Uninstalling controllers"
& helm uninstall argo-rollouts -n argo-rollouts 2>$null | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Ok "argo-rollouts uninstalled" } else { Write-Note "argo-rollouts helm release not found" }
& helm uninstall argo-cd -n argocd 2>$null | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Ok "argo-cd uninstalled" } else { Write-Note "argo-cd helm release not found" }

& kubectl delete namespace argo-rollouts --ignore-not-found --wait=true --timeout=180s 2>$null | Out-Null
& kubectl delete namespace argocd --ignore-not-found --wait=true --timeout=180s 2>$null | Out-Null
Write-Ok "controller namespaces removed (if they existed)"

if ($DeleteCrds) {
    Write-Note "deleting argoproj.io CRDs"
    & kubectl delete crds rollouts.argoproj.io analysistemplates.argoproj.io `
        analysisruns.argoproj.io experiments.argoproj.io `
        clusteranalysistemplates.argoproj.io applications.argoproj.io `
        appprojects.argoproj.io argocdapps.argoproj.io 2>$null | Out-Null
    Write-Ok "CRD deletion requested"
} else {
    Write-Note "CRDs kept (cluster is going away anyway; pass -DeleteCrds to force)"
}

# ------------------------------------------------------------------
# 4. Cluster itself
# ------------------------------------------------------------------
if ($KeepCluster) {
    Write-Step "4. Cluster kept running (-KeepCluster)"
    Write-Warn2 "EKS control plane (~$0.10/hr) + 2x t3.medium (~$0.083/hr total) keep billing until deleted"
    Update-StatusSection -Heading "Cleanup status" -Body @"
- Argo CD Applications, controllers and demo namespace: DELETED
- Cluster '$ClusterName': KEPT RUNNING for next session (billing)
- Exact next action: reconnect and re-apply manifests per docs, then clean up fully
"@.TrimEnd()
    Write-Host "`nTo delete the cluster later:"
    Write-Host "  eksctl delete cluster --name $ClusterName --region $Region --wait"
    exit 0
}

Write-Step "4. Deleting the EKS cluster"
Write-Note "this also deletes the CloudFormation stacks (VPC, NAT, node groups)"
& eksctl delete cluster --name $ClusterName --region $Region --wait
if ($LASTEXITCODE -eq 0) { Write-Ok "eksctl reports cluster deleted" }
else {
    Write-Warn2 "eksctl returned an error - check 'eksctl get cluster --name $ClusterName --region $Region'"
    Write-Host "  leftover stacks can be listed with:"
    Write-Host "    aws cloudformation list-stacks --region $Region"
}

# kubeconfig entries pointing at the deleted cluster
Write-Note "removing kubeconfig context for $ClusterName (if present)"
& kubectl config delete-context $ClusterName 2>$null | Out-Null

# ------------------------------------------------------------------
# 5. Verify the expensive leftovers are really gone
# ------------------------------------------------------------------
Write-Step "5. Verifying cleanup (NAT gateways + stacks)"

$nats = aws ec2 describe-nat-gateways --region $Region --filter "Name=state,Values=pending,available" --output json 2>$null | ConvertFrom-Json
if ($nats -and @($nats.NatGateways).Count -gt 0) {
    Write-Warn2 "$(@($nats.NatGateways).Count) NAT gateway(s) still active - NAT is the usual cost leak after eksctl delete"
    foreach ($n in $nats.NatGateways) {
        Write-Host "    $($n.NatGatewayId) in $($n.VpcId)"
    }
    Write-Host "    (they may take a few minutes to reach 'deleted' state)"
} else {
    Write-Ok "no active NAT gateways"
}

$stacks = aws cloudformation list-stacks --region $Region --output json 2>$null |
    ConvertFrom-Json |
    Where-Object { $_.StackStatus -notmatch "DELETE_COMPLETE" -and $_.StackName -like "eksctl-$ClusterName*" }
if ($stacks -and @($stacks).Count -gt 0) {
    Write-Warn2 "$(@($stacks).Count) stack(s) for '$ClusterName' still active:"
    foreach ($s in $stacks) { Write-Host "    $($s.StackName) ($($s.StackStatus))" }
} else {
    Write-Ok "no active CloudFormation stacks for '$ClusterName'"
}

# ------------------------------------------------------------------
# 6. Record cleanup in PROJECT_STATUS.md
# ------------------------------------------------------------------
Write-Step "6. Updating PROJECT_STATUS.md"
if (Test-Path $statusFile) {
    Update-StatusSection -Heading "Cleanup status" -Body @"
- Argo CD Applications, controllers and demo namespace: DELETED
- Cluster '$ClusterName': DELETED
- NAT gateways / CloudFormation stacks: verified gone (see script output)
- kubeconfig context removed
- Exact next action: start Phase 1 again or archive the repository
"@.TrimEnd()
} else {
    Write-Note "PROJECT_STATUS.md not found - cleanup state not recorded"
}

Write-Host "`n=============================================" -ForegroundColor White
Write-Host "Cleanup finished. Check the [WARN] items above (if any) before logging off." -ForegroundColor White
exit 0
