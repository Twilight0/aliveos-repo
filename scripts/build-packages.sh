#!/usr/bin/env bash

# Exit on errors
set -e

# Optimize makepkg to compile on all available CPU cores
export MAKEFLAGS="-j$(nproc)"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"
BUILD_DIR="$REPO_DIR/build"
OUTPUT_DIR="$REPO_DIR/x86_64"

# Define packages to build in precise dependency order
# Format: "local|NAME|" or "aur|AUR_NAME|TARGET_NAME" or "upstream|REPO_URL|TARGET_NAME|TAG" or "release|OWNER/REPO|TARGET_NAME|TAG"
# Using | as delimiter to avoid conflicts with https:// URLs
PACKAGES=(
  "aur|linux-xanmod-lts-linux-bin-x64v2|"
  "aur|xlibre-xserver|"
  "local|nouveau-xanmod-lts-x64v2|"
  "aur|nouveau-dkms|"
  "local|nouveau-utils|"
  "release|Twilight0/mesa-aliveos|mesa-aliveos|"
  "release|Twilight0/vulkan-nouveau-aliveos|vulkan-nouveau-aliveos|"
  "local|dell-xps-brightness-xanmod-lts-x64v2|"
  "aur|dell-xps-brightness-dkms|"
  "local|nvidia-390xx-utils|"
  "local|nvidia-390xx-xanmod-lts-x64v2|"
  "aur|lib32-nvidia-390xx-utils|"
  "aur|nvidia-390xx-settings|"
  "aur|xlibre-input-libinput|"
  "aur|xlibre-video-amdgpu|"
  "aur|xlibre-video-ati|"
  "aur|xlibre-video-intel|"
  "aur|xlibre-video-nouveau|"
  "aur|xlibre-video-vesa|"
  "aur|xlibre-video-fbdev|"
  "local|zenity-gtk3|"
  "aur|xdg-desktop-portal-aliveos|"
  "aur|nerd-dictation-git|nerd-dictation"
  # Piper neural TTS: Greek voices.
  # The engine is NOT built here - chaotic-aur ships piper-tts-git, which
  # provides 'piper-tts', so --syncdeps resolves it from there.
  # piper-voices-common IS built because chaotic-aur still carries the older
  # 1.0.0-7, which installs piper-generic.conf; the voice package's install
  # hook appends its voices to piper-tts-generic.conf, a name only the AUR
  # version (1.0.1-2) provides. Building it also shadows the older one.
  "aur|piper-voices-common|"
  "aur|piper-voices-el-gr|"
  "upstream|https://github.com/Twilight0/aliveos-assets.git|aliveos-assets|"
  "aur|grub-silent|"
  "local|valuate|"
  "local|9router-go|"
  "aur|muse-code-bin|"
  "aur|agentty-bin|"
  "upstream|https://github.com/Twilight0/Skript.git|skript|"
  "upstream|https://github.com/Twilight0/respite.git|respite|"
  "aur|graphite-gtk-theme-git|"
  "aur|tela-icon-theme|"
  "aur|sdb-bin|"
  "aur|tizen-cli|"
  "aur|mcp-kodi|"
  "aur|blender-3.6-lts-bin|blender-3.6-lts"
  "aur|blender-4.5-lts-bin|blender-4.5-lts"
  "local|ffmpeg7.1|"
  "aur|httptoolkit|"
  "upstream|https://github.com/Twilight0/xconnect.git|xconnect|"
  "upstream|https://github.com/Twilight0/polkit-aliveos.git|polkit-aliveos|"
  "local|chuwi-hibox-firmware|"
  "aur|yt-tui|"
  "aur|radio-tui|"
  # Sony Sixaxis (PS3 controller) pairing tools. The upstream repo carries a
  # PKGBUILD, so it builds from source like the other upstream packages here.
  # Master, not the v0.2.0 tag: that tag's PKGBUILD still says pkgver=0.1.0
  # and sources the 0.1.0 tarball, so pinning it would build the old code
  # without the Bluetooth listing. The GTK front end needs xapp and gtk3;
  # the ncurses front end (sixaxis-tui) is what the control center launches.
  "upstream|https://github.com/Twilight0/sixaxis-tools.git|sixaxis-tools|"
)

