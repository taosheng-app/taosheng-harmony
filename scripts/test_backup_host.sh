#!/usr/bin/env bash
# Run the shipped codecs against synthetic files. Passing a local checkout also
# runs Android's Kotlin reader and writer against its exported Room schema.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
work="$(mktemp -d "${TMPDIR:-/tmp}/taosheng-backup.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
export TAO_ZIP="$work/backup.node" TZ=Asia/Shanghai TMPDIR="$work"
inc="${NODE_INCLUDE:-$(node -p 'require("node:path").resolve(process.execPath, "../../include/node")')}"
[[ -r "$inc/node_api.h" ]] || { echo 'Set NODE_INCLUDE to the folder containing node_api.h' >&2; exit 1; }
case "$(uname -s)" in
  Darwin) link=(-bundle -undefined dynamic_lookup) ;;
  Linux) link=(-shared) ;;
  *) echo 'The native host test supports macOS and Linux.' >&2; exit 1 ;;
esac
"${CXX:-c++}" -std=c++17 -O2 -DTAO_HOST -I"$inc" -Wall -Wextra -Werror -fPIC "${link[@]}" \
  entry/src/main/cpp/backup/*.cpp -lz -o "$TAO_ZIP"
node --no-warnings --test tests/backup_{zip,roundtrip,restore,preview,settings,application,cloud}.mjs
if [[ "$#" == 0 ]]; then
  echo 'Host-only checks passed. Pass the Android checkout path to also run the Kotlin interop tests.'
  exit 0
fi
[[ "$#" == 1 && -d "$1/app/src" ]] || { echo "Usage: $0 [android-checkout]" >&2; exit 2; }
export ANDROID_SOURCE="$(cd "$1" && pwd -P)"
: "${JAVA_HOME:?Set JAVA_HOME to a JDK 21 installation}"
gradle="${GRADLE_USER_HOME:-$HOME/.gradle}"
cache="$gradle/caches/modules-2/files-2.1"
# Prefer pinned artifacts already cached by the Android build. Never fetch
# dependencies, execute Gradle tasks or change the user's Android checkout.
shopt -s nullglob
libs=("$gradle"/wrapper/dists/gradle-8.14.2-*/*/gradle-8.14.2/lib)
jdbc=("$cache"/org.xerial/sqlite-jdbc/3.41.2.2/*/sqlite-jdbc-3.41.2.2.jar)
json=("$cache"/org.json/json/20240303/*/json-20240303.jar)
lib="${KOTLIN_LIB:-${libs[0]:-}}"
sqlite="${SQLITE_JDBC:-${jdbc[0]:-}}"
org_json="${ORG_JSON:-${json[0]:-}}"
stdlib=("$lib"/kotlin-stdlib.jar "$lib"/kotlin-stdlib-[0-9]*.jar)
std=''
for jar in "${stdlib[@]}"; do
  if [[ -f "$jar" ]]; then std="$jar"; break; fi
done
if [[ -z "$std" || ! -f "$sqlite" || ! -f "$org_json" ]]; then
  echo 'Set KOTLIN_LIB, SQLITE_JDBC and ORG_JSON to local tools as described in docs/BACKUPS.md.' >&2
  exit 1
fi
cp_jars="$std:$sqlite:$org_json"
python3 -B tests/backup_android/prepare.py "$ANDROID_SOURCE" "$work"
extra=()
link=()
if [[ -f "$ANDROID_SOURCE/app/src/test/java/app/resound/link/AgentLink348Test.kt" ]]; then
  python3 -B tests/backup_android/link.py "$ANDROID_SOURCE" "$work"
  extra+=("$work/LinkReader.kt")
  link+=(tests/backup_android/link.mjs)
fi
"$JAVA_HOME/bin/java" -cp "$lib/*" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler \
  -no-stdlib -no-reflect -classpath "$cp_jars" -d "$work/bridge.jar" "$work/Bridge.kt" "$work/Base64.kt" ${extra[@]+"${extra[@]}"}
export INTEROP_CLASSPATH="$work/bridge.jar:$cp_jars"
node --no-warnings --test tests/backup_android/interop.mjs ${link[@]+"${link[@]}"}
