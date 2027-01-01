#!/bin/zsh
# Run the C core and the app's Station tests on macOS. All fixtures are local to this run.
set -euo pipefail
umask 077
here=${0:a:h}
root=$here/../..
export IDF=${IDF:-$HOME/esp/esp-idf-v6.1.1}
sourceDir=$IDF/components/mbedtls/mbedtls/tf-psa-crypto
[[ -f $sourceDir/CMakeLists.txt ]] || { echo "Set IDF to the ESP-IDF 6.1.1 source tree with submodules." >&2; exit 1; }
[[ -f $root/Tests/ChatTests/StationTests.swift ]] || { echo "Run this from a full app checkout." >&2; exit 1; }

# On macOS, FileManager.temporaryDirectory can ignore TMPDIR. Give the test
# process a private Darwin temp and cache directory too, including host slots.
cache=$(mktemp -d "$(/usr/bin/getconf DARWIN_USER_CACHE_DIR)station.XXXXXXXX")
work=$(/usr/bin/getconf DARWIN_USER_TEMP_DIR)${cache:t}
mkdir "$work" || { rmdir "$cache"; exit 1; }
cleanup() {
  # macOS manages its own protected TemporaryItems directory separately.
  local item
  for item in "$work"/*(DN); do
    [[ ${item:t} == TemporaryItems ]] || rm -r -- "$item"
  done
  if [[ ! -d $work/TemporaryItems ]]; then rmdir "$work"; fi
  rm -r -- "$cache"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
export DIRHELPER_USER_DIR_SUFFIX=${work:t} TMPDIR=$work/

# Use a native build of ESP-IDF's PSA library. Its standalone build still uses
# some pre-4.0 include paths, so forward those headers without changing IDF.
if [[ -z ${PSA:-} ]]; then
  export PSA=$work/psa
  mkdir -p $work/include/mbedtls
  for header in $sourceDir/drivers/builtin/include/mbedtls/private/*.h; do
    echo "#include \"mbedtls/private/${header:t}\"" > $work/include/mbedtls/${header:t}
  done
  cmake -S $sourceDir -B $PSA -DCMAKE_BUILD_TYPE=Release -DENABLE_PROGRAMS=OFF \
    -DENABLE_TESTING=OFF -DGEN_FILES=OFF "-DCMAKE_C_FLAGS=-I\"$work/include\""
  cmake --build $PSA --parallel 4 --target tfpsacrypto > $work/build.log || { tail $work/build.log; exit 1; }
fi
[[ -f $PSA/core/libtfpsacrypto.a ]] || { echo "PSA must contain core/libtfpsacrypto.a" >&2; exit 1; }
zsh $here/run.sh
export STATION_HOST=$work/host
zsh $here/host.sh $STATION_HOST

# The XCTest starts the mTLS server and imports the client identity in memory.
export ES2_DIR=$work/es2
mkdir $ES2_DIR
ln -s $here/es2plus.py $ES2_DIR/server.py
for role in s c; do
  if [[ $role == s ]]; then
    extensions=(-addext subjectAltName=IP:127.0.0.1 -addext extendedKeyUsage=serverAuth)
  else
    extensions=(-addext extendedKeyUsage=clientAuth)
  fi
  /usr/bin/openssl req -x509 -newkey rsa:2048 -sha256 -nodes -days 1 \
    -subj "/CN=Station bench $role" $extensions -keyout $ES2_DIR/$role.key -out $ES2_DIR/$role.pem
done
# The password is the fixed test input in StationTests.swift.
/usr/bin/openssl pkcs12 -export -inkey $ES2_DIR/c.key -in $ES2_DIR/c.pem -out $ES2_DIR/c.p12 -passout pass:bench
rm $ES2_DIR/c.key

# Compile production sources directly. Only the app's string lookup is stubbed.
package=$work/Mesh
module=$package/Sources/Mesh
mkdir -p $module $package/Tests/MeshTests
for dir in Bitchat Chain Core Dtn Gateway Links Share Station Talk; do
  ln -s $root/Features/StarMesh/$dir $module/$dir
done
ln -s $root/Tests/ChatTests/StationTests.swift $package/Tests/MeshTests/
cat > $module/Strings.swift <<'SWIFT'
import Foundation
func meshText(_ key: String) -> String { key }
func meshText(_ key: String, _ values: CVarArg...) -> String { String(format: key, arguments: values) }
SWIFT
cat > $package/Package.swift <<'SWIFT'
// swift-tools-version:6.0
import PackageDescription
let package = Package(name: "Mesh", platforms: [.macOS("27.0")], targets: [
    .target(name: "Mesh", exclude: [
        "Station/Room", "Station/StationDoor.swift", "Links/MeshTouch.swift",
        "Share/MeshCatalog.swift", "Share/MeshWallet.swift"
    ]),
    .testTarget(name: "MeshTests", dependencies: ["Mesh"])
], swiftLanguageModes: [.v5])
SWIFT

echo "Building and running the Station tests on macOS…"
swift test --package-path $package --disable-swift-testing --no-parallel > $work/result 2>&1 ||
  { cat $work/result; exit 1; }
sed -n '/^Test Suite/,$p' $work/result
# A missing host, filter or skipped fixture can otherwise look like success.
for testName in testOrdersMoveAndRevokeAtAProvisioningServer testOwnSettingsLibraryCopiesAndFirmware \
                testSettingsCopyRecoversItsFolderAndBlocksAnUnsafeUpdate; do
  grep -q "^Test Case .*StationBenchTests $testName.*passed" $work/result ||
    { echo "Station bench did not pass $testName." >&2; exit 1; }
done
grep -q '^Test Case .*StationTests test.*passed' $work/result &&
  ! grep -q '^Test Case .*skipped' $work/result || { echo "Incomplete Station test run." >&2; exit 1; }
