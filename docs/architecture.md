# Architecture

## Goal

One repository that supports the whole learning plan:

1. **Offline (Phase 1)** — everything in this repo is written and validated locally; nothing touches AWS.
2. **EKS session (Phase 2)** — create the cluster with `eksctl`, install Argo CD + Argo Rollouts, apply the manifests, verify.
3. **Canary (Phase 3)** — replica-based canary with weights + pauses, promotion, abort, recovery.
4. **Blue/Green (Phase 4)** — preview vs active services, manual promotion, service switching.
5. **GitOps (Phase 5)** — Argo CD Applications in `argocd/`, Git-driven updates, rollback.
6. **Evidence + cleanup (Phase 6)** — capture outputs, finish docs, delete EKS, verify no cost leaks.

## Big picture

```
                 GitHub repo (argo-rollouts-lab)
                        |
                        | Argo CD watches main branch
                        v
+------------------- EKS cluster (ap-south-1, 2x t3.medium) -------------------+
|                                                                              |
|  argocd ns: Argo CD                argo-rollouts ns: Argo Rollouts CRD       |
|                                                                              |
|  demo ns:                                                                    |
|    Rollout demo-app (5 replicas)                                             |
|       |                                                                      |
|       +-- stable ReplicaSet (v1)  <-- demo-app-stable  svc  (canary: stable) |
|       |                                                  (bluegreen: active) |
|       +-- canary/preview ReplicaSet (v2)                                     |
|             demo-app-canary   svc (canary strategy only)                     |
|             demo-app-preview  svc (bluegreen strategy only)                  |
+------------------------------------------------------------------------------+
```

## Components

| Component | What it is | Why it is in the lab |
| --- | --- | --- |
| EKS cluster | Managed Kubernetes on AWS, 2x `t3.medium`, created by `eksctl` | Cheap, realistic, deleted at the end |
| Argo Rollouts | CRD + controller replacing `Deployment` with `Rollout` | The thing being learned |
| Argo CD | GitOps controller | Drives updates from Git in Phase 5 |
| demo app | `hashicorp/http-echo:0.2.3` | Returns "Hello from v1"/"v2"; version = a container **argument**, so switching versions never needs a Docker build |
| Kustomize | Overlay engine bundled into `kubectl` | Same base, two strategies, rendered locally |

## Repository layout

```
argo-rollouts-lab/
├── apps/demo-app/
│   ├── base/                     # strategy-neutral Rollout + stable Service
│   │   ├── rollout.yaml          # 5 replicas of http-echo; NO spec.strategy here
│   │   ├── services.yaml         # demo-app-stable (used by BOTH overlays)
│   │   └── kustomization.yaml    # namespace: demo
│   └── overlays/
│       ├── canary/               # adds demo-app-canary svc + canary steps patch
│       └── blue-green/           # adds demo-app-preview svc + bluegreen patch
├── argocd/                       # Applications ready to apply in Phase 5
├── scripts/                      # preflight.ps1 / verify.ps1 / cleanup.ps1
├── docs/                         # this documentation
├── PROJECT_STATUS.md             # live state tracker (keep it current!)
└── README.md
```

Key design decisions:

- **Base has no `spec.strategy`.** Each overlay patches the strategy in, so the same 5-replica app is rendered as canary or blue/green with zero duplication.
- **One stable service, different roles.** `demo-app-stable` is `stableService` in the canary overlay and `activeService` in the blue/green overlay. It always points at the last fully promoted version — that is the endpoint that must never break.
- **Canary overlay adds `demo-app-canary`** (points at the new ReplicaSet while paused). **Blue/green overlay adds `demo-app-preview`**. Each overlay ships exactly one extra Service file.
- **Version = argument.** `http-echo` prints whatever `-text=` says. v1 → v2 is a one-line change in `apps/demo-app/base/rollout.yaml`, so you spend the paid cluster time watching rollouts, not building images.

## Traffic routing

### Canary (replica-based)

No ingress controller is involved. With `replicas: 5`, weights map to pods:
`20% = 1 pod`, `40% = 2`, `60% = 3`, `80% = 4`. `maxSurge: 1` + `maxUnavailable: 0` mean capacity never drops below 5.

Steps encoded in `overlays/canary/rollout-patch.yaml`:

```
20% -> pause 1m -> 40% -> pause 1m -> 60% -> pause 1m -> 80% -> pause 30s -> 100%
```

At each pause you compare `demo-app-stable` (old) vs `demo-app-canary` (new), then `kubectl argo rollouts promote` or `abort`.

### Blue/Green

The new ReplicaSet scales to full size (`previewReplicaCount: 2` limits the preview pods), `demo-app-preview` serves it, `demo-app-stable` keeps serving old traffic. `autoPromotionEnabled: false` makes the switch manual. On `promote`, Rollouts flips `demo-app-stable` to the new ReplicaSet — a single Service selector change, instantly.

## Cost and discipline

- The cluster costs roughly **$0.10/h control plane + ~$0.083/h for two t3.medium nodes ≈ $0.18–0.20/h** (price varies by region; verify on the AWS pricing page). The NAT gateway created by eksctl is often the bigger leak after a sloppy delete — `scripts/cleanup.ps1` verifies NAT gateways and CloudFormation stacks are really gone.
- Rule from the plan: at the end of **every** session either `eksctl delete cluster` or run `cleanup.ps1 -KeepCluster` and record the decision in `PROJECT_STATUS.md`.
- All YAML is validated offline (`kubectl kustomize`) before it ever reaches the cluster — Phase 2 of the plan is "shorten the AWS session", not "debug YAML on paid time".
