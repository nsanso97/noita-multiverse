#!/usr/bin/env bash
# ./build.sh [linux|release|windows|test|run|harness]
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build

ODIN_ROOT=$(odin root)
XWIN=${XWIN:-$HOME/.xwin}
# Clay's Odin binding as a collection: `import clay "clay:."` (src/filepicker too).
COLL=-collection:clay=vendor/clay-odin

# Clay's C is built once; rebuilt only when clay.h or clay_impl.c change.
build_clay() {
	local d=vendor/clay-odin
	[ -f vendor/clay/clay.h ] || { echo "clay missing: git submodule update --init"; exit 1; }
	if [ ! -f $d/clay.a ] || [ vendor/clay/clay.h -nt $d/clay.a ] || [ $d/clay_impl.c -nt $d/clay.a ]; then
		cc -std=c99 -O1 -g -fPIE -c $d/clay_impl.c -o $d/clay.o
		ar rcs $d/clay.a $d/clay.o
	fi
}

build_clay_win() {
	local o=build/win/clay.obj
	mkdir -p build/win
	if [ ! -f $o ] || [ vendor/clay/clay.h -nt $o ] || [ vendor/clay-odin/clay_impl.c -nt $o ]; then
		clang -std=c99 -O2 -ffreestanding -target x86_64-pc-windows-msvc -DCLAY_IMPLEMENTATION -c vendor/clay-odin/clay_impl.c -o $o
	fi
}

case "${1:-linux}" in
linux)
	build_clay
	odin build src $COLL -out:build/noita-multiverse -debug
	;;
release)
	build_clay
	odin build src $COLL -out:build/noita-multiverse -o:speed
	;;
harness)
	build_clay
	odin build src $COLL -out:build/noita-multiverse-harness -debug -define:HARNESS=true
	;;
test)
	build_clay
	odin test src $COLL -out:build/tests
	odin test src/filepicker $COLL -out:build/tests-filepicker
	;;
run)
	build_clay
	odin build src $COLL -out:build/noita-multiverse -debug
	./build/noita-multiverse
	;;
windows)
	# Odin can't cross-link: compile to an object, link with lld-link + MSVC libs from xwin.
	command -v lld-link >/dev/null || { echo "lld-link missing: sudo dnf install lld"; exit 1; }
	[ -d "$XWIN/crt" ] || { echo "MSVC libs missing: xwin --accept-license splat --output $XWIN"; exit 1; }
	build_clay_win
	odin build src $COLL -target:windows_amd64 -build-mode:obj -o:speed -out:build/win/noita-multiverse.obj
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
		advapi32.lib ntdll.lib synchronization.lib bcrypt.lib opengl32.lib icu.lib iphlpapi.lib
	echo "built build/noita-multiverse.exe"
	;;
*)
	echo "usage: $0 [linux|release|windows|test|run|harness]"
	exit 1
	;;
esac
