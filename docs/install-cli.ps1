# Install or update the Solar CLI on Windows: download solar + solar-agent-server from the latest release with gh,
# verify SHA256SUMS, and put both in one folder (the CLI starts the server next to itself). Rerun to update.
#   irm https://release.solarwork.dev/install-cli.ps1 | iex
#   .\install-solar-cli.ps1 [version] [--bin-dir <dir>] [--force]   (or SOLAR_CLI_VERSION / SOLAR_CLI_BIN_DIR)
# Keep this file ASCII: Windows PowerShell 5.1 reads BOM-less files in the ANSI code page.
# Under iex it runs inside the user's shell, so it ends with throw/return, never exit.

function Install-SolarCli {
  param([string[]]$Arguments)
  $ErrorActionPreference = 'Stop'
  $ProgressPreference = 'SilentlyContinue'
  $repo = 'UpstageAI/solar-works'
  $version = if ($env:SOLAR_CLI_VERSION) { $env:SOLAR_CLI_VERSION } else { 'latest' }
  $binDir = if ($env:SOLAR_CLI_BIN_DIR) { $env:SOLAR_CLI_BIN_DIR } else { Join-Path $env:LOCALAPPDATA 'Programs\solar' }
  $force = $false
  for ($i = 0; $i -lt $Arguments.Count; $i++) {
    switch -regex ($Arguments[$i]) {
      '^--bin-dir$' { $i++; if ($i -ge $Arguments.Count) { throw '--bin-dir needs a path' }; $binDir = $Arguments[$i] }
      '^--force$' { $force = $true }
      '^(-h|--help)$' { Write-Host 'Usage: install-solar-cli.ps1 [version] [--bin-dir <dir>] [--force]'; return }
      '^-' { throw "Unknown option: $($Arguments[$i])" }
      default { $version = $Arguments[$i] -replace '^v', '' }
    }
  }

  if ($env:OS -ne 'Windows_NT') { throw 'This script is for Windows; on macOS or Linux use install-cli.sh' }
  $arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
  $platform = switch ($arch) { 'AMD64' { 'win-x64' } 'ARM64' { 'win-arm64' } default { throw "Unsupported architecture: $arch" } }

  if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { throw 'gh CLI is required: winget install GitHub.cli, then gh auth login' }
  # PowerShell 5.1 turns redirected native stderr into errors under Stop; relax it for the check only.
  $signedIn = & {
    $ErrorActionPreference = 'Continue'
    gh auth status --active 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { gh auth status 2>&1 | Out-Null }
    $LASTEXITCODE -eq 0
  }
  if (-not $signedIn) { throw 'gh is not signed in: run gh auth login' }

  if ($version -eq 'latest') {
    # The newest stable release that has both binaries for this platform.
    $raw = gh api "repos/$repo/releases?per_page=20"
    if ($LASTEXITCODE -ne 0) { throw "Could not list releases of $repo" }
    $pick = $raw | Out-String | ConvertFrom-Json | ForEach-Object { $_ } | Where-Object {
      $v = $_.tag_name -replace '^v', ''
      $names = @($_.assets | ForEach-Object { $_.name })
      -not $_.draft -and -not $_.prerelease -and
        ($names -contains "solar-cli-$v-$platform.tar.gz") -and ($names -contains "solar-agent-server-$v-$platform.tar.gz")
    } | Select-Object -First 1
    if (-not $pick) { throw "No stable release of $repo has the solar CLI for $platform" }
    $version = $pick.tag_name -replace '^v', ''
  }

  $solar = Join-Path $binDir 'solar.exe'
  $server = Join-Path $binDir 'solar-agent-server.exe'
  $installed = if (Test-Path $solar) { ((& $solar --version) -split ' ')[1] } else { '' }
  if ($installed -eq $version -and (Test-Path $server) -and -not $force) {
    Write-Host "solar $version is already installed: $solar (reinstall: --force)"
    return
  }

  $tmp = Join-Path ([IO.Path]::GetTempPath()) ('solar-cli-' + [guid]::NewGuid())
  New-Item -ItemType Directory -Path $tmp | Out-Null
  try {
    $assets = @("solar-cli-$version-$platform.tar.gz", "solar-agent-server-$version-$platform.tar.gz")
    Write-Host "Downloading $repo v$version ($platform)"
    gh release download "v$version" -R $repo -p $assets[0] -p $assets[1] -p SHA256SUMS -D $tmp
    if ($LASTEXITCODE -ne 0) { throw "Could not download v$version assets (no $platform CLI in that release?)" }
    # System32 bsdtar: a GNU tar from Git/MSYS earlier in PATH reads `C:\...` as a remote host.
    $tar = Join-Path $env:SystemRoot 'System32\tar.exe'
    if (-not (Test-Path $tar)) { $tar = 'tar' }
    $sums = Get-Content (Join-Path $tmp 'SHA256SUMS')
    foreach ($asset in $assets) {
      $file = Join-Path $tmp $asset
      if (-not (Test-Path $file)) { throw "$asset is not in the release" }
      $line = $sums | Where-Object { (($_ -split '\s+')[1] -replace '^\*?(\./)?', '') -eq $asset } | Select-Object -First 1
      if (-not $line) { throw "SHA256SUMS has no entry for $asset" }
      $expected = ($line -split '\s+')[0]
      $got = (Get-FileHash -Algorithm SHA256 $file).Hash.ToLower()
      if ($got -ne $expected) { throw "Checksum mismatch for ${asset}: expected $expected, got $got" }
      & $tar -xzf $file -C $tmp
      if ($LASTEXITCODE -ne 0) { throw "Could not extract $asset" }
    }

    New-Item -ItemType Directory -Force -Path $binDir | Out-Null
    # A running exe cannot be overwritten but can be renamed: move the old one aside (deleted on the next run).
    Get-ChildItem $binDir -Filter '*.old-*' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    foreach ($name in 'solar-agent-server.exe', 'solar.exe') {
      $target = Join-Path $binDir $name
      if (Test-Path $target) { Move-Item -Force $target "$target.old-$([guid]::NewGuid().ToString('N').Substring(0, 8))" }
      Move-Item -Force (Join-Path $tmp $name) $target
    }
  } finally {
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
  }
  Write-Host "Installed: $solar ($(& $solar --version))"

  $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
  if (-not (($userPath -split ';') -contains $binDir)) {
    [Environment]::SetEnvironmentVariable('Path', ((@($userPath, $binDir) | Where-Object { $_ }) -join ';'), 'User')
    $env:Path = "$env:Path;$binDir"
    Write-Host "Added $binDir to your user PATH; open a new terminal elsewhere to pick it up"
  }
  if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
    Write-Host 'Without Git for Windows the agent cannot run shell commands: winget install Git.Git'
  }
  if (-not (Get-Command rg -ErrorAction SilentlyContinue)) {
    Write-Host 'Without ripgrep (rg) the agent cannot search files: winget install BurntSushi.ripgrep.MSVC'
  }
  Write-Host 'Next: solar   (sign in: solar login, update: rerun the install command)'
}

Install-SolarCli -Arguments $args
