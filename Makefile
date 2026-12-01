.DEFAULT_GOAL := app
ifneq ($(shell uname -s),Darwin)
$(error TurboFire requires macOS)
endif

GO_PLATFORM := GOOS=darwin CGO_ENABLED=1
ifeq ($(shell uname -m),arm64)
GO_PLATFORM += GOARCH=arm64
else
GO_PLATFORM += GOARCH=amd64
endif
GO_LINK := -ldflags=-linkmode=external

.PHONY: app check-app clean
app:
	$(MAKE) -C solver worker
	npm --prefix web ci --no-audit --no-fund
	npm --prefix web run build
	cp launcher/server.go build/server.go
	cd build && $(GO_PLATFORM) go build -trimpath $(GO_LINK) -o turbofire server.go

check-app: app
	cp launcher/server_test.go build/server_test.go
	cd build && $(GO_PLATFORM) go test $(GO_LINK) server.go server_test.go

clean:
	rm -rf build
