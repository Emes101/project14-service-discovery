# Runbook - Project 14: Service-discovery failure clinic
Student: Clement Okonkwo (136651254) | Cluster: `clinic-136651254` | Namespace: `clinic-136651254`

All commands run on the EC2 host from the repo root (`~/project14-service-discovery`).
Names used below: db Deployment `db-136651254`, db Service `db-svc-136651254`, web Deployment `web-136651254`,
web Service `web-svc-136651254` (NodePort 30080), debug pod `debug-136651254`.

---

## 1. Bootstrap from a clean host and verify
```bash
./bootstrap.sh
kubectl get all -n clinic-136651254
curl localhost:30080
```
Expected: 1 db pod, 2 web pods, 1 debug pod all `1/1 Running`; curl prints `Student ID: 136651254`,
`Connected to: db-svc-136651254` and 5 seeded rows.

---

## 2. Prove healthy DNS from the debug pod
```bash
kubectl -n clinic-136651254 exec debug-136651254 -- cat /etc/resolv.conf
kubectl -n clinic-136651254 exec debug-136651254 -- nslookup db-svc-136651254
kubectl -n clinic-136651254 exec debug-136651254 -- nslookup db-svc-136651254.clinic-136651254
kubectl -n clinic-136651254 exec debug-136651254 -- nslookup db-svc-136651254.clinic-136651254.svc
kubectl -n clinic-136651254 exec debug-136651254 -- nslookup db-svc-136651254.clinic-136651254.svc.cluster.local
kubectl -n clinic-136651254 exec debug-136651254 -- dig +search +showsearch db-svc-136651254
```

### Explaining /etc/resolv.conf
| Line | Meaning |
|---|---|
| `search clinic-136651254.svc.cluster.local svc.cluster.local cluster.local ec2.internal` | Suffixes the resolver appends to short names, in this order. The first three come from Kubernetes (own namespace first); `ec2.internal` is inherited from the EC2 node. |
| `nameserver <kube-dns ClusterIP>` | Every DNS query goes to the CoreDNS Service (`kube-dns` in `kube-system`). |
| `options ndots:5` | If a name has fewer than 5 dots, try the search suffixes BEFORE trying the name as-is. |

### Why the short name works
`db-svc-136651254` has 0 dots (< 5), so the resolver tries
`db-svc-136651254.clinic-136651254.svc.cluster.local` first - that exists, so it answers immediately.
`dig +search +showsearch` prints each attempt. The four forms all reach the same record:
- `db-svc-136651254` - search list adds the rest (same namespace only)
- `db-svc-136651254.clinic-136651254` - 1 dot, still < 5, search adds `.svc.cluster.local` (works from any namespace)
- `db-svc-136651254.clinic-136651254.svc` - 2 dots, search adds `.cluster.local`
- `db-svc-136651254.clinic-136651254.svc.cluster.local` - full FQDN

---

## 3. Inspect the Service-to-Pod chain
```bash
kubectl get svc,endpoints db-svc-136651254 -n clinic-136651254 -o wide
kubectl describe svc db-svc-136651254 -n clinic-136651254
kubectl get pods -n clinic-136651254 --show-labels
kubectl get pods -n clinic-136651254 -l app=db,owner=136651254
```
Compare: the `Selector:` line in `describe svc` must match labels shown by `--show-labels` on a READY db pod.
The last command uses the Service's selector directly: no output = no pod matches the selector.

---

## 4. Inspect CoreDNS
```bash
kubectl -n kube-system get pods -l k8s-app=kube-dns
kubectl -n kube-system get configmap coredns -o yaml
kubectl -n kube-system logs -l k8s-app=kube-dns --tail=30
kubectl -n clinic-136651254 exec debug-136651254 -- nslookup kubernetes.default
```
Healthy Corefile: see `manifests/coredns-known-good.yaml`. Key lines: `kubernetes cluster.local in-addr.arpa ip6.arpa`
(answers Service names), `forward . /etc/resolv.conf` (external names), `cache 30` (cluster.local not cached),
`reload` (picks up ConfigMap changes; an invalid Corefile is rejected and logged).
`nslookup kubernetes.default` failing too = CoreDNS problem, not my Service.

---

## 5. Repair each failure class

### 5a. Service missing or renamed
```bash
kubectl get svc -n clinic-136651254
kubectl apply -f manifests/db-service.yaml
# optional: remove the impostor
kubectl delete svc <random-name> -n clinic-136651254
```

### 5b. Service selector changed
```bash
kubectl -n clinic-136651254 patch svc db-svc-136651254 --type=json \
  -p '[{"op":"replace","path":"/spec/selector","value":{"app":"db","owner":"136651254"}}]'
kubectl describe svc db-svc-136651254 -n clinic-136651254 | grep -i selector
```
(JSON `replace` swaps the whole selector, so an extra bogus key is also removed.)

### 5c. Labels removed/changed on the db pod template
```bash
kubectl apply -f manifests/db-deployment.yaml
kubectl -n clinic-136651254 rollout status deploy/db-136651254 --timeout=240s
```

### 5d. db scaled to 0
```bash
kubectl -n clinic-136651254 scale deploy/db-136651254 --replicas=1
kubectl -n clinic-136651254 rollout status deploy/db-136651254 --timeout=240s
```

### 5e. db readiness probe broken
```bash
kubectl -n clinic-136651254 describe pod -l pod=db-136651254 | grep -A6 -i readiness
kubectl apply -f manifests/db-deployment.yaml
kubectl -n clinic-136651254 rollout status deploy/db-136651254 --timeout=240s
```

### 5f. CoreDNS Corefile corrupted
```bash
kubectl -n kube-system apply -f manifests/coredns-known-good.yaml
kubectl -n kube-system rollout restart deployment coredns
kubectl -n kube-system rollout status deployment coredns --timeout=120s
```
Why restart: the fixed ConfigMap reaches the pods' mounted file only after kubelet sync (up to ~60s) and then
`reload` polls; a restart starts fresh pods with the good Corefile immediately and clears crash-looping pods.

### Note on web pods
Web pods need no repair: their readiness probe passes again on its own once the db is reachable (~5-10s).

---

## 6. Confirm recovery end to end
```bash
kubectl -n clinic-136651254 exec debug-136651254 -- nslookup db-svc-136651254
kubectl get endpoints db-svc-136651254 web-svc-136651254 -n clinic-136651254
kubectl get pods -n clinic-136651254
curl localhost:30080
```
Expected: nslookup answers, both Endpoints populated, all pods `1/1`, curl shows `136651254` + seeded rows.

---

## 7. Read events and logs during diagnosis
```bash
kubectl get events -n clinic-136651254 --sort-by=.lastTimestamp
kubectl logs deploy/web-136651254 -n clinic-136651254 --tail=20
kubectl logs deploy/db-136651254 -n clinic-136651254 --tail=20
```
Web log meanings:
- `DNS RESOLUTION FAILED for 'db-svc-136651254'` -> name does not resolve (Service missing/renamed, or CoreDNS)
- `DB CONNECTION FAILED ... (resolved <ClusterIP>) ... (111)` -> DNS fine, nothing behind the Service (Endpoints empty)

### Seeing the app's error when all web pods are unready
NodePort has no backends when every web pod is unready, so curl fails. To see the real error message:
```bash
kubectl -n clinic-136651254 port-forward deploy/web-136651254 8080:5000 &
sleep 2 && curl localhost:8080 ; kill %1
```
