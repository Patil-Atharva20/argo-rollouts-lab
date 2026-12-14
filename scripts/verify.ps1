<#
.SYNOPSIS
    In-cluster verification for the argo-rollouts-lab project.

.DESCRIPTION
    Run AFTER the cluster exists and the controllers are installed.
    Checks:
      1. Cluster connectivity and node health
      2. Argo CD + Argo Rollouts controllers (deployments, CRDs)
      3. demo namespace: Rollout, Services, Endpoints, pod distribution
      4. Live HTTP tests against stable / canary / preview services
      5. Argo CD Application health (if the argocd CLI is present)

    Safe to re-run at any point; it only READS from the cluster (the
    HTTP tests run a temporary curl pod that removes itself).

.PARAMETER Namespace
    Namespace the demo app lives in. Default: demo

.PARAMETER ClusterName
    Cluster name, used for eksctl context hints. Default: argo-rollouts-lab

.PARAMETER Region
    AWS region. Default: ap-south-1

.PARAMETER SkipHttpTests
    Skip the temporary curl-pod HTTP checks.

.EXAMPLE
    .\scripts\verify.ps1
    .\scripts\verify.ps1 -Namespace demo
#>
[CmdletBinding()]
param(
    [string]$Namespace = "demo",
    [string]$ClusterName = "argo-rollouts-lab",
    [string]$Region = "ap-south-1",
    [switch]$SkipHttpTests
)

$ErrorActionPreference = "Continue"
$script:Failures = 0
$script:Warnings = 0

function Write-Step   { param($m) Write-Host "`n==> $m" -ForegroundColor Cyan }
function Write-Ok     { param($m) Write-Host "    [OK]   $m" -ForegroundColor Green }
function Write-Warn2  { param($m) Write-Host "    [WARN] $m" -ForegroundColor Yellow; $script:Warnings++ }
function Write-Fail   { param($m) Write-Host "    [FAIL] $m" -ForegroundColor Red;   $script:Failures++ }

function Test-Kubectl {
    $out = & kubectl cluster-info 2>$null
    if ($LASTEXITCODE -ne 0) {
        Write-Fail "kubectl cannot reach a cluster. If the cluster exists run:"
        Write-Host "    eksctl utils write-kubeconfig --cluster $ClusterName --region $Region"
        Write-Host "  or: aws eks update-kubeconfig --name $ClusterName --region $Region"
        return $false
    }
    Write-Ok "kubectl connected to the cluster"
    return $true
}

Write-Host "argo-rollouts-lab cluster verification" -ForegroundColor White
Write-Host "namespace: $Namespace"

# ------------------------------------------------------------------
# 1. Connectivity + nodes
# ------------------------------------------------------------------
Write-Step "1. Cluster connectivity and nodes"
if (-not (Test-Kubectl)) {
    Write-Host "`nRESULT: cannot verify - no cluster access" -ForegroundColor Red
    exit 1
}

$nodes = & kubectl get nodes -o json 2>$null | ConvertFrom-Json
$readyNodes = @($nodes.items | Where-Object {
    ($_.status.conditions | Where-Object { $_.type -eq "Ready" -and $_.status -eq "True" }).Count -gt 0
}).Count
if ($readyNodes -ge 2) { Write-Ok "$readyNodes/$(@($nodes.items).Count) nodes Ready" }
elseif ($readyNodes -eq 1) { Write-Warn2 "only 1 node Ready" }
else { Write-Fail "no Ready nodes" }

# ------------------------------------------------------------------
# 2. Controllers: Argo CD + Argo Rollouts
# ------------------------------------------------------------------
Write-Step "2. Argo CD / Argo Rollouts controllers"

foreach ($ns in @("argocd", "argo-rollouts")) {
    $deploy = & kubectl get deployments -n $ns -o json 2>$null | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0) {
        Write-Fail "namespace '$ns' not found / not accessible - controller not installed?"
        continue
    }
    $total = @($deploy.items).Count
    $ready = @($deploy.items | Where-Object { $_.status.readyReplicas -ge $_.spec.replicas }).Count
    if ($total -gt 0 -and $ready -eq $total) { Write-Ok "'$ns': $ready/$total deployments ready" }
    elseif ($total -gt 0) { Write-Warn2 "'$ns': only $ready/$total deployments ready" }
    else { Write-Warn2 "'$ns' has no deployments" }
}

$crd = & kubectl get crd rollouts.argoproj.io -o name 2>$null
if ($LASTEXITCODE -eq 0) { Write-Ok "CRD rollouts.argoproj.io installed" }
else { Write-Fail "CRD rollouts.argoproj.io missing - Argo Rollouts not installed" }

# ------------------------------------------------------------------
# 3. Demo application resources
# ------------------------------------------------------------------
Write-Step "3. Demo application (namespace '$Namespace')"

