.PHONY: install build test doctor uninstall
install:   ; ./install.sh
build:     ; cd Keynote-mcp && swift build -c release
test:      build ; scripts/smoke_test.sh
doctor:    build ; Keynote-mcp/.build/release/keynote-mcp --doctor
uninstall: ; ./install.sh --uninstall
