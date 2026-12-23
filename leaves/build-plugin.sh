#!/bin/zsh
# Builds dist/EntityCollisionOptimizer-Leaves-<mod_version>.jar
#   - mojmap classes compiled against the official Paper runtime + Maven Mixin/ASM (no Fabric remap)
#   - every native library found under native/out/<platform>/, compiling the host platform
#     unless SKIP_HOST_NATIVE=1
#   - leaves-plugin.json descriptor (version & api-version from gradle.properties) + both mixin configs
#
# Classpath sources (optional overrides; defaults to auto-downloading Paper + Maven Mixin):
#   SRV=<server dir>         reuse an existing Paper/Leaves server directory
#   SERVER_JAR=<jar>         bootstrap from a specific paperclip/leavesclip launcher jar
#                            (LEAVES_JAR is also accepted as an alias)
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

UPSTREAM_VERSION="$(sed -nE 's/^mod_version=(.*)$/\1/p' gradle.properties | tr -d '\r' | head -1)"
MC_VERSION="$(sed -nE 's/^minecraft_version=(.*)$/\1/p' gradle.properties | tr -d '\r' | head -1)"
if [[ -z "$UPSTREAM_VERSION" || -z "$MC_VERSION" ]]; then
  print -u2 "error: mod_version or minecraft_version not found in gradle.properties"
  exit 1
fi

SRV="${SRV:-}"
LAUNCHER="${SERVER_JAR:-${LEAVES_JAR:-}}"
BOOT="${BOOT_DIR:-$ROOT/build/bootstrap-paper-$MC_VERSION}"
DEPS_DIR="${COMPILE_DEPS_DIR:-$ROOT/build/compile-deps}"
OUT_DIR="${OUT_DIR:-$ROOT/dist}"

# Fetch compile-time Mixin, MixinExtras and ASM jars from Maven (cached across builds).
mkdir -p "$DEPS_DIR"
typeset -A MAVEN_JARS=(
  "mixin-0.8.7.jar"              "https://repo.spongepowered.org/maven/org/spongepowered/mixin/0.8.7/mixin-0.8.7.jar"
  "mixinextras-common-0.5.5.jar" "https://repo1.maven.org/maven2/io/github/llamalad7/mixinextras-common/0.5.5/mixinextras-common-0.5.5.jar"
  "asm-9.11.1.jar"               "https://repo1.maven.org/maven2/org/ow2/asm/asm/9.11.1/asm-9.11.1.jar"
  "asm-tree-9.11.1.jar"          "https://repo1.maven.org/maven2/org/ow2/asm/asm-tree/9.11.1/asm-tree-9.11.1.jar"
  "asm-commons-9.11.1.jar"       "https://repo1.maven.org/maven2/org/ow2/asm/asm-commons/9.11.1/asm-commons-9.11.1.jar"
)
for jar_file url in "${(@kv)MAVEN_JARS}"; do
  if [[ ! -s "$DEPS_DIR/$jar_file" ]]; then
    echo "> downloading compile dependency $jar_file"
    curl -fsSL --retry 3 -o "$DEPS_DIR/$jar_file.tmp" "$url"
    mv "$DEPS_DIR/$jar_file.tmp" "$DEPS_DIR/$jar_file"
  fi
done

MOJMAP=""
LIBS=""
if [[ -n "$SRV" && -d "$SRV/libraries" ]]; then
  mojmaps=("$SRV"/versions/*/*.jar(N))
  MOJMAP="${mojmaps[1]:-}"
  LIBS="$SRV/libraries"
  if [[ -z "$LAUNCHER" ]]; then
    launchers=("$SRV"/leaves-*.jar(N) "$SRV"/paper-*.jar(N))
    LAUNCHER="${launchers[1]:-}"
  fi
fi

if [[ -z "$MOJMAP" || -z "$LIBS" ]]; then
  mojmaps=("$BOOT/server"/versions/*/*.jar(N))
  MOJMAP="${mojmaps[1]:-}"
  LIBS="$BOOT/server/libraries"
  if [[ -z "$MOJMAP" || ! -d "$LIBS" ]]; then
    mkdir -p "$BOOT/server"
    if [[ -z "$LAUNCHER" ]]; then
      LAUNCHER="$BOOT/paperclip.jar"
      if [[ ! -s "$LAUNCHER" ]]; then
        echo "> fetching latest official Paper $MC_VERSION core from PaperMC Fill v3 API"
        MC_TARGET="$MC_VERSION" OUT_JAR="$LAUNCHER" python3 - <<'PY'
import hashlib, json, os, subprocess, sys

mc = os.environ["MC_TARGET"]
out_jar = os.environ["OUT_JAR"]
ua = "EntityCollisionOptimizer-Leaves-Build/1.0"

def get_json(url):
    raw = subprocess.check_output(["curl", "-fsSL", "--retry", "3", "-A", ua, url], text=True)
    return json.loads(raw)

proj = get_json("https://fill.papermc.io/v3/projects/paper")
versions_map = proj.get("versions", {})

paper_ver = None
if mc in versions_map:
    candidates = versions_map[mc]
    stable = [v for v in candidates if "-" not in v]
    paper_ver = (stable or candidates)[0]
else:
    for group_list in versions_map.values():
        if mc in group_list:
            paper_ver = mc
            break

if not paper_ver:
    sys.exit(f"error: no Paper version found for Minecraft {mc}")

build = get_json(f"https://fill.papermc.io/v3/projects/paper/versions/{paper_ver}/builds/latest")
dl = build["downloads"]["server:default"]
url = dl["url"]
expected_sha256 = dl["checksums"]["sha256"]
print(f"  resolved Paper {paper_ver} build #{build['id']} ({dl['name']})")

tmp_jar = out_jar + ".tmp"
subprocess.check_call(["curl", "-fsSL", "--retry", "3", "-A", ua, "-o", tmp_jar, url])

h = hashlib.sha256()
with open(tmp_jar, "rb") as fh:
    while chunk := fh.read(1024 * 256):
        h.update(chunk)

if h.hexdigest().lower() != expected_sha256.lower():
    os.remove(tmp_jar)
    sys.exit(f"error: sha256 mismatch for {dl['name']}")

os.replace(tmp_jar, out_jar)
PY
      fi
    fi

    echo "> bootstrapping Paper/Mojang $MC_VERSION runtime (patchonly)"
    ( cd "$BOOT/server" && java -Dpaperclip.patchonly=true -Dleavesclip.patchonly=true -jar "$LAUNCHER" --nogui )
    mojmaps=("$BOOT/server"/versions/*/*.jar(N))
    MOJMAP="${mojmaps[1]:-}"
    LIBS="$BOOT/server/libraries"
  fi
fi

if [[ -z "$MOJMAP" || ! -d "$LIBS" ]]; then
  print -u2 "error: failed to locate patched mojmap jar or libraries for Minecraft $MC_VERSION"
  exit 1
fi

echo "> version:      $UPSTREAM_VERSION (mc $MC_VERSION)"
echo "> runtime jar:  $MOJMAP"
echo "> libraries:    $LIBS"
echo "> mixin/asm:    $DEPS_DIR"

CP="$MOJMAP:${LAUNCHER:+$LAUNCHER:}$(find "$DEPS_DIR" "$LIBS" -name '*.jar' | tr '\n' ':')"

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
      clang++ -target arm64-apple-macos11 -std=c++20 -O3 -DNDEBUG -fPIC -fno-rtti -fomit-frame-pointer -pthread \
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
