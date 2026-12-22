# image-build-calico-migration

Image for the **rke2-calico** Calico CRD v1 → v3 migration job that works in air-gapped clusters.

## Where the pieces come from

| Content | Source |
|---|---|
| `rke2-calico-crd-v3` HelmChart (with `chartContent`) | **rke2 itself**, read from the node at `<data-dir>/data/<digest>/charts/rke2-calico-crd-v3.yaml` |
| DatastoreMigration CRD | embedded at `/opt/calico-migration/manifests/` (downloaded at build time) |
| `kubectl` | embedded at `/usr/local/bin/kubectl` (checksum-verified) |
| migration script | `/usr/local/bin/calico-v3-migrate` (entrypoint) |

The chart is not embedded, so its version always matches the running rke2
release and the image does not have to be rebuilt when `chart_versions.yaml`
changes.

rke2 truncates `server/manifests/rke2-calico-crd-v3.yaml` to
`# disabled by configuration` while the v1 chart (`rke2-calico-crd`) is
deployed, so that copy cannot be used. The script uses the original copy
extracted from the runtime image. It finds `<digest>` through the
`<data-dir>/bin` symlink, which points to `<data-dir>/data/<digest>/bin` of the
running release.

## Build

```sh
make image-build

# offline sanity check of the image contents
make test

# multi-arch push
make image-push REPO=myregistry/rancher TARGET_PLATFORMS=linux/amd64,linux/arm64
```

Variables: `CALICO_VERSION` (v3.33.1, selects the DatastoreMigration CRD),
`KUBECTL_VERSION`, `REPO`, `IMAGE_NAME`, `TAG` (defaults to
`$(CALICO_VERSION)-buildYYYYMMDD`).

## Pod requirements

The job pod must:

- run on a **control-plane (server) node**, where rke2 stages the bundled charts
- mount the rke2 data dir **read-only** at `$RKE2_DATA_DIR`
  (default `/var/lib/rancher/rke2`); in rke2-calico, use
  `.Values.global.rke2DataDir`, which rke2 injects
- run as **root** (`runAsUser: 0`), because the data dir is root-owned with mode
  0700; all capabilities can still be dropped

```yaml
      nodeSelector:
        node-role.kubernetes.io/control-plane: "true"
      tolerations:
        - { key: node-role.kubernetes.io/control-plane, operator: Exists, effect: NoSchedule }
        - { key: node-role.kubernetes.io/etcd, operator: Exists, effect: NoExecute }
        - { key: CriticalAddonsOnly, operator: Exists }
      containers:
        - name: migrator
          image: rancher/hardened-calico-migration:v3.33.1-buildYYYYMMDD
          securityContext:
            runAsUser: 0
            runAsNonRoot: false
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities: { drop: ["ALL"] }
          volumeMounts:
            - { name: rke2-data, mountPath: /var/lib/rancher/rke2, readOnly: true }
      volumes:
        - name: rke2-data
          hostPath: { path: /var/lib/rancher/rke2, type: Directory }
```

The mount point does not have to match the host path. Only the digest is taken
from the `bin` symlink.

Optional env vars: `RKE2_DATA_DIR` (/var/lib/rancher/rke2), `OPERATOR_TIMEOUT`
(10m), `CRD_CHART_MANIFEST` (explicit path to the HelmChart manifest; skips the
lookup).
