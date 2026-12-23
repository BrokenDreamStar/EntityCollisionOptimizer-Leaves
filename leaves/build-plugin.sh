#!/bin/zsh
# Builds dist/EntityCollisionOptimizer-Leaves-<mod_version>.jar
#   - mojmap classes compiled against the Leaves runtime (no Fabric remap)
#   - every native library found under native/out/<platform>/, compiling the host platform
#     unless SKIP_HOST_NATIVE=1
#   - leaves-plugin.json descriptor (version & api-version from gradle.properties) + both mixin configs
#
# Classpath sources:
#   SRV=<server dir>   reuse an installed Leaves server (auto-probes $HOME/Minecraft/Leaves<mc>*)
#   LEAVES_JAR=<jar>   no server install: bootstrap from a leavesclip launcher jar; the
#                      launcher also supplies the compile-time mixin/MixinExtras classes
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# The plugin descriptor reports the upstream mod version and target Minecraft series.
UPSTREAM_VERSION="$(sed -nE 's/^mod_version=(.*)$/\1/p' gradle.properties | tr -d '\r' | head -1)"
MC_VERSION="$(sed -nE 's/^minecraft_version=(.*)$/\1/p' gradle.properties | tr -d '\r' | head -1)"
if [[ -z "$UPSTREAM_VERSION" || -z "$MC_VERSION" ]]; then
  print -u2 "error: mod_version or minecraft_version not found in gradle.properties"
  exit 1
fi

SRV="${SRV:-}"
LEAVES_JAR="${LEAVES_JAR:-}"
if [[ -z "$SRV" && -z "$LEAVES_JAR" ]]; then
  srv_candidates=("$HOME/Minecraft/Leaves${MC_VERSION}".*(N/On) "$HOME/Minecraft/Leaves${MC_VERSION}"(N/))
  SRV="${srv_candidates[1]:-}"
fi
if [[ -z "$SRV" && -z "$LEAVES_JAR" ]]; then
  jar_candidates=(
    "$ROOT/leaves/runtimes/leaves-${MC_VERSION}".*.jar(NOn)
    "$ROOT/leaves/runtimes/leaves-${MC_VERSION}.jar"(N)
    "$HOME/Minecraft/leaves-${MC_VERSION}".*.jar(NOn)
    "$HOME/Minecraft/leaves-${MC_VERSION}.jar"(N)
  )
  LEAVES_JAR="${jar_candidates[1]:-}"
fi

BOOT="${BOOT_DIR:-$ROOT/build/bootstrap-$MC_VERSION}"
OUT_DIR="${OUT_DIR:-$ROOT/dist}"

LAUNCHER="$LEAVES_JAR"
if [[ -z "$LAUNCHER" && -n "$SRV" && -d "$SRV" ]]; then
  launchers=("$SRV"/leaves-*.jar(N))
  LAUNCHER="${launchers[1]:-}"
fi
if [[ -z "$LAUNCHER" ]]; then
  print -u2 "error: no Leaves $MC_VERSION runtime found; set SRV=<Leaves server dir> or LEAVES_JAR=<leavesclip launcher jar>"
  exit 1
fi

