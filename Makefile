BINARY  = devbuddy
VERSION = 0.1.0
LDFLAGS = -ldflags="-s -w -X main.version=$(VERSION)"

.PHONY: build install dist clean

## build: compile for the current platform
build:
	go build $(LDFLAGS) -o $(BINARY) .

## install: build and copy to /usr/local/bin (Unix)
install: build
	cp $(BINARY) /usr/local/bin/$(BINARY)
	@echo "Installed to /usr/local/bin/$(BINARY)"

## dist: cross-compile binaries for all platforms into dist/
dist:
	mkdir -p dist
	GOOS=windows GOARCH=amd64  go build $(LDFLAGS) -o dist/$(BINARY)-windows-amd64.exe  .
	GOOS=darwin  GOARCH=amd64  go build $(LDFLAGS) -o dist/$(BINARY)-darwin-amd64       .
	GOOS=darwin  GOARCH=arm64  go build $(LDFLAGS) -o dist/$(BINARY)-darwin-arm64        .
	GOOS=linux   GOARCH=amd64  go build $(LDFLAGS) -o dist/$(BINARY)-linux-amd64         .
	GOOS=linux   GOARCH=arm64  go build $(LDFLAGS) -o dist/$(BINARY)-linux-arm64         .
	@echo ""
	@echo "All binaries built in dist/:"
	@ls -lh dist/

## clean: remove build artefacts
clean:
	rm -rf dist $(BINARY) $(BINARY).exe
