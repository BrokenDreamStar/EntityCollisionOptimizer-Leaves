#!/bin/zsh
# Builds multiple Leaves plugin versions (default: 26.1 26.2 26.3) in one run
# from their respective leaves-<mc> branches without switching the working tree.
#
# Native C++ code is identical across 26.1/26.2/26.3, so the host native library
# is compiled once and shared (alongside any prebuilt native/out/<platform>/ libraries).
#
# Usage:
#   zsh leaves/build-all.sh                   # build all versions with an available runtime
#   zsh leaves/build-all.sh 26.1 26.3         # build specific versions (fails if runtime missing)
#   VERSIONS="26.1,26.2,26.3" zsh leaves/build-all.sh
#
# Per-version runtime overrides (auto-probes $HOME/Minecraft/Leaves<mc>* and leaves/runtimes/ if unset):
#   SRV_26_1=<dir> or LEAVES_JAR_26_1=<jar>
#   SRV_26_2=<dir> or LEAVES_JAR_26_2=<jar>
#   SRV_26_3=<dir> or LEAVES_JAR_26_3=<jar>
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

EXPLICIT=0
if (( $# > 0 )); then
  TARGET_VERSIONS=("$@")
  EXPLICIT=1
elif [[ -n "${VERSIONS:-}" ]]; then
  TARGET_VERSIONS=(${=${VERSIONS//,/ }})
  EXPLICIT=1
else
  TARGET_VERSIONS=(26.1 26.2 26.3)
fi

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
  echo "=== [native] building host native once ($(uname -s)/$(uname -m)) ==="
  case "$(uname -s)/$(uname -m)" in
    Darwin/arm64)
      mkdir -p "$ROOT/native/out/macos-arm64"
      clang++ -std=c++20 -O3 -DNDEBUG -fPIC -fno-rtti -fomit-frame-pointer -pthread \
        -DAR_DARWIN -DAR_AARCH64 -mcpu=apple-m1 \
        -fvisibility=hidden -fvisibility-inlines-hidden -ffp-contract=off \
        -Wno-deprecated-declarations \
        -Inative/src -Inative/include \
        -dynamiclib \
        -o "$ROOT/native/out/macos-arm64/libEntityCollisionOptimizer.dylib" \
        "${NATIVE_SOURCES[@]}" \
        -Wl,-undefined,error -Wl,-dead_strip
      ;;
    Linux/x86_64)
      mkdir -p "$ROOT/native/out/linux-x64"
      clang++ -std=c++20 -O3 -DNDEBUG -fPIC -fno-rtti -fomit-frame-pointer -pthread \
        -DAR_LINUX -DAR_X64 -m64 -march=x86-64-v2 -mtune=generic \
        -fvisibility=hidden -fvisibility-inlines-hidden -ffp-contract=off \
        -Wno-deprecated-declarations \
        -Inative/src -Inative/include \
        -shared \
        -o "$ROOT/native/out/linux-x64/libEntityCollisionOptimizer.so" \
        "${NATIVE_SOURCES[@]}" \
        -static-libstdc++ -static-libgcc -Wl,--no-undefined -Wl,--gc-sections \
        -Wl,--version-script,native/version-script
      ;;
  esac
fi

WORK_ROOT="$ROOT/build/multi-work"
rm -rf "$WORK_ROOT" && mkdir -p "$WORK_ROOT" "$ROOT/dist"

built=()
skipped=()

for mc in "${TARGET_VERSIONS[@]}"; do
  branch="leaves-$mc"
  if ! git rev-parse --verify --quiet "refs/heads/$branch" >/dev/null; then
    if (( EXPLICIT )); then
      print -u2 "error: branch '$branch' does not exist"
      exit 1
    fi
    echo "=== [skip] $branch: branch does not exist ==="
    skipped+=("$mc (no branch $branch)")
    continue
  fi

  key="${mc//./_}"
  srv_var="SRV_${key}"
  jar_var="LEAVES_JAR_${key}"
  ver_srv="${(P)srv_var:-}"
  ver_jar="${(P)jar_var:-}"

  if [[ -z "$ver_srv" && -z "$ver_jar" ]]; then
    srv_candidates=("$HOME/Minecraft/Leaves${mc}".*(N/On) "$HOME/Minecraft/Leaves${mc}"(N/))
    ver_srv="${srv_candidates[1]:-}"
  fi
  if [[ -z "$ver_srv" && -z "$ver_jar" ]]; then
    jar_candidates=(
      "$ROOT/leaves/runtimes/leaves-${mc}".*.jar(NOn)
      "$ROOT/leaves/runtimes/leaves-${mc}.jar"(N)
      "$HOME/Minecraft/leaves-${mc}".*.jar(NOn)
      "$HOME/Minecraft/leaves-${mc}.jar"(N)
    )
    ver_jar="${jar_candidates[1]:-}"
  fi

  if [[ -z "$ver_srv" && -z "$ver_jar" ]]; then
    if (( EXPLICIT )); then
      print -u2 "error: no Leaves $mc runtime found; set ${srv_var}=<dir> or ${jar_var}=<leavesclip jar>"
      exit 1
    fi
    echo "=== [skip] $branch: no local Leaves $mc runtime (set ${srv_var}=<dir> or ${jar_var}=<jar>) ==="
    skipped+=("$mc (no local runtime)")
    continue
  fi

  echo "=== [build] $branch ==="
  tree_dir="$WORK_ROOT/$branch"
  mkdir -p "$tree_dir/native"
  git archive "refs/heads/$branch" | tar -x -C "$tree_dir"
  ln -s "$ROOT/native/out" "$tree_dir/native/out"

  SKIP_HOST_NATIVE=1 \
  SRV="$ver_srv" \
  LEAVES_JAR="$ver_jar" \
  BOOT_DIR="$ROOT/build/bootstrap-$mc" \
  OUT_DIR="$ROOT/dist" \
  zsh "$tree_dir/leaves/build-plugin.sh"

  built+=("$mc")
done

rm -rf "$WORK_ROOT"

echo ""
echo "=== summary ==="
if (( ${#built} )); then
  echo "built versions:   ${built[*]}"
fi
if (( ${#skipped} )); then
  echo "skipped versions: ${(j:, :)skipped}"
fi
if (( ! ${#built} )); then
  print -u2 "error: no versions were built"
  exit 1
fi
