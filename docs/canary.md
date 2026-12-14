# Canary runbook (Phase 3)

Step-by-step instructions for replica-based Canary with Argo Rollouts.
Prerequisites: cluster running, Argo CD + Argo Rollouts installed
(Phase 2 of the plan), `kubectl` connected to the cluster.

The configuration used here is `apps/demo-app/overlays/canary/`:

- 5 replicas, `maxSurge: 1`, `maxUnavailable: 0`
- Steps: `20% -> pause 1m -> 40% -> pause 1m -> 60% -> pause 1m -> 80% -> pause 30s`

## A. Deploy v1

```powershell
kubectl create namespace demo
kubectl apply -k apps\demo-app\overlays\canary -n demo
```

Watch it become available (no steps run on the FIRST rollout — there is
no stable version yet, so it goes straight to 5/5):

```powershell
kubectl argo rollouts get rollout demo-app -n demo --watch
```

Verify both services answer v1:

```powershell
kubectl run t1 --rm -i --image=curlimages/curl:latest -- curl -s http://demo-app-stable.demo.svc.cluster.local
kubectl run t2 --rm -i --image=curlimages/curl:latest -- curl -s http://demo-app-canary.demo.svc.cluster.local
```

Expected: both print `Hello from v1`.

## B. Trigger v2 (canary rollout)

Change the version — a one-line edit in `apps/demo-app/base/rollout.yaml`:

```yaml
- "-text=Hello from v2"
```

Then re-apply (or `git push` if Argo CD is already wired, Phase 5):

```powershell
kubectl apply -k apps\demo-app\overlays\canary -n demo
```

A new ReplicaSet starts. Watch it:

```powershell
kubectl argo rollouts get rollout demo-app -n demo --watch
```

What you should see, in order:

1. 1 new pod (20%) comes up next to 5 old pods; rollout pauses (~1m per pause step).
2. `promote` -> 2 pods (40%), pause.
3. `promote` -> 3 pods (60%), pause.
4. `promote` -> 4 pods (80%), short pause.
5. `promote` -> old ReplicaSet scales to 0. 5/5 available. Status: Healthy.

During the FIRST pause, check traffic split:

```powershell
kubectl run c1 --rm -i --image=curlimages/curl:latest -- curl -s http://demo-app-canary.demo.svc.cluster.local
# expected: Hello from v2 (canary service points at the new ReplicaSet)
kubectl run c2 --rm -i --image=curlimages/curl:latest -- curl -s http://demo-app-stable.demo.svc.cluster.local
# expected: Hello from v1 (stable service still on the old ReplicaSet)
```

Confirm the pod math with `kubectl get pods -n demo -l app=demo-app`:
after 40% you should count 2 v2 pods + 5 v1 pods (weights round to pods
with 5 replicas: 20% = 1, 40% = 2, 60% = 3, 80% = 4).

## C. Promote through all pauses

At every pause:

```powershell
kubectl argo rollouts promote demo-app -n demo
```

Or let pauses expire by themselves (durations above) and just watch.
Finish with:

```powershell
kubectl argo rollouts status demo-app -n demo      # expect: Success
kubectl get rollout demo-app -n demo               # availableReplicas: 5
```

Both services now answer `Hello from v2`.

## D. Abort and recovery

Trigger v3 (change the text to `Hello from v3`, re-apply), wait for the
first pause, then:

```powershell
kubectl argo rollouts abort demo-app -n demo
```

What happens:

- The new (v3) ReplicaSet scales to 0.
- `demo-app-canary` is switched back to the stable ReplicaSet.
- Traffic keeps flowing through `demo-app-stable` the whole time.

But note the status: after an abort the Rollout shows `Degraded`
because spec (v3) and status (v1/v2 promoted) disagree. Recovery is one
of two actions:

```powershell
# Option 1: keep v3 as the desired state and re-run the canary from scratch
kubectl argo rollouts restart demo-app -n demo

# Option 2: revert the text edit in Git (back to v2) and re-apply
kubectl apply -k apps\demo-app\overlays\canary -n demo
```

After reverting to v2, the rollout completes instantly: the desired
spec matches the already-promoted ReplicaSet, so nothing new is rolled.

## E. Evidence checklist (Phase 6)

Capture each of these (screenshots or command output into `docs/`):

- [ ] `kubectl argo rollouts get rollout` showing the 20% pause
- [ ] pod listing during a pause proving 1 v2 + 5 v1 pods
- [ ] canary service answering v2 while stable answers v1
- [ ] `promote` at 80% and final `Success` status
- [ ] `abort` output + post-abort pod listing (v3 pods gone)
- [ ] `verify.ps1` output after a successful promotion

## F. Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| Rollout stuck `Progressing` at 0% | new pods not passing readiness | `kubectl describe pod` — probe path `/`, port 8080 |
| `error: unable to find canaryService` | Service name mismatch with patch | the overlay adds `canary-service.yaml`; check `kubectl get svc -n demo` |
| Weights seem to round oddly | 5 replicas can only be split into whole pods | expected: 20% = 1 pod, not 0.8 |
| Pause never fires | steps patch did not merge | re-run `kubectl kustomize apps\demo-app\overlays\canary` locally and inspect `steps:` |
| `promote` says nothing to promote | rollout not paused (already Healthy) | normal — trigger a new version first |