$rollout = & kubectl get rollout demo-app -n $Namespace -o json 2>$null | ConvertFrom-Json
if ($LASTEXITCODE -ne 0) {
    Write-Fail "Rollout 'demo-app' not found in '$Namespace' - apply the manifests first"
} else {
    $replicas = $rollout.spec.replicas
    $available = $rollout.status.availableReplicas
    $strategy = if ($rollout.spec.strategy.canary) { "canary" } elseif ($rollout.spec.strategy.blueGreen) { "blueGreen" } else { "default" }
    Write-Ok "Rollout demo-app: strategy=$strategy, available=$available/$replicas"

    $paused = $rollout.status.pauseConditions
    if ($paused -and @($paused).Count -gt 0) {
        Write-Ok "rollout is PAUSED (@($paused).Count pause condition(s)) - promote or abort when ready"
    }

    # pod distribution across stable/canary revisions
    $pods = & kubectl get pods -n $Namespace -l app=demo-app -o json 2>$null | ConvertFrom-Json
    $byHash = $pods.items | Group-Object { $_.metadata.labels."rollouts-pod-template-hash" }
    foreach ($g in $byHash) {
        $v = ($g.Group | Select-Object -First 1).metadata.labels."app.kubernetes.io/version"
        if (-not $v) { $v = "unknown-version" }
        Write-Host "    revision $($g.Name): $($g.Count) pod(s), version label: $v"
    }
}

$svcs = & kubectl get svc -n $Namespace -o json 2>$null | ConvertFrom-Json
foreach ($svc in $svcs.items) {
    $name = $svc.metadata.name
    $eps = & kubectl get endpoints $name -n $Namespace -o jsonpath="{.subsets[*].addresses[*].ip}" 2>$null
    $epCount = 0
    if ($eps) { $epCount = ($eps -split '\s+').Count }
    if ($epCount -gt 0) { Write-Ok "svc/$name has $epCount endpoint(s)" }
    else { Write-Warn2 "svc/$name has NO endpoints (no matching pods?)" }
}

# ------------------------------------------------------------------
# 4. HTTP tests through the services (temporary curl pod)
# ------------------------------------------------------------------
if (-not $SkipHttpTests) {
    Write-Step "4. HTTP tests through the services"

    $candidates = @("demo-app-stable", "demo-app-canary", "demo-app-preview")
    foreach ($svc in $candidates) {
        $exists = & kubectl get svc $svc -n $Namespace -o name 2>$null
        if ($LASTEXITCODE -ne 0) {
            Write-Host "    (skipping $svc - not present in this strategy)" -ForegroundColor DarkGray
            continue
        }
        $id = "verify-curl-" + (Get-Random -Maximum 99999)
        Write-Host "    testing $svc ..."
        $resp = & kubectl run $id -n $Namespace --rm -i --restart=Never `
            --image=curlimages/curl:latest --command -- curl -s --max-time 5 `
            "http://$svc.$Namespace.svc.cluster.local" 2>$null
        if ($LASTEXITCODE -eq 0 -and $resp) {
            Write-Ok "$svc responded: '$($resp | Select-Object -First 1)'"
        } else {
            Write-Fail "$svc did not answer"
        }
    }
} else {
    Write-Step "4. HTTP tests skipped (-SkipHttpTests)"
}

# ------------------------------------------------------------------
# 5. Argo CD Applications (argocd CLI optional)
# ------------------------------------------------------------------
Write-Step "5. Argo CD Applications"
if (Get-Command argocd -ErrorAction SilentlyContinue) {
    $apps = & argocd app list -o json 2>$null | ConvertFrom-Json
    if ($apps) {
        foreach ($app in $apps) {
            Write-Ok "app '$($app.metadata.name)': status=$($app.status.status) health=$($app.status.health.status)"
        }
    } else {
        Write-Warn2 "argocd CLI returned no applications (or login needed: argocd login ...)"
    }
} else {
    $raw = & kubectl get applications.argoproj.io -n argocd -o json 2>$null | ConvertFrom-Json
    if ($raw -and @($raw.items).Count -gt 0) {
        foreach ($app in $raw.items) {
            $sync = $app.status.sync.status
            $health = $app.status.health.status
            if ($sync -eq "Synced" -and $health -eq "Healthy") { Write-Ok "app '$($app.metadata.name)': Synced/Healthy" }
            else { Write-Warn2 "app '$($app.metadata.name)': sync=$sync health=$health" }
        }
    } else {
        Write-Warn2 "no Argo CD Applications found (argocd CLI also missing) - skip is fine before Phase 5"
    }
}

# ------------------------------------------------------------------
# Summary
# ------------------------------------------------------------------
Write-Host "`n=============================================" -ForegroundColor White
Write-Host "Verification summary   FAIL: $script:Failures   WARN: $script:Warnings"
if ($script:Failures -gt 0) {
    Write-Host "RESULT: PROBLEMS FOUND - see [FAIL] items above" -ForegroundColor Red
    exit 1
}
Write-Host "RESULT: CLUSTER LOOKS HEALTHY" -ForegroundColor Green
exit 0
