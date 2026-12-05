#!/usr/bin/env bash
# ./build.sh [linux|release|windows|test|run|harness]
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build

ODIN_ROOT=$(odin root)
XWIN=${XWIN:-$HOME/.xwin}

case "${1:-linux}" in
linux)
	odin build src -out:build/noita-multiverse -debug
	;;
release)
	odin build src -out:build/noita-multiverse -o:speed
	;;
harness)
	odin build src -out:build/noita-multiverse-harness -debug -define:HARNESS=true
	;;
test)
	odin test src -out:build/tests
	;;
run)
	odin build src -out:build/noita-multiverse -debug
	./build/noita-multiverse
	;;
windows)
	# Odin can't cross-link: compile to an object, link with lld-link + MSVC libs from xwin.
	command -v lld-link >/dev/null || { echo "lld-link missing: sudo dnf install lld"; exit 1; }
	[ -d "$XWIN/crt" ] || { echo "MSVC libs missing: xwin --accept-license splat --output $XWIN"; exit 1; }
	mkdir -p build/win
	odin build src -target:windows_amd64 -build-mode:obj -o:speed -out:build/win/noita-multiverse.obj
	lld-link -nologo -out:build/noita-multiverse.exe \
		-subsystem:windows -entry:mainCRTStartup \
		build/win/*.obj \
		"$ODIN_ROOT/vendor/raylib/windows/raylib.lib" \
		-libpath:"$XWIN/crt/lib/x86_64" \
		-libpath:"$XWIN/sdk/lib/um/x86_64" \
		-libpath:"$XWIN/sdk/lib/ucrt/x86_64" \
		-nodefaultlib:libucrt -nodefaultlib:msvcrt \
		libcmt.lib libvcruntime.lib ucrt.lib \
		kernel32.lib user32.lib gdi32.lib winmm.lib shell32.lib ole32.lib \
		advapi32.lib ntdll.lib synchronization.lib bcrypt.lib opengl32.lib icu.lib
	echo "built build/noita-multiverse.exe"
	;;
*)
	echo "usage: $0 [linux|release|windows|test|run|harness]"
	exit 1
	;;
esac
