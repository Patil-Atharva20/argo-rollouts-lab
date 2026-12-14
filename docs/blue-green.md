# Blue/Green runbook (Phase 4)

Step-by-step instructions for the Blue/Green strategy.
Prerequisites: cluster running, Argo Rollouts installed, `kubectl`
connected.

**Do this AFTER the canary phase.** Both overlays create a Rollout
named `demo-app`. Remove the canary version first (or use a separate
namespace):

```powershell
kubectl delete rollout demo-app -n demo --ignore-not-found
kubectl delete svc demo-app-canary -n demo --ignore-not-found
```

The configuration used here is `apps/demo-app/overlays/blue-green/`:

- `activeService: demo-app-stable` (same Service as canary's stable)
- `previewService: demo-app-preview` (added by this overlay)
- `autoPromotionEnabled: false` -> cutover is MANUAL
- `previewReplicaCount: 2` -> only 2 preview pods until promotion
- `scaleDownDelaySeconds: 30` -> old pods linger 30s after switch

## A. Deploy v1 (active + preview)

```powershell
kubectl create namespace demo
kubectl apply -k apps\demo-app\overlays\blue-green -n demo
```

On the first rollout there is no old version to keep, so it goes
straight to Healthy. Check the services:

```powershell
kubectl run b1 --rm -i --image=curlimages/curl:latest -- curl -s http://demo-app-stable.demo.svc.cluster.local
kubectl run b2 --rm -i --image=curlimages/curl:latest -- curl -s http://demo-app-preview.demo.svc.cluster.local
```

Both print `Hello from v1` (the preview service has nothing new to show
yet, so it also points at the only ReplicaSet).

## B. Deploy v2 and test through PREVIEW

Edit `apps/demo-app/base/rollout.yaml` -> `-text=Hello from v2`, then:

```powershell
kubectl apply -k apps\demo-app\overlays\blue-green -n demo
kubectl argo rollouts get rollout demo-app -n demo --watch
```

What you should see:

1. A new ReplicaSet scales to 2 pods (`previewReplicaCount`).
2. The rollout PAUSES indefinitely (`autoPromotionEnabled: false`).
   Status shows `Progressing (paused)`.

Now the key blue/green moment — **stable keeps serving v1 while v2 is
fully testable**:

```powershell
kubectl run p1 --rm -i --image=curlimages/curl:latest -- curl -s http://demo-app-preview.demo.svc.cluster.local
# expected: Hello from v2   <- NEW version, only via preview

kubectl run p2 --rm -i --image=curlimages/curl:latest -- curl -s http://demo-app-stable.demo.svc.cluster.local
# expected: Hello from v1   <- production users still see the OLD version
```

Run `p2` several times — every request answers v1. Nothing about user
traffic has changed. This is the core blue/green guarantee.

## C. Manual promotion (service switch)

When the preview is acceptable:

```powershell
kubectl argo rollouts promote demo-app -n demo
```

What happens, in order:

1. `demo-app-stable` selector flips to the v2 ReplicaSet — **the
   switch itself is instant** (a Service selector change).
2. v2 scales to the full 5 replicas.
3. After `scaleDownDelaySeconds: 30`, the v1 ReplicaSet scales to 0.

Verify immediately and after ~30s:

```powershell
kubectl run s1 --rm -i --image=curlimages/curl:latest -- curl -s http://demo-app-stable.demo.svc.cluster.local
# now: Hello from v2

kubectl get pods -n demo -l app=demo-app
# right after promote: v2 pods + 5 old v1 pods (scale-down delay)
# 30s later:           v2 pods only
kubectl argo rollouts status demo-app -n demo    # Success
```

## D. Rollback story (compare with canary)

Blue/green rollback is deliberately blunt: you either promote (switch)
or you abort (delete the preview). There is no partial traffic.

Trigger v3, then abort during the pause:

```powershell
# after editing text to v3 and applying...
kubectl argo rollouts abort demo-app -n demo
```

- The preview ReplicaSet is scaled down; `demo-app-stable` never moved.
- Users were never exposed to v3 — that is the blue/green trade-off:
  **instant, all-or-nothing switching, no partial blast radius, but no
  gradual traffic shift either.**
- As with canary, spec/status disagreement shows `Degraded`; recover by
  reverting the Git change and re-applying (instant, no new rollout) or
  `restart` to roll v3 again.

## E. Evidence checklist (Phase 6)

- [ ] `get rollout` showing `Progressing (paused)` after v2 apply
- [ ] preview answering v2 while stable answers v1 (both outputs)
- [ ] `promote` output and the instant cutover (stable -> v2)
- [ ] pod listing right after promote (5 old pods, scale-down delay)
- [ ] pod listing 30s later (old ReplicaSet scaled to 0)
- [ ] `abort` during a pause and the unchanged stable traffic

## F. Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `previewService not found` at apply time | overlay Service file missing | check `bluegreen-service.yaml` rendered by `kubectl kustomize` |
| Promote does nothing | rollout was never paused | with `autoPromotionEnabled: false` it pauses after the new RS is ready; check `status.conditions` |
| Old pods never scale down | `scaleDownDelaySeconds` not elapsed, or abort+promote raced | wait 30s+; check `status.blueGreen` in `kubectl get rollout -o yaml` |
| Preview answers v1 during pause | new RS not ready yet | wait for the pause condition; check preview pod readiness |
| Apply says "unchanged" but pods are v1 | forgot the `-text` edit | the version IS the arg; edit base/rollout.yaml |
