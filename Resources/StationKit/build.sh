#!/bin/zsh
# Builds the firmware. zsh build.sh [chip ...]   IDF=<esp-idf> IDF_TOOLS_PATH=<tools> VERSION=1.0.0 BUILD=1
set -e
here=${0:a:h}; IDF=${IDF:-$HOME/esp/esp-idf-v6.1.1}; export IDF_TOOLS_PATH=${IDF_TOOLS_PATH:-$HOME/esp/tools}; out=${OUT:-$here/build}; version=${VERSION:-1.0.0}
chips=($@); [[ -n $chips ]] || chips=(esp32 esp32c3 esp32c6 esp32s3 esp32s31)
# Only the compilers, ninja and Python are needed. Debuggers are not, so the whole export script is not used.
export IDF_PATH=$IDF ESP_IDF_VERSION=6.1; py=($IDF_TOOLS_PATH/python_env/idf*/bin/python); export IDF_PYTHON_ENV_PATH=${py[1]:h:h}
for tool in $IDF_TOOLS_PATH/tools/{xtensa-esp-elf,riscv32-esp-elf}/*/*/bin(N) $IDF_TOOLS_PATH/tools/ninja/*(N); do PATH=$tool:$PATH; done
rom=($IDF_TOOLS_PATH/tools/esp-rom-elfs/*(N)); export ESP_ROM_ELF_DIR=${rom[1]}/ PATH=$IDF_PYTHON_ENV_PATH/bin:$IDF/tools:$PATH
for chip in $chips; do
  mkdir -p $out/$chip
  python $IDF/tools/idf.py -C $here/firmware -B $out/$chip -D SDKCONFIG=$out/$chip/sdkconfig -D IDF_TARGET=$chip -D STATION_VERSION=$version -D STATION_BUILD=${BUILD:-1} build > $out/$chip.log 2>&1 && echo "$chip built" || { echo "$chip FAILED"; grep -m 12 -i "error\|FAILED" $out/$chip.log || true; exit 1; }
done