echo "=== AliveOS Package Repository Builder ==="
mkdir -p "$BUILD_DIR"
mkdir -p "$OUTPUT_DIR"

# Clean previous builds in build directory
rm -rf "$BUILD_DIR"/*

# Security scan function: check PKGBUILD for malicious patterns
scan_pkgbuild() {
  local pkgbuild="$1"
  local pkg_name="$2"
  local issues=0

  if [ ! -f "$pkgbuild" ]; then
    echo "  WARNING: PKGBUILD not found at $pkgbuild"
    return 1
  fi

  echo "  Scanning PKGBUILD for security issues..."

  # Scan only the code, not the comments: upstream PKGBUILDs carry all
  # sorts of harmless text in comments (an encoded email address, a note
  # about a base64 line, ...) that would otherwise trip the rules below.
  local code
  code="$(sed 's/#.*$//' "$pkgbuild")"

  # Check for known malicious npm packages (Atomic Arch attack)
  if grep -qi "atomic-lockfile\|js-digest" <<<"$code"; then
    echo "  CRITICAL: Known malicious npm package detected (atomic-lockfile/js-digest)"
    issues=$((issues + 1))
  fi

  # Check for npm install in non-JavaScript packages
  if grep -qi "npm install\|npm i " <<<"$code"; then
    # Allow if the package name suggests it's a JS/Node project, or if its
    # dependencies show it actually is one (nodejs, npm, electron, ...).
    if ! echo "$pkg_name" | grep -qi "node\|npm\|js\|javascript" &&
       ! grep -qiE "(depends|makedepends)=.*\b(nodejs|npm|electron)\b" <<<"$code"; then
      echo "  WARNING: npm install found in non-JavaScript package"
      issues=$((issues + 1))
    fi
  fi

  # Check for suspicious download patterns
  if grep -qiE "curl.*\|.*sh|wget.*\|.*sh|bash.*-c.*curl\|bash.*-c.*wget" <<<"$code"; then
    echo "  WARNING: Suspicious curl/wget pipe to shell detected"
    issues=$((issues + 1))
  fi

  # Check for base64 decode (common obfuscation)
  if grep -qi "base64.*-d\|base64.*--decode" <<<"$code"; then
    echo "  WARNING: base64 decode detected (possible obfuscation)"
    issues=$((issues + 1))
  fi

  # Check for encoded executables
  if grep -qiE "echo.*\\\\x[0-9a-f]{2}.*>.*\.sh\|printf.*\\\\x[0-9a-f]{2}" <<<"$code"; then
    echo "  WARNING: Encoded executable content detected"
    issues=$((issues + 1))
  fi

  # Check for /dev/tcp (reverse shell indicator)
  if grep -qi "/dev/tcp/" <<<"$code"; then
    echo "  CRITICAL: /dev/tcp detected (possible reverse shell)"
    issues=$((issues + 1))
  fi

  # Check for recent maintainer email changes (heuristic)
  if grep -qiE " Maintainer.*<.*@.*>" "$pkgbuild"; then
    echo "  INFO: Maintainer field found — verify it matches AUR records"
  fi

  # Check for post_install/post_upgrade hooks with suspicious content
  if grep -qiE "post_install|post_upgrade" "$pkgbuild"; then
    local hooks
    hooks=$(grep -A5 -E "post_install|post_upgrade" "$pkgbuild" | grep -iE "curl|wget|exec|eval|nc |ncat |python.*-c|perl.*-e")
    if [ -n "$hooks" ]; then
      echo "  WARNING: Suspicious content in post_install/post_upgrade hook"
      issues=$((issues + 1))
    fi
  fi

  # Check for systemd service installation (potential persistence)
  if grep -qiE "\.service.*install|install.*\.service" "$pkgbuild"; then
    echo "  INFO: Systemd service installation detected — verify legitimacy"
  fi

  # Check for polkit rules (privilege escalation)
  if grep -qiE "polkit.*\.rules|pkla.*\.pkla" "$pkgbuild"; then
    echo "  INFO: Polkit rules detected — verify no privilege escalation"
  fi

  if [ "$issues" -gt 0 ]; then
    echo "  SCAN RESULT: $issues issue(s) found in $pkg_name PKGBUILD"
    return 1
  else
    echo "  SCAN RESULT: No issues detected"
    return 0
  fi
}

# Import any validpgpkeys declared in PKGBUILD into the builder's GPG keyring
import_validpgpkeys() {
  local keys
  keys=$(makepkg --printsrcinfo 2>/dev/null | awk -F' = ' '/^\tvalidpgpkeys = /{print $2}')
  [ -z "$keys" ] && return 0

  local key keyfile ks
  for key in $keys; do
    if gpg --list-keys "$key" >/dev/null 2>&1; then
      continue
    fi
    keyfile="keys/pgp/${key}.asc"
    if [ -f "$keyfile" ]; then
      echo "Importing local PGP key: $keyfile"
      gpg --batch --import "$keyfile" && continue
    fi
    echo "Importing PGP key $key from keyserver..."
    for ks in hkps://keyserver.ubuntu.com hkps://keys.openpgp.org hkps://pgp.mit.edu; do
      if gpg --batch --keyserver "$ks" --recv-keys "$key" 2>/dev/null; then
        echo "  Imported $key from $ks"
        break
      fi
    done
  done
}

# Import PGP keys and run makepkg (hardened against flaky/stalled SourceForge mirrors)
run_makepkg_hardened() {
  local pkg="${1:-}"
  import_validpgpkeys
  if [[ "$pkg" == "linux-xanmod-lts-linux-bin-x64v2" ]]; then
    local sf_dlagent='https::/usr/bin/curl -qgqb "" -fL --retry 5 --retry-delay 5 --speed-time 30 --speed-limit 50000 -o %o %u'
    local dl_ok=0 attempt
    for attempt in 1 2 3; do
      echo "Verifying/downloading $pkg sources (attempt $attempt/3)..."
      if DLAGENTS=("$sf_dlagent") makepkg --verifysource --noconfirm; then
        dl_ok=1
        break
      fi
      rm -f ./*.deb ./*.deb.part
      sleep 5
    done
    if [[ "$dl_ok" -ne 1 ]]; then
      echo "ERROR: Failed to fetch/verify $pkg sources after 3 attempts."
      return 1
    fi
  fi
  makepkg --syncdeps --noconfirm --nocheck --clean
}

# Build all packages sequentially
for item in "${PACKAGES[@]}"; do
  IFS='|' read -r type pkg_name target_name <<< "$item"

  # Keep pacman sync databases updated to prevent 404s on rotated upstream dependencies
  sudo pacman -Sy --noconfirm 2>/dev/null || pacman -Sy --noconfirm 2>/dev/null || true
  
  if [ "$type" == "local" ]; then
    echo ""
    echo "----------------------------------------"
    echo "Building local package: $pkg_name"
    echo "----------------------------------------"
    
    cd "$REPO_DIR/packages/$pkg_name"
    
    # Kernel-aware auto-increment for prebuilt kernel module packages
    if [[ "$pkg_name" == *-cachyos-lts-v2 || "$pkg_name" == *-xanmod-lts-x64v2 ]]; then
      local_prev_db="/tmp/aliveos-repo-prev.db.tar.gz"
      if [ ! -f "$local_prev_db" ]; then
        echo "Fetching current repository database from GitHub release..."
        curl -fsSL "https://github.com/Twilight0/aliveos-repo/releases/download/latest/aliveos-repo.db" -o "$local_prev_db" 2>/dev/null || true
      fi

      if [ -f "$local_prev_db" ] && [ -s "$local_prev_db" ]; then
        if [[ "$pkg_name" == *-xanmod-lts-x64v2 ]]; then
          prev_kernel="$(tar -ztf "$local_prev_db" 2>/dev/null | grep -E '^linux-xanmod-lts-linux-bin-x64v2-[0-9]' | head -n1 | sed 's|^linux-xanmod-lts-linux-bin-x64v2-||; s|/$||')"
          curr_kernel="$(pacman -Q linux-xanmod-lts-linux-bin-x64v2 2>/dev/null | awk '{print $2}')"
        else
          prev_kernel="$(tar -ztf "$local_prev_db" 2>/dev/null | grep -E '^linux-cachyos-lts-v2-[0-9]' | head -n1 | sed 's|^linux-cachyos-lts-v2-||; s|/$||')"
          curr_kernel="$(pacman -Q linux-cachyos-lts-v2 2>/dev/null | awk '{print $2}')"
        fi
        prev_pkg_entry="$(tar -ztf "$local_prev_db" 2>/dev/null | grep -E "^${pkg_name}-[0-9]" | head -n1 | sed "s|^${pkg_name}-||; s|/$||")"
        curr_pkgver="$(grep -E '^pkgver=' PKGBUILD | cut -d= -f2 | tr -d "'\"")"
        git_pkgrel="$(grep -E '^pkgrel=' PKGBUILD | cut -d= -f2 | tr -d "'\"")"

        if [ -n "$prev_pkg_entry" ]; then
          prev_pkgver="${prev_pkg_entry%-*}"
          prev_pkgrel="${prev_pkg_entry##*-}"

          if [ "$curr_pkgver" != "$prev_pkgver" ]; then
            # Upstream/driver version changed -> reset pkgrel to 1
            echo "  [Auto-pkgrel] Driver version changed ($prev_pkgver -> $curr_pkgver). Resetting pkgrel to 1."
            target_pkgrel=1
          elif [ -n "$curr_kernel" ] && [ -n "$prev_kernel" ] && [ "$curr_kernel" != "$prev_kernel" ]; then
            # Kernel updated with same driver version -> increment pkgrel
            target_pkgrel=$((prev_pkgrel + 1))
            echo "  [Auto-pkgrel] Kernel updated ($prev_kernel -> $curr_kernel) for $curr_pkgver. Incrementing pkgrel to $target_pkgrel."
          else
            # Kernel and driver unchanged -> maintain previous pkgrel
            target_pkgrel="${prev_pkgrel}"
            echo "  [Auto-pkgrel] Kernel ($curr_kernel) and driver ($curr_pkgver) unchanged. Keeping pkgrel=$target_pkgrel."
          fi

          # If git PKGBUILD explicitly specified a higher pkgrel, honor it
          if [ -n "$git_pkgrel" ] && [ "$git_pkgrel" -gt "$target_pkgrel" ] 2>/dev/null; then
            echo "  [Auto-pkgrel] PKGBUILD specifies higher pkgrel ($git_pkgrel > $target_pkgrel). Using $git_pkgrel."
            target_pkgrel="$git_pkgrel"
          fi

          sed -i "s/^pkgrel=.*/pkgrel=${target_pkgrel}/" PKGBUILD
        fi
      fi
    fi

    # Run makepkg
    run_makepkg_hardened "$pkg_name"
    
    echo "Copying built packages to $OUTPUT_DIR..."
    cp *.pkg.tar.zst "$OUTPUT_DIR/"
    
    # Fix epoch versions in copied files
    cd "$OUTPUT_DIR"
    for f in *-1.*-*-x86_64.pkg.tar.zst *-1.*-*-any.pkg.tar.zst; do
      [ -f "$f" ] || continue
      if [[ "$f" =~ ^(.+)-([0-9]+)\.([0-9]+\.[0-9]+\.[0-9]+)-([0-9]+)-(x86_64|any)\.pkg\.tar\.zst$ ]]; then
        pkgname="${BASH_REMATCH[1]}"
        epoch="${BASH_REMATCH[2]}"
        pkgver="${BASH_REMATCH[3]}"
        pkgrel="${BASH_REMATCH[4]}"
        arch="${BASH_REMATCH[5]}"
        newname="${pkgname}-${epoch}:${pkgver}-${pkgrel}-${arch}.pkg.tar.zst"
        if [ "$f" != "$newname" ]; then
          echo "Renaming: $f -> $newname"
          mv "$f" "$newname"
        fi
      fi
    done
    cd "$REPO_DIR/packages/$pkg_name"
    
    # Install compiled package locally to satisfy dependencies for subsequent builds
    echo "Installing compiled package locally..."
    sudo pacman -U --noconfirm --ask=4 --overwrite '*' *.pkg.tar.zst || pacman -U --noconfirm --ask=4 --overwrite '*' *.pkg.tar.zst || true
    
    cd "$REPO_DIR"
  elif [ "$type" == "upstream" ]; then
    # upstream:REPO_URL:TARGET_NAME:TAG_OR_SUBDIR
    IFS='|' read -r _ repo_url pkg_name target_name tag <<< "$item"
    
    if [ -z "$target_name" ]; then
      target_name="$pkg_name"
    fi

    echo ""
    echo "----------------------------------------"
    echo "Building upstream package: $pkg_name -> $target_name"
    echo "----------------------------------------"

    cd "$BUILD_DIR"

    # Clone upstream repo with retry loop
    max_attempts=5
    attempt=1
    while [ "$attempt" -le "$max_attempts" ]; do
      rm -rf "$pkg_name"
      echo "Cloning upstream repo (attempt $attempt/$max_attempts)..."
      if git clone --depth=1 "$repo_url" "$pkg_name"; then
        break
      fi
      if [ "$attempt" -eq "$max_attempts" ]; then
        echo "ERROR: Failed to clone $repo_url after $max_attempts attempts" >&2
        exit 1
      fi
      echo "Clone failed, retrying in $((attempt * 10)) seconds..."
      sleep $((attempt * 10))
      attempt=$((attempt + 1))
    done
    cd "$pkg_name"

    # If tag/subdir is provided, checkout tag or cd into subdirectory
    if [ -n "$tag" ]; then
      if [ -d "$tag" ]; then
        # It's a subdirectory (e.g., linux-cachyos-lts)
        cd "$tag"
      else
        # It's a git tag
        git fetch --tags
        git checkout "$tag"
      fi
    fi

    # Set Intel Sandybridge optimization for CachyOS kernel and -v2 package suffix
    if [[ "$pkg_name" == "linux-cachyos-lts" ]]; then
      echo "Setting Intel Sandybridge build flag (GENERIC_V2) and -v2 package suffix..."
      sed -i 's/: "${_processor_opt:=}"/: "${_processor_opt:=GENERIC_V2}"/' PKGBUILD
      sed -i 's/_pkgsuffix="cachyos-lts"/_pkgsuffix="cachyos-lts-v2"/' PKGBUILD
    fi

    # Security scan before building
    if ! scan_pkgbuild "PKGBUILD" "$pkg_name"; then
      echo ""
      echo "SECURITY WARNING: Issues detected in $pkg_name"
      echo "Skipping this package."
      cd "$REPO_DIR"
      continue
    fi

    # Run makepkg
    run_makepkg_hardened "$pkg_name"

    # Copy built packages to output directory
    echo "Copying built packages to $OUTPUT_DIR..."
    if [ "$target_name" != "$pkg_name" ]; then
      cp "${target_name}"-*.pkg.tar.zst "$OUTPUT_DIR/"
    else
      cp *.pkg.tar.zst "$OUTPUT_DIR/"
    fi
    
    # Install all compiled packages locally to satisfy dependencies for subsequent builds.
    # Single transaction first: split packages can depend on each other
    # (e.g. xlibre-xserver needs its own -common), and glob order is not
    # install order. Fall back to per-file installs so that a set which
    # cannot go in as one unit still lands whatever it can.
    echo "Installing compiled packages locally (single transaction)..."
    if ! sudo pacman -U --noconfirm --ask=4 --overwrite '*' *.pkg.tar.zst; then
      echo "Single-transaction install failed, falling back to per-file installs..."
      for pkg in *.pkg.tar.zst; do
        [ -f "$pkg" ] || continue
        sudo pacman -U --noconfirm --ask=4 --overwrite '*' "$pkg" || pacman -U --noconfirm --ask=4 --overwrite '*' "$pkg" || true
      done
    fi
    
    cd "$REPO_DIR"
  elif [ "$type" == "release" ]; then
    # release|OWNER/REPO|TARGET_NAME|TAG
    IFS='|' read -r _ gh_repo pkg_name tag <<< "$item"

    if [ -z "$pkg_name" ]; then
      pkg_name="${gh_repo##*/}"
    fi

    echo ""
    echo "----------------------------------------"
    echo "Fetching prebuilt release package: $gh_repo ($pkg_name)"
    echo "----------------------------------------"

    rm -rf "$BUILD_DIR/$pkg_name"
    mkdir -p "$BUILD_DIR/$pkg_name"
    cd "$BUILD_DIR/$pkg_name"

    if [ -z "$tag" ] || [ "$tag" == "latest" ]; then
      release_api="https://api.github.com/repos/${gh_repo}/releases/latest"
    else
      release_api="https://api.github.com/repos/${gh_repo}/releases/tags/${tag}"
    fi

    curl_headers=(-H "Accept: application/vnd.github+json")
    if [ -n "${GH_TOKEN:-}" ]; then
      curl_headers+=(-H "Authorization: Bearer ${GH_TOKEN}")
    fi

    max_attempts=5
    attempt=1
    while [ "$attempt" -le "$max_attempts" ]; do
      echo "Querying GitHub release API (attempt $attempt/$max_attempts): $release_api"
      if curl -fsSL "${curl_headers[@]}" "$release_api" -o release.json; then
        break
      fi
      if [ "$attempt" -eq "$max_attempts" ]; then
        echo "ERROR: Failed to fetch release metadata from $release_api after $max_attempts attempts" >&2
        exit 1
      fi
      echo "Release metadata fetch failed, retrying in $((attempt * 10)) seconds..."
      sleep $((attempt * 10))
      attempt=$((attempt + 1))
    done

    mapfile -t release_assets < <(python3 - <<'PYEOF'
import json, sys

with open("release.json", "r", encoding="utf-8") as f:
    data = json.load(f)

pkgs = []
sha_url = ""
for asset in data.get("assets", []):
    name = asset.get("name", "")
    url = asset.get("browser_download_url", "")
    if not url:
        continue
    if name == "SHA256SUMS.txt":
        sha_url = url
    elif name.endswith(".pkg.tar.zst") and "-debug-" not in name:
        pkgs.append((name, url))

if not pkgs:
    print("ERROR: No non-debug .pkg.tar.zst assets found in GitHub release", file=sys.stderr)
    sys.exit(1)

if sha_url:
    print(f"SHA256SUMS.txt\t{sha_url}")
for name, url in pkgs:
    print(f"{name}\t{url}")
PYEOF
    )

    has_sha=0
    pkg_files=()
    for line in "${release_assets[@]}"; do
      IFS=$'\t' read -r asset_name asset_url <<< "$line"
      echo "Downloading asset: $asset_name"
      curl --retry 3 --retry-delay 2 -fsSL "$asset_url" -o "$asset_name"
      if [ "$asset_name" == "SHA256SUMS.txt" ]; then
        has_sha=1
      else
        pkg_files+=("$asset_name")
      fi
    done

    if [ "${#pkg_files[@]}" -eq 0 ]; then
      echo "ERROR: No .pkg.tar.zst packages downloaded for $gh_repo" >&2
      exit 1
    fi

    if [ "$has_sha" -eq 1 ]; then
      echo "Verifying SHA256 checksums..."
      sha256sum -c --ignore-missing SHA256SUMS.txt
    fi

    for f in "${pkg_files[@]}"; do
      echo "Validating archive: $f"
      pacman -Qp "$f" >/dev/null
    done

    echo "Copying prebuilt packages to $OUTPUT_DIR..."
    cp "${pkg_files[@]}" "$OUTPUT_DIR/"

    cd "$REPO_DIR"
  else
    if [ -z "$target_name" ]; then
      target_name="$pkg_name"
    fi

    echo ""
    echo "----------------------------------------"
    echo "Building AUR package: $pkg_name -> $target_name"
    echo "----------------------------------------"

    cd "$BUILD_DIR"

    # Clone AUR package with retry loop (handles transient AUR SSL/network drops)
    max_attempts=5
    attempt=1
    while [ "$attempt" -le "$max_attempts" ]; do
      rm -rf "$pkg_name"
      echo "Cloning AUR package (attempt $attempt/$max_attempts)..."
      if git clone --depth=1 "https://aur.archlinux.org/${pkg_name}.git" "$pkg_name"; then
        break
      fi
      if [ "$attempt" -eq "$max_attempts" ]; then
        echo "ERROR: Failed to clone $pkg_name from AUR after $max_attempts attempts" >&2
        exit 1
      fi
      echo "Clone failed, retrying in $((attempt * 10)) seconds..."
      sleep $((attempt * 10))
      attempt=$((attempt + 1))
    done
    cd "$pkg_name"

    # Rename package if needed
    if [ "$pkg_name" != "$target_name" ]; then
      python3 "$SCRIPT_DIR/clean_pkgbuild.py" PKGBUILD "$pkg_name" "$target_name"
    fi

    # Replace gtk2 with gtk2-compat in dependency arrays for nvidia-settings packages
    if [[ "$pkg_name" == nvidia-*-settings ]]; then
      sed -i '/^depends=/s/\bgtk2\b/gtk2-compat/g; /^makedepends=/s/\bgtk2\b/gtk2-compat/g; /^optdepends=/s/\bgtk2\b/gtk2-compat/g' PKGBUILD
      echo "Replaced gtk2 with gtk2-compat in $pkg_name PKGBUILD dependencies"
    fi

    # Fix DESTDIR in graphite-gtk-theme-git PKGBUILD so gnome-theme-switcher installs into $pkgdir instead of host /usr/bin
    if [[ "$pkg_name" == "graphite-gtk-theme-git" ]]; then
      sed -i 's|\./install\.sh|DESTDIR="${pkgdir}" ./install.sh|g' PKGBUILD
      echo "Added DESTDIR to graphite-gtk-theme-git install.sh calls"
    fi

    # Rewrite download.blender.org to an official mirror without Cloudflare bot protection
    if [[ "$pkg_name" == blender-* ]]; then
      sed -i 's|https://download\.blender\.org/release/|https://mirror.clarkson.edu/blender/release/|g' PKGBUILD
      echo "Rewrote Blender download URL to mirror.clarkson.edu in $pkg_name PKGBUILD"
    fi

    # linux-xanmod-lts-linux-bin-x64v2 ships CONFIG_NTSYNC=m (ntsync.ko) but omits NTSYNC-MODULE from provides
    if [[ "$pkg_name" == "linux-xanmod-lts-linux-bin-x64v2" ]]; then
      if ! grep -q "NTSYNC-MODULE" PKGBUILD; then
        sed -i 's/NTFS3-MODULE)/NTFS3-MODULE\n            NTSYNC-MODULE)/' PKGBUILD
        echo "Added NTSYNC-MODULE to provides in $pkg_name PKGBUILD"
      fi
    fi

    # Security scan before building
    if ! scan_pkgbuild "PKGBUILD" "$pkg_name"; then
      echo ""
      echo "SECURITY WARNING: Issues detected in $pkg_name"
      echo "Review the PKGBUILD manually before building:"
      echo "  cat $BUILD_DIR/$pkg_name/PKGBUILD"
      echo ""
      echo "Skipping this package. Fix issues and re-run the build."
      cd "$REPO_DIR"
      continue
    fi

    # Run makepkg
    run_makepkg_hardened "$pkg_name"

    # Copy built packages to output directory
    echo "Copying built packages to $OUTPUT_DIR..."
    if [ "$target_name" != "$pkg_name" ]; then
      cp "${target_name}"-*.pkg.tar.zst "$OUTPUT_DIR/"
    else
      cp *.pkg.tar.zst "$OUTPUT_DIR/"
    fi
    
    # Fix epoch versions in copied files
    cd "$OUTPUT_DIR"
    for f in *-1.*-*-x86_64.pkg.tar.zst *-1.*-*-any.pkg.tar.zst; do
      [ -f "$f" ] || continue
      if [[ "$f" =~ ^(.+)-([0-9]+)\.([0-9]+\.[0-9]+\.[0-9]+)-([0-9]+)-(x86_64|any)\.pkg\.tar\.zst$ ]]; then
        pkgname="${BASH_REMATCH[1]}"
        epoch="${BASH_REMATCH[2]}"
        pkgver="${BASH_REMATCH[3]}"
        pkgrel="${BASH_REMATCH[4]}"
        arch="${BASH_REMATCH[5]}"
        newname="${pkgname}-${epoch}:${pkgver}-${pkgrel}-${arch}.pkg.tar.zst"
        if [ "$f" != "$newname" ]; then
          echo "Renaming: $f -> $newname"
          mv "$f" "$newname"
        fi
      fi
    done
    cd "$BUILD_DIR/$pkg_name"
    
    # Install all compiled packages locally to satisfy dependencies for subsequent builds.
    # Single transaction first: split packages can depend on each other
    # (e.g. xlibre-xserver needs its own -common), and glob order is not
    # install order. Fall back to per-file installs so that a set which
    # cannot go in as one unit still lands whatever it can.
    echo "Installing compiled packages locally (single transaction)..."
    if ! sudo pacman -U --noconfirm --overwrite '*' *.pkg.tar.zst; then
      echo "Single-transaction install failed, falling back to per-file installs..."
      for pkg in *.pkg.tar.zst; do
        [ -f "$pkg" ] || continue
        sudo pacman -U --noconfirm --overwrite '*' "$pkg" || pacman -U --noconfirm --overwrite '*' "$pkg" || true
      done
    fi
    
    cd "$REPO_DIR"
  fi
done

echo ""
echo "=== Sanitizing epoch colons in filenames for GitHub Releases ==="
cd "$OUTPUT_DIR"
for f in *:*pkg.tar.zst; do
  [ -f "$f" ] || continue
  newname="${f//:/\.}"
  if [ "$f" != "$newname" ]; then
    echo "Renaming: $f -> $newname"
    mv "$f" "$newname"
  fi
done

echo ""
echo "=== Generating Pacman Repository Database ==="
# Remove old database files if they exist (repo-add will regenerate them)
rm -f aliveos-repo.db*
rm -f aliveos-repo.files*

# Run repo-add to create database (%VERSION% keeps epoch from .PKGINFO,
# while %FILENAME% matches the GitHub Releases sanitized asset name)
repo-add aliveos-repo.db.tar.gz *.pkg.tar.zst

# Create symlinks to match standard pacman repos
ln -sf aliveos-repo.db.tar.gz aliveos-repo.db
ln -sf aliveos-repo.files.tar.gz aliveos-repo.files

echo "=== Build Complete ==="
echo "Output files in $OUTPUT_DIR:"
ls -lh
