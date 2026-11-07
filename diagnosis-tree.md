# Diagnosis tree: "web cannot reach db"
Student 136651254 | namespace `clinic-136651254` | cluster `clinic-136651254`

Rule: before every command, say what I expect to see if my current hypothesis is right; after it, say whether the output confirms or eliminates that branch.

---

## Step 0 - Confirm the symptom (one command, never skip)
```bash
curl -m 5 localhost:30080
kubectl -n clinic-136651254 logs deploy/web-136651254 --tail=5
```
- Healthy: curl prints `Student ID: 136651254` and seeded rows - no fault.
- Fault: curl fails (`Connection reset by peer` / timeout) because both web pods went unready and `web-svc-136651254` has no endpoints.
- The web log already hints at the branch:
  - `DNS RESOLUTION FAILED ... Name or service not known` -> name problem -> **Branch A**
  - `DB CONNECTION FAILED ... (resolved <ClusterIP>) ... (111)` -> name works, nothing answers -> **Branch B**

---

## Step 1 - Does the db Service name resolve?
```bash
kubectl -n clinic-136651254 exec debug-136651254 -- nslookup db-svc-136651254
```
- `** server can't find db-svc-136651254: NXDOMAIN` (or SERVFAIL / timeout) -> **Branch A**
- Returns `Name: db-svc-136651254.clinic-136651254.svc.cluster.local` + an address -> **Branch B**

Key fact: a Service with zero Endpoints still resolves to its ClusterIP. Empty Endpoints never causes NXDOMAIN.

---

## Branch A - Name does NOT resolve

### A1. Is the Service there under its proper name?
```bash
kubectl -n clinic-136651254 get svc
kubectl -n clinic-136651254 exec debug-136651254 -- nslookup kubernetes.default
```
- `db-svc-136651254` is missing from the list (an unknown name such as `db-zx91` may be there instead) **and** `kubernetes.default` resolves
- Meaning: CoreDNS works; my Service is gone or renamed
- **Layer: Service (name)**
- Repair (runbook 5a): `kubectl apply -f manifests/db-service.yaml`, then delete the impostor Service

### A2. Service exists, but CoreDNS is not answering
Reached when `db-svc-136651254` IS listed but still does not resolve, or when `nslookup kubernetes.default` also fails.
```bash
kubectl -n kube-system get pods -l k8s-app=kube-dns
kubectl -n kube-system logs -l k8s-app=kube-dns --tail=30
kubectl -n kube-system get configmap coredns -o yaml
```
- Signs: `kubernetes.default` also fails; CoreDNS pods `CrashLoopBackOff` / not Ready; logs show `plugin/...` or Corefile parse errors; Corefile differs from `manifests/coredns-known-good.yaml`
- Watch out: a valid-but-wrong edit (e.g. zone `cluster.locl`) leaves CoreDNS pods `1/1 Running` and logs only show `Reloading complete` - so always compare the Corefile: `kubectl -n kube-system get configmap coredns -o yaml | grep kubernetes` must show `kubernetes cluster.local in-addr.arpa ip6.arpa`
- What to compare in the Corefile:
  - `kubernetes cluster.local in-addr.arpa ip6.arpa` changed -> all Service names fail (NXDOMAIN/SERVFAIL)
  - `forward . /etc/resolv.conf` changed -> only EXTERNAL names fail; `db-svc-136651254` may still resolve
  - syntax error -> `reload` rejects it and keeps the old config until CoreDNS restarts, then pods crash-loop
- **Layer: CoreDNS**
- Repair (runbook 5f):
  `kubectl -n kube-system apply -f manifests/coredns-known-good.yaml`
  `kubectl -n kube-system rollout restart deployment coredns`
  `kubectl -n kube-system rollout status deployment coredns`

---

## Branch B - Name resolves, but connection fails

### B1. Does the Service have Endpoints?
```bash
kubectl get svc,endpoints db-svc-136651254 -n clinic-136651254 -o wide
```
- `ENDPOINTS <none>` -> **B2**
- `ENDPOINTS <pod-ip>:3306` -> **B3**

### B2. Endpoints are empty - which cause?
The single command that tells the causes apart:
```bash
kubectl get pods -n clinic-136651254 --show-labels
kubectl describe svc db-svc-136651254 -n clinic-136651254 | grep -i selector
```

**B2a. A db pod is Running 1/1, but its labels do not match the Service selector**
- e.g. Selector `app=db,owner=136651254` vs pod labels missing `app`/`owner`, or Selector changed to a random value
- `kubectl get pods -n clinic-136651254 -l <selector shown by describe svc>` returns `No resources found` (e.g. `-l app=wrong-7731,owner=136651254`)
- **Layer: selector / labels**
- Repair: Service selector changed -> runbook 5b (JSON patch the selector back); pod template labels removed -> runbook 5c (`kubectl apply -f manifests/db-deployment.yaml`)

**B2b. Labels match, but there is no Ready db pod**
- No db pod at all and `kubectl get deploy db-136651254 -n clinic-136651254` shows `0/0` -> scaled to 0
- db pod exists with matching labels but `0/1` READY; `kubectl describe pod -l pod=db-136651254 -n clinic-136651254` shows `Readiness probe failed` events -> readiness broken
- **Layer: pod (availability / readiness)**
- Note: if the probe is broken by editing the Deployment, the rolling update keeps the OLD pod serving - symptom is a stuck rollout (two db pods, new one 0/1), not an outage. `kubectl describe pod -l pod=db-136651254 -n clinic-136651254 | grep -A2 -i readiness` shows the bad probe (e.g. `exec [sh -c exit 1]`). Repair the same way (runbook 5e) before it becomes an outage.
- Repair: scaled to 0 -> runbook 5d (`kubectl scale ... --replicas=1`); readiness broken -> runbook 5e (`kubectl apply -f manifests/db-deployment.yaml`)

### B3. Endpoints populated, name resolves, still failing - none of the above / network layer
```bash
kubectl -n clinic-136651254 exec debug-136651254 -- nc -zv -w 3 db-svc-136651254 3306
kubectl get svc db-svc-136651254 -n clinic-136651254 -o yaml | grep -A3 ports
kubectl get events -n clinic-136651254 --sort-by=.lastTimestamp
kubectl -n clinic-136651254 logs deploy/db-136651254 --tail=20
```
- Look for: Service `port`/`targetPort` not 3306; db not listening (db logs); `nc` timing out while Endpoints exist (pod networking / CNI); errors in events
- **Layer: network (ports, kube-proxy, CNI)**

---

## Confirm recovery (after every repair)
```bash
kubectl -n clinic-136651254 exec debug-136651254 -- nslookup db-svc-136651254
kubectl get endpoints db-svc-136651254 web-svc-136651254 -n clinic-136651254
curl localhost:30080
```
Expected: name resolves, both Endpoints populated, curl shows `136651254` and seeded rows. Web pods need no repair: they become Ready by themselves within ~10s.

---

## Quick reference

| What I see | Branch | Layer |
|---|---|---|
| Web log `DNS RESOLUTION FAILED`, nslookup NXDOMAIN, `kubernetes.default` OK, Service not listed | A1 | Service |
| nslookup fails AND `kubernetes.default` fails, CoreDNS pods/logs unhealthy | A2 | CoreDNS |
| Web log `DB CONNECTION FAILED (resolved ...)`, Endpoints `<none>`, db pod Running but labels ≠ selector | B2a | Selector / labels |
| Endpoints `<none>`, db deployment 0/0 or db pod 0/1 with readiness failures | B2b | Pod |
| Name resolves, Endpoints populated, connection still fails | B3 | Network |
