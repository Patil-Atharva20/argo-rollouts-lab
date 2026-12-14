# argo-rollouts-lab
Hands-on DevOps lab for Argo Rollouts: Canary &amp; Blue/Green progressive delivery on AWS EKS

Learning repository for progressive delivery on EKS with **Argo Rollouts**
and **Argo CD**. Built to be prepared completely offline (Phase 1) so the
paid EKS time is spent *doing rollouts*, not writing YAML.

## What is inside

```
apps/demo-app/base/         strategy-neutral Rollout (5x hashicorp/http-echo) + stable Service
apps/demo-app/overlays/
  canary/                   canary steps: 20% -> pause -> 40% -> pause -> 60% -> pause -> 80% -> pause
  blue-green/               preview/active services, MANUAL promotion
argocd/                     Argo CD Applications (ready to apply in Phase 5)
scripts/preflight.ps1       offline checks: tools, AWS, repo structure, kustomize renders
scripts/verify.ps1          in-cluster checks: nodes, controllers, rollouts, HTTP through services
scripts/cleanup.ps1         session-end discipline: teardown + NAT/stack verification + status update
docs/architecture.md        how everything fits together and why
docs/canary.md              Phase 3 runbook: weights, pauses, promote, abort, recovery
docs/blue-green.md          Phase 4 runbook: preview, promote, service switch, abort
PROJECT_STATUS.md           live state tracker - update at the end of EVERY session
```

## The demo application

`hashicorp/http-echo` prints whatever `-text=` says:

- v1: `-text=Hello from v1`
- v2: `-text=Hello from v2` (one-line edit in `apps/demo-app/base/rollout.yaml`)

No Docker builds in this lab — version switching is an argument change,
so the focus stays on progressive delivery.

## Quick start (offline, no AWS)

```powershell
# validate every manifest renders (no deploy, no cluster needed)
kubectl kustomize apps\demo-app\overlays\canary
kubectl kustomize apps\demo-app\overlays\blue-green

# or the full check suite
.\scripts\preflight.ps1 -SkipAws
```

## Session flow

| Phase | Where | What | Entry point |
| --- | --- | --- | --- |
| 1 | Offline | repo + manifests + scripts (this commit) | `preflight.ps1 -SkipAws` |
| 2 | EKS | create cluster, install Argo CD + Rollouts, deploy | `eksctl create cluster --name argo-rollouts-lab --region ap-south-1 --node-type t3.medium --nodes 2 --nodes-min 2 --nodes-max 2 --vpc-nat-mode Disable` |
| 3 | EKS | canary: weights, pauses, promote, abort | `docs/canary.md` |
| 4 | EKS | blue/green: preview, promote, switch | `docs/blue-green.md` |
| 5 | EKS | Argo CD Applications, Git-driven updates, rollback | `argocd/*.yaml` |
| 6 | Offline | evidence, cleanup, verify no cost leaks | `cleanup.ps1` |

Cluster cost while running: control plane + 2x t3.medium + NAT ≈
**$0.18–0.20/h**. End every session with `cleanup.ps1` (full teardown)
or `cleanup.ps1 -KeepCluster` + a PROJECT_STATUS.md update.

## Before using argocd/*.yaml

Replace `YOUR-GITHUB-USERNAME` with your GitHub account (2 files), push
this repo to GitHub, then:

```powershell
kubectl apply -f argocd\canary-application.yaml    # Phase 5 (canary first)
```

## Prerequisites (installed before Phase 2)

- AWS CLI v2 (configured credentials)
- eksctl (>= 0.170), kubectl (>= 1.28), git
- helm (controllers are installed with helm)
- kubectl-argo-rollouts plugin (promote/abort UX)
- PowerShell 5.1+ (scripts are written for Windows)

## Status

See [PROJECT_STATUS.md](PROJECT_STATUS.md) for the current stage,
next action and cleanup state.
