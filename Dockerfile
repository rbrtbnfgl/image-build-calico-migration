# syntax=docker/dockerfile:1.7
#
# Self-contained image for the rke2-calico Calico CRD v1 -> v3 migration job.
# Everything the job would normally fetch from the Internet and that rke2 does
# not already ship is downloaded at build time and baked into the image:
#   - the DatastoreMigration CRD manifest from projectcalico/calico
#   - kubectl
#
# The rke2-calico-crd-v3 chart is NOT embedded: the job reads the HelmChart
# manifest bundled with the running rke2 release from the node's data dir
# (<data-dir>/data/<digest>/charts/rke2-calico-crd-v3.yaml), so the chart
# version always matches the installed rke2.

ARG BCI_IMAGE=registry.suse.com/bci/bci-busybox:15.7
ARG GO_IMAGE=registry.suse.com/bci/bci-base:15.7

# ---------------------------------------------------------------------------
# Download stage
# ---------------------------------------------------------------------------
FROM ${GO_IMAGE} AS fetch
ARG TARGETARCH
ARG KUBECTL_VERSION=v1.34.13
ARG CALICO_VERSION=v3.33.1
ARG DATASTOREMIGRATION_CRD_URL=https://raw.githubusercontent.com/projectcalico/calico/${CALICO_VERSION}/manifests/migration.projectcalico.org_datastoremigrations.yaml
RUN set -eux; \
    mkdir -p /out/bin /out/manifests; \
    curl -fsSL -o /out/bin/kubectl "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/${TARGETARCH}/kubectl"; \
    echo "$(curl -fsSL "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/${TARGETARCH}/kubectl.sha256")  /out/bin/kubectl" | sha256sum -c -; \
    chmod 0755 /out/bin/kubectl; \
    curl -fsSL -o /out/manifests/migration.projectcalico.org_datastoremigrations.yaml "${DATASTOREMIGRATION_CRD_URL}"; \
    grep -q 'name: datastoremigrations.migration.projectcalico.org' /out/manifests/migration.projectcalico.org_datastoremigrations.yaml

# ---------------------------------------------------------------------------
# Final image
# ---------------------------------------------------------------------------
FROM ${BCI_IMAGE}
ARG CALICO_VERSION=v3.33.1
ENV CALICO_VERSION=${CALICO_VERSION} \
    MIGRATION_DATA_DIR=/opt/calico-migration \
    RKE2_DATA_DIR=/var/lib/rancher/rke2
COPY --from=fetch /out/bin/kubectl /usr/local/bin/kubectl
COPY --from=fetch /out/manifests/ /opt/calico-migration/manifests/
COPY --chmod=0755 scripts/calico-v3-migrate.sh /usr/local/bin/calico-v3-migrate
# Reading the rke2 data dir (root-owned, 0700) needs runAsUser: 0 in the pod spec.
USER 65534:65534
ENTRYPOINT ["/usr/local/bin/calico-v3-migrate"]
