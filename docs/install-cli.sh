#!/usr/bin/env bash
# Solar CLI 설치·업데이트(macOS·Linux): 릴리스의 solar·solar-agent-server를 gh로 받아 체크섬을 확인하고
# 같은 폴더에 둔다 — CLI는 로컬 모드에서 자기 옆의 서버를 띄운다. 다시 실행하면 새 버전으로 바꾼다.
set -euo pipefail

REPO="UpstageAI/solar-works"

usage() {
  cat <<'USAGE'
사용법: install-solar-cli.sh [버전] [옵션]

  버전               릴리스 버전(예: 0.21.0). 생략하면 최신 릴리스.
  --bin-dir <dir>    설치 위치(기본 ~/.local/bin)
  --force            같은 버전이어도 다시 설치한다
USAGE
}

die() { echo "$*" >&2; exit 1; }

sha256() {
  if command -v sha256sum >/dev/null; then sha256sum "$1" | awk '{print $1}';
  else shasum -a 256 "$1" | awk '{print $1}'; fi
}

# 파이프(curl | bash)로 받다 끊겨도 일부만 실행되지 않게, 끝까지 받은 뒤에 main을 부른다.
main() {
  version="${SOLAR_CLI_VERSION:-latest}"
  bin_dir="${SOLAR_CLI_BIN_DIR:-$HOME/.local/bin}"
  force=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --bin-dir) bin_dir="${2:?--bin-dir 뒤에 경로가 필요하다}"; shift ;;
      --force) force=1 ;;
      -h | --help) usage; exit 0 ;;
      -*) echo "알 수 없는 옵션: $1" >&2; usage >&2; exit 1 ;;
      *) version="${1#v}" ;;
    esac
    shift
  done

  case "$(uname -s)" in
    Darwin) os="mac" ;;
    Linux) os="linux" ;;
    *) die "macOS·Linux 전용 스크립트다 — Windows는 PowerShell에서: irm https://release.solarwork.dev/install-cli.ps1 | iex" ;;
  esac
  case "$(uname -m)" in
    arm64 | aarch64) platform="$os-arm64" ;;
    x86_64 | amd64) platform="$os-x64" ;;
    *) die "지원하지 않는 아키텍처: $(uname -m)" ;;
  esac

  command -v gh >/dev/null || die "gh CLI가 필요하다 — https://cli.github.com 설치 후 gh auth login"
  # --active: 쓰지 않는 다른 계정의 토큰이 깨져도 통과한다(gh 2.40 미만은 플래그가 없다).
  { gh auth status --active || gh auth status; } >/dev/null 2>&1 || die "gh 로그인이 필요하다 — gh auth login"
  if [[ $version == "latest" ]]; then
    # 이 플랫폼 CLI·서버가 모두 올라온 가장 최신 정식 릴리스.
    pick='map(select((.draft or .prerelease) | not) | (.tag_name | ltrimstr("v")) as $v
      | select([.assets[].name] | index("solar-cli-\($v)-PLATFORM.tar.gz") and index("solar-agent-server-\($v)-PLATFORM.tar.gz")))
      | .[0].tag_name // empty'
    version="$(gh api "repos/$REPO/releases?per_page=20" --jq "${pick//PLATFORM/$platform}")" \
      || die "$REPO 릴리스 목록 조회 실패"
    version="${version#v}"
    [[ -n $version ]] || die "$REPO 에 $platform 용 CLI가 있는 정식 릴리스가 없다"
  fi

  installed="$("$bin_dir/solar" --version 2>/dev/null | awk '{print $2}' || true)"
  if [[ $installed == "$version" && -x $bin_dir/solar-agent-server ]] && (( ! force )); then
    echo "solar $version 이미 설치됨: $bin_dir/solar (다시 설치: --force)"
    return
  fi

  tmp="$(mktemp -d)"
  staged=""
  trap 'rm -rf "$tmp" ${staged:+"$staged"}' EXIT
  assets=("solar-cli-$version-$platform.tar.gz" "solar-agent-server-$version-$platform.tar.gz")
  echo "내려받는 중: $REPO v$version ($platform)"
  gh release download "v$version" -R "$REPO" -p "${assets[0]}" -p "${assets[1]}" -p "SHA256SUMS" -D "$tmp" || {
    echo "자산을 받지 못했다. v$version 의 CLI 자산:" >&2
    gh release view "v$version" -R "$REPO" --json assets --jq '.assets[].name | select(startswith("solar-cli-"))' >&2 || true
    exit 1
  }
  for asset in "${assets[@]}"; do
    [[ -f $tmp/$asset ]] || die "$asset 이 릴리스에 없다 — 이 플랫폼($platform)용 CLI가 없는 릴리스다"
    expected="$(grep -E "[[:space:]]\*?\.?/?${asset}\$" "$tmp/SHA256SUMS" | awk '{print $1}' | head -1)"
    [[ -n $expected ]] || die "SHA256SUMS에 $asset 항목이 없다"
    got="$(sha256 "$tmp/$asset")"
    [[ $got == "$expected" ]] || die "체크섬 불일치($asset): 기대 $expected, 실제 $got"
    tar -xzf "$tmp/$asset" -C "$tmp"
  done

  mkdir -p "$bin_dir"
  [[ -w $bin_dir ]] || die "$bin_dir 에 쓸 수 없다 — --bin-dir 로 다른 위치를 고른다"
  # 같은 폴더에 펼친 뒤 rename으로 바꾼다: 실행 중인 이전 바이너리는 그대로 끝까지 돈다.
  for name in solar-agent-server solar; do
    staged="$bin_dir/.$name.new-$$"
    cp "$tmp/$name" "$staged"
    chmod 755 "$staged"
    if [[ $os == "mac" ]]; then xattr -d com.apple.quarantine "$staged" 2>/dev/null || true; fi
    mv -f "$staged" "$bin_dir/$name"
  done
  echo "설치됨: $bin_dir/solar ($("$bin_dir/solar" --version))"

  case ":$PATH:" in
    *":$bin_dir:"*) ;;
    *) echo "PATH에 $bin_dir 이 없다 — 셸 설정에 추가한다: export PATH=\"$bin_dir:\$PATH\"" ;;
  esac
  command -v rg >/dev/null || echo "ripgrep(rg)이 없으면 에이전트의 파일 검색(grep·glob)이 실패한다 — brew install ripgrep 또는 apt install ripgrep"
  echo "시작: solar   (로그인: solar login, 업데이트: 설치 명령을 다시 실행)"
}

main "$@"
