app = KVMory.app/Contents
bin = $(app)/MacOS/KVMory
icon = $(app)/Resources/KVMory.icns
# Ad hoc by default. Signing with your own certificate keeps macOS permissions across rebuilds.
IDENTITY ?= -

all: $(bin) $(icon) $(app)/Info.plist
	codesign --force --sign "$(IDENTITY)" KVMory.app

$(app)/Info.plist: Info.plist
	mkdir -p $(app)
	cp Info.plist $@

$(bin): main.m Windows.m Spaces.m Interface.m Makefile
	mkdir -p $(app)/MacOS
	xcrun clang -fobjc-arc -Wall -Wextra -O2 -framework Cocoa -framework CoreGraphics -framework ApplicationServices main.m -o $@

$(icon): icon.jpeg mkicns.py
	mkdir -p $(app)/Resources
	./mkicns.py icon.jpeg $@

clean:
	rm -rf KVMory.app

.PHONY: all clean