MOJMAP=""
LIBS=""
if [[ -n "$SRV" && -d "$SRV/libraries" ]]; then
  mojmaps=("$SRV"/versions/*/*.jar(N))
  MOJMAP="${mojmaps[1]:-}"
  LIBS="$SRV/libraries"
fi
if [[ -z "$MOJMAP" || -z "$LIBS" ]]; then
  mojmaps=("$BOOT/server"/versions/*/*.jar(N))
  MOJMAP="${mojmaps[1]:-}"
  LIBS="$BOOT/server/libraries"
  if [[ -z "$MOJMAP" || ! -d "$LIBS" ]]; then
    echo "> bootstrapping the Leaves $MC_VERSION runtime (downloads vanilla, needs network)"
    mkdir -p "$BOOT/server"
    ( cd "$BOOT/server" && java -Dleavesclip.patchonly=true -jar "$LAUNCHER" --nogui )
    mojmaps=("$BOOT/server"/versions/*/*.jar(N))
    MOJMAP="${mojmaps[1]:-}"
    LIBS="$BOOT/server/libraries"
  fi
fi
echo "> version:     $UPSTREAM_VERSION (mc $MC_VERSION)"
echo "> runtime jar: $MOJMAP"
echo "> libraries:   $LIBS"

CP="$MOJMAP:$LAUNCHER:$(find "$LIBS" -name '*.jar' | tr '\n' ':')"

echo "> compiling java (release 25)"
rm -rf build/plugin-classes && mkdir -p build/plugin-classes
# Exclude Fabric entry point, Lithium adaptor, and unused vanilla EntitySectionStorage helpers.
javac --release 25 -encoding UTF-8 -nowarn -cp "$CP" -d build/plugin-classes \
  $(find src/main/java -name '*.java' \
    ! -name 'EntityCollisionOptimizer.java' \
    ! -name 'TypedEntityQueries.java' \
    ! -name 'EntitySectionAccessor.java' \
    ! -path '*/adaptors/lithium/*') \
  $(find leaves/java -name '*.java')

NATIVE_SOURCES=(
  native/src/native_error.cpp
  native/src/state/context_api.cpp
  native/src/state/index_updates.cpp
  native/src/state/persistent_index.cpp
  native/src/spatial/spatial_index.cpp
  native/src/spatial/section_index.cpp
  native/src/query/collision_rules.cpp
  native/src/query/query_api.cpp
  native/src/motion/push_run.cpp
)

if [[ "${SKIP_HOST_NATIVE:-0}" != "1" ]]; then
  echo "> building native for the host ($(uname -s)/$(uname -m))"
  case "$(uname -s)/$(uname -m)" in
    Darwin/arm64)
      mkdir -p native/out/macos-arm64
      clang++ -std=c++20 -O3 -DNDEBUG -fPIC -fno-rtti -fomit-frame-pointer -pthread \
        -DAR_DARWIN -DAR_AARCH64 -mcpu=apple-m1 \
        -fvisibility=hidden -fvisibility-inlines-hidden -ffp-contract=off \
        -Wno-deprecated-declarations \
        -Inative/src -Inative/include \
        -dynamiclib \
        -o native/out/macos-arm64/libEntityCollisionOptimizer.dylib \
        "${NATIVE_SOURCES[@]}" \
        -Wl,-undefined,error -Wl,-dead_strip
      ;;
    Linux/x86_64)
      mkdir -p native/out/linux-x64
      clang++ -std=c++20 -O3 -DNDEBUG -fPIC -fno-rtti -fomit-frame-pointer -pthread \
        -DAR_LINUX -DAR_X64 -m64 -march=x86-64-v2 -mtune=generic \
        -fvisibility=hidden -fvisibility-inlines-hidden -ffp-contract=off \
        -Wno-deprecated-declarations \
        -Inative/src -Inative/include \
        -shared \
        -o native/out/linux-x64/libEntityCollisionOptimizer.so \
        "${NATIVE_SOURCES[@]}" \
        -static-libstdc++ -static-libgcc -Wl,--no-undefined -Wl,--gc-sections \
        -Wl,--version-script,native/version-script
      ;;
    *)
      echo "  host platform is not compiled here; packaging the prebuilt libraries already under native/out/"
      ;;
  esac
else
  echo "> reusing prebuilt native libraries under native/out/"
fi

echo "> packaging"
STAGE=build/plugin-stage
rm -rf "$STAGE" && mkdir -p "$STAGE"
cp -r build/plugin-classes/* "$STAGE/"
cp src/main/resources/entity_collision_optimizer.mixins.json "$STAGE/"
cp leaves/resources/leaves_bootstrap.mixins.json "$STAGE/"
sed -E \
  -e "s/(\"version\"[[:space:]]*:[[:space:]]*\")[^\"]*(\")/\1$UPSTREAM_VERSION\2/" \
  -e "s/(\"api-version\"[[:space:]]*:[[:space:]]*\")[^\"]*(\")/\1$MC_VERSION\2/" \
  leaves/resources/leaves-plugin.json > "$STAGE/leaves-plugin.json"

packaged=0
for dir in native/out/*(/N); do
  platform="${dir:t}"
  libs=("$dir"/*.dylib(N) "$dir"/*.so(N) "$dir"/*.dll(N))
  (( ${#libs} )) || continue
  mkdir -p "$STAGE/org/edtp/entitycollisionoptimizer/natives/$platform"
  cp "${libs[@]}" "$STAGE/org/edtp/entitycollisionoptimizer/natives/$platform/"
  echo "  + natives/$platform/${libs:t}"
  packaged=1
done
if (( ! packaged )); then
  print -u2 "error: no native libraries under native/out/; build one platform or provide prebuilt dirs"
  exit 1
fi

mkdir -p "$OUT_DIR"
JAR_NAME="EntityCollisionOptimizer-Leaves-$UPSTREAM_VERSION.jar"
jar cf "$OUT_DIR/$JAR_NAME" -C "$STAGE" .
echo "> done: $OUT_DIR/$JAR_NAME ($(du -h "$OUT_DIR/$JAR_NAME" | cut -f1))"
