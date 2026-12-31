BLOOD ?= $(shell command -v blood 2>/dev/null || echo "$(HOME)/.local/share/blood/0.0.28/blood")
export BLOOD
BUILD_FLAGS ?= --release
export BLOOD_CC ?= /usr/bin/clang
.NOTPARALLEL:
.PHONY: all build check test verify interop provenance streaming perf portable package smoke

all: build

build:
	mkdir -p build
	"$(BLOOD)" build $(BUILD_FLAGS) bffmpeg.main -o build/bffmpeg
	"$(BLOOD)" build $(BUILD_FLAGS) bffprobe.main -o build/bffprobe

check:
	"$(BLOOD)" check
	"$(BLOOD)" lint

test:
	"$(BLOOD)" test

provenance:
	@sh vendor/mkvwrite/verify.sh
	@while read -r hash file; do test "$$(git hash-object "$$file")" = "$$hash" || { echo "Changed vendor source $$file"; exit 1; }; done < vendor/mkvread/upstream.blobs
	@sh vendor/mp4read/verify.sh
	@for dep in $$(sed -n 's/^      name: "\([^"]*\)"/\1/p' package.lock); do "$(BLOOD)" pkg why $$dep | grep -qF 'allow_ffi: false' || exit 1; done
	@if grep -En 'allow_ffi: *true|ffi: *Ffi' apps/*/package.blood pkg/*/package.blood vendor/*/package.blood workspace.blood; then exit 1; fi

interop: build
	sh tests/interop.sh
	sh tests/remux.sh
	sh tests/map.sh
	sh tests/extras.sh
	sh tests/remux_profiles.sh
	sh tests/probe.sh
	bash tests/decode.sh
	bash tests/mkv_decode.sh
	sh tests/wav.sh
	sh tests/picture.sh
	bash tests/transcode.sh
	bash tests/fate.sh
	bash tests/publication.sh

verify: provenance check test interop

streaming: build
	bash tests/streaming.sh

perf: build
	bash tests/perf.sh

portable: build
	sh tests/portable.sh

smoke: build
	bash tests/smoke.sh build

package: provenance smoke
	bash scripts/package.sh
