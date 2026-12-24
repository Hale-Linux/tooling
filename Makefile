.PHONY: build install check
PREFIX ?= /usr
build:
	CGO_ENABLED=0 go build -trimpath -ldflags=-s -o build/ ./cmd/...
# The large installation medium hands out its image with it.
install:
	install -Dm755 build/hale-registry $(DESTDIR)$(PREFIX)/libexec/hale/hale-registry
check:
	@test -z "$$(gofmt -l cmd)" || { gofmt -l cmd; exit 1; }
	go vet ./...
	go test ./...
	for f in colab/*.sh vm/*.sh; do bash -n $$f || exit 1; done
