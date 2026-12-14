# PROJECT_STATUS.md

> Live tracker for the argo-rollouts-lab plan.
> Update this file at the END of every session — it is the only memory
> that survives between sessions (the cluster does not).

## Current stage

Phase 1 — Offline preparation (IN PROGRESS)

## Completed and verified tasks

- [x] Repository structure created
- [x] Demo application manifests (base: rollout + stable service)
- [x] Canary overlay with weights + pauses (20/40/60/80)
- [x] Blue/Green overlay with preview service + manual promotion
- [x] Argo CD Application manifests (canary + blue-green)
- [x] PowerShell scripts: preflight.ps1, verify.ps1, cleanup.ps1
- [x] Docs: architecture.md, canary.md, blue-green.md
- [x] Local kustomize render of both overlays validated
- [ ] Git repository pushed to GitHub (replace YOUR-GITHUB-USERNAME in argocd/*.yaml)

## Current cluster state

- Cluster `argo-rollouts-lab` (ap-south-1): NOT CREATED
- Argo CD: not installed
- Argo Rollouts: not installed
- demo namespace: does not exist

## Pending tasks

1. Push this repository to GitHub (`git init`, commit, push) and replace
   `YOUR-GITHUB-USERNAME` in `argocd/canary-application.yaml` and
   `argocd/blue-green-application.yaml`.
2. Run `scripts\preflight.ps1` on the Windows machine (tools + AWS checks).
3. Phase 2 session: `eksctl create cluster --name argo-rollouts-lab --region ap-south-1 --node-type t3.medium --nodes 2 --nodes-min 2 --nodes-max 2 --vpc-nat-mode Disable`
4. Install Argo CD + Argo Rollouts + rollouts CLI plugin; apply manifests.
5. Phases 3-5: canary, blue/green, GitOps integration (see docs/).
6. Phase 6: evidence, README final pass, `scripts\cleanup.ps1` (full teardown).

## Known issues

- None yet. (Record failures here with the exact error text.)

## Exact next action

Push the repository to GitHub, run `scripts\preflight.ps1`, then start
the Phase 2 session with the `eksctl create cluster` command above.

## Cleanup status

- No cluster created yet, nothing to clean up.
