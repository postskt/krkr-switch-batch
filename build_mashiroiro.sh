#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"

export DEVKITPRO=/opt/devkitpro
export DEVKITA64=/opt/devkitpro/devkitA64
export PKG_CONFIG_PATH="/opt/devkitpro/portlibs/switch/lib/pkgconfig:$PWD/out/ffmpeg-switch/lib/pkgconfig"
export PATH="/opt/devkitpro/tools/bin:/opt/devkitpro/devkitA64/bin:$PATH:/c/Users/30921/.dsh/dsh-runtimes/dsh-primary-runtime/dependencies/python"

BUILD_DIR="build-mashiroiro"

if [ ! -f "$BUILD_DIR/build.ninja" ]; then
  echo "== [0/4] Configuring CMake in $BUILD_DIR =="
  /usr/bin/cmake -S krkrsdl2 -B "$BUILD_DIR" -G Ninja \
    -DCMAKE_TOOLCHAIN_FILE=/opt/devkitpro/cmake/Switch.cmake \
    -DNINTENDO_SWITCH=ON \
    -DCMAKE_BUILD_TYPE=RelWithDebInfo \
    -DOPTION_BUILD_MACOS_BUNDLE=OFF \
    -DCMAKE_DISABLE_PRECOMPILE_HEADERS=ON \
    -DCMAKE_C_FLAGS="-Wno-implicit-function-declaration -Wno-int-conversion" \
    -DCMAKE_MAKE_PROGRAM=/usr/bin/ninja
  /usr/bin/cmake -S krkrsdl2 -B "$BUILD_DIR" \
    -DCMAKE_CXX_FLAGS="-include C:/krkr_ns_mashiroiro/krkrsdl2/src/core/sdl2/SDLPrecompiledHeader.h"
fi

echo "== [1/4] Building krkrsdl2.elf =="
python - "$BUILD_DIR/CMakeFiles/rules.ninja" <<'PYEOF'
import sys
p = sys.argv[1]
txt = open(p, "r", encoding="utf-8").read()
old = "aarch64-none-elf-gcc-ar.exe qc $TARGET_FILE $LINK_FLAGS $in &&"
new = "aarch64-none-elf-gcc-ar.exe qc $TARGET_FILE $LINK_FLAGS @$TARGET_FILE.rsp &&"
if old in txt:
    txt = txt.replace(old, new)
    txt = txt.replace(
        "  restat = $RESTAT\n",
        "  rspfile = $TARGET_FILE.rsp\n  rspfile_content = $in_newline\n  restat = $RESTAT\n",
    )
    open(p, "w", encoding="utf-8").write(txt)
    print("Patched rules.ninja to use rspfile for ar.")
PYEOF
/usr/bin/ninja -C "$BUILD_DIR" krkrsdl2.elf

RAW_ELF="$BUILD_DIR/krkrsdl2.elf"
PATCHED_ELF="$BUILD_DIR/krkrsdl2-patched.elf"
NRO="$BUILD_DIR/krkrsdl2.nro"
EXEFS_MAIN="$BUILD_DIR/exefs/main"

echo "== [2/4] Patching ELF for emulator compatibility (chkfeat + GCSPR_EL0) =="
python - "$RAW_ELF" "$PATCHED_ELF" <<'PYEOF'
import struct, sys

raw_path, out_path = sys.argv[1], sys.argv[2]
data = bytearray(open(raw_path, "rb").read())

# 1) Patch chkfeat (1F2503D5) + cbnz -> b
pos = 0
chk_n = 0
while True:
    i = data.find(bytes.fromhex("1F2503D5"), pos)
    if i < 0:
        break
    pos = i + 4
    va = i - 0x10000
    for k in range(4, 24, 4):
        w = struct.unpack("<I", data[i+k:i+k+4])[0]
        if (w >> 24) != 0xB5:
            continue
        imm19 = (w >> 5) & 0x7FFFF
        if imm19 & 0x40000:
            imm19 -= 0x80000
        cbnz_va = va + k
        target = cbnz_va + (imm19 << 2)
        imm26 = ((target - cbnz_va) >> 2) & 0x3FFFFFF
        data[i+k:i+k+4] = struct.pack("<I", 0x14000000 | imm26)
        chk_n += 1
        break

# 2) Patch MRS Rt, GCSPR_EL0 (0xD53B2520..0xD53B253F) -> mov xRt, #0 (or nop if Rt==31)
gcs_n = 0
for off in range(0, len(data) - 4, 4):
    w = struct.unpack("<I", data[off:off+4])[0]
    if (w & 0xFFFFFFE0) == 0xD53B2520:
        rt = w & 0x1F
        repl = 0xD503201F if rt == 31 else (0xD2800000 | rt)
        data[off:off+4] = struct.pack("<I", repl)
        gcs_n += 1

open(out_path, "wb").write(data)
print(f"Patched chkfeat/cbnz={chk_n}, GCSPR_EL0={gcs_n} -> {out_path}")
PYEOF

echo "== [3/4] Packaging NRO (Stage 1 emulator test) =="
rm -rf "$BUILD_DIR/romfs/data"
mkdir -p "$BUILD_DIR/romfs"
cp -r krkrsdl2/data/. "$BUILD_DIR/romfs/"
mkdir -p "$BUILD_DIR/romfs/compat/system"
rm -f "$BUILD_DIR/romfs/compat/system/motion.tjs"
cp -r compat-patches/system/. "$BUILD_DIR/romfs/compat/system/"

NACP_FILE="$BUILD_DIR/krkrsdl2.nacp"
if [ ! -f "$NACP_FILE" ]; then
  NACP_FILE="build-switch/krkrsdl2.nacp"
fi

/opt/devkitpro/tools/bin/elf2nro "$PATCHED_ELF" "$NRO" \
  --icon=krkrsdl2/src/resources/nswitch/icon.jpg \
  --nacp="$NACP_FILE" \
  --romfsdir="$BUILD_DIR/romfs"

echo "== [4/4] Generating exefs/main (Stage 3 LayeredFS hotfix) =="
mkdir -p "$BUILD_DIR/exefs"
/opt/devkitpro/tools/bin/elf2nso "$PATCHED_ELF" "$EXEFS_MAIN"

mkdir -p /c/mashiroiro_stage/exefs
cp -f "$NRO" /c/mashiroiro_stage/krkrsdl2.nro
cp -f "$EXEFS_MAIN" /c/mashiroiro_stage/exefs/main

ls -lh "$NRO" "$EXEFS_MAIN"
