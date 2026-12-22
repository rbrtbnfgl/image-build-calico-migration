BUILD_META    ?= -build$(shell date +%Y%m%d)
REPO          ?= rancher
IMAGE_NAME    ?= hardened-calico-migration
CALICO_VERSION    ?= v3.33.1
KUBECTL_VERSION   ?= v1.34.13
TAG           ?= $(CALICO_VERSION)$(BUILD_META)
IMAGE         ?= $(REPO)/$(IMAGE_NAME):$(TAG)

UNAME_M = $(shell uname -m)
ifeq ($(UNAME_M), x86_64)
TARGET_PLATFORMS ?= linux/amd64
else ifeq ($(UNAME_M), aarch64)
TARGET_PLATFORMS ?= linux/arm64
else
TARGET_PLATFORMS ?= linux/$(UNAME_M)
endif

BUILD_ARGS = \
	--build-arg CALICO_VERSION=$(CALICO_VERSION) \
	--build-arg KUBECTL_VERSION=$(KUBECTL_VERSION)

.PHONY: image-build
image-build:
	docker buildx build \
		--platform=$(TARGET_PLATFORMS) \
		$(BUILD_ARGS) \
		--tag $(IMAGE) \
		--load \
		.

.PHONY: image-push
image-push:
	docker buildx build \
		--platform=$(TARGET_PLATFORMS) \
		$(BUILD_ARGS) \
		--tag $(IMAGE) \
		--push \
		.

# Checks the image contents without network access.
.PHONY: test
test:
	docker run --rm --network none --entrypoint /bin/sh $(IMAGE) -c '\
		set -e; \
		kubectl version --client; \
		grep -q "name: datastoremigrations.migration.projectcalico.org" /opt/calico-migration/manifests/*.yaml; \
		command -v readlink >/dev/null; \
		echo OK'

.PHONY: log
log:
	@echo "IMAGE=$(IMAGE)"
	@echo "CALICO_VERSION=$(CALICO_VERSION)"
	@echo "KUBECTL_VERSION=$(KUBECTL_VERSION)"
