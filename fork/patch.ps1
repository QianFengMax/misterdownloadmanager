# Applies this fork's own changes to a checkout of upstream MDM, at build time only.
#
# Why a patch and not committed changes: `main` here stays byte-for-byte upstream, so syncing
# is always a fast-forward. Everything this fork needs is applied to the working tree right
# before `cargo build`, and never committed.
#
#   pwsh -File fork/patch.ps1 -Repo <the upstream checkout>
#
# Two things change:
#
# 1. Where the update check reads: the latest release's GitHub API address and the repository
#    Help links point at (crates/app/src/help.rs), the owner/name those release pages are read
#    from when that API refuses for its rate limit (same file, newer versions), and the ffmpeg
#    build list (crates/tools/src/ffmpeg.rs, newer versions only).
#
# 2. Which key signs releases (crates/tools/keys/mdm-release.asc): this fork's own, because MDM
#    accepts an update only from a checksum list signed by the key built into it. The matching
#    private key is the MDM_RELEASE_KEY secret, which signs this fork's releases.
#
# Upstream differs between releases (v0.5.2 has no REPO_PATH and no ffmpeg build list; main has
# both), so each edit carries what a missing match means:
#
#   Required  the code must still be there: it is what makes updates come from this fork. A
#             missing match fails the run rather than shipping a program that reads upstream.
#   Optional  newer-version code. A missing match means this version doesn't have it: skipped.
#
# Either way nothing passes silently, and a file that isn't there fails unless the edit is
# optional too.
param(
  [Parameter(Mandatory)][string]$Repo,
  [string]$Owner = "QianFengMax",
  [string]$Name = "misterdownloadmanager",
  [string]$KeyFile
)
$ErrorActionPreference = "Stop"

$Repo = (Resolve-Path -LiteralPath $Repo).Path
if (-not $KeyFile) { $KeyFile = Join-Path $PSScriptRoot "keys/mdm-release.asc" }
$slug = "$Owner/$Name"

$changed = 0
$skipped = 0

function Edit-File([string]$Rel, [hashtable[]]$Edits) {
  $path = Join-Path $Repo $Rel
  if (-not (Test-Path -LiteralPath $path)) {
    # Every edit to it has to be optional, or this version is missing something required.
    if ($Edits | Where-Object { $_.Required }) { throw "patch: $Rel isn't in $Repo" }
    "skipped $Rel (not in this version)"
    $script:skipped += $Edits.Count
    return
  }
  $text = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
  $before = $text
  foreach ($e in $Edits) {
    $found = [regex]::Matches($text, $e.Find)
    if ($found.Count -gt 1) {
      throw "patch: $Rel ($($e.What)): the pattern matches $($found.Count) times, expected 1 -- upstream changed"
    }
    if ($found.Count -eq 0) {
      if ($e.Required) {
        throw "patch: $Rel ($($e.What)): no match -- upstream changed. This one is required: it is what points updates at this fork."
      }
      "skipped $Rel ($($e.What): not in this version)"
      $script:skipped++
      continue
    }
    $text = [regex]::Replace($text, $e.Find, $e.Replace)
    $script:changed++
  }
  if ($text -eq $before) { return } # only optional edits, none present
  # UTF-8 without a BOM: these are plain UTF-8 sources.
  [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding $false))
  "patched $Rel"
}

# --- 1. The update check's addresses ------------------------------------------------------
Edit-File "crates/app/src/help.rs" @(
  # The release feed: `const LATEST` in v0.5.2, `pub(crate) const LATEST` in main. The address
  # alone is matched, so both are patched the same way.
  @{
    What     = "LATEST"
    Find     = 'https://api\.github\.com/repos/anefzaoui/misterdownloadmanager/releases/latest'
    Replace  = "https://api.github.com/repos/$slug/releases/latest"
    Required = $true
  },
  # Help -> the repository, and the problem report form it opens.
  @{
    What     = "REPO"
    Find     = 'pub const REPO: &str = "https://github\.com/anefzaoui/misterdownloadmanager";'
    Replace  = "pub const REPO: &str = `"https://github.com/$slug`";"
    Required = $false
  },
  # The owner/name the release pages are read from when GitHub's API is rate limited (main only).
  @{
    What     = "REPO_PATH"
    Find     = 'const REPO_PATH: &str = "anefzaoui/misterdownloadmanager";'
    Replace  = "const REPO_PATH: &str = `"$slug`";"
    Required = $false
  }
)

# The ffmpeg build list, a file of the latest release (main only; v0.5.2 has no such list).
Edit-File "crates/tools/src/ffmpeg.rs" @(
  @{
    What     = "LIST"
    Find     = 'https://github\.com/anefzaoui/misterdownloadmanager/releases/latest/download/ffmpeg-builds\.txt'
    Replace  = "https://github.com/$slug/releases/latest/download/ffmpeg-builds.txt"
    Required = $false
  }
)

# --- 2. The release key -------------------------------------------------------------------
# `signed_by_mdm` (crates/tools/src/lib.rs) accepts SHA256SUMS.txt -- and, in main, the ffmpeg
# build list -- only under this key, so this fork publishes with its own pair.
$key = [IO.File]::ReadAllText($KeyFile, [Text.Encoding]::UTF8).Trim() + "`n"
if ($key -notmatch '^-----BEGIN PGP PUBLIC KEY BLOCK-----') {
  throw "patch: $KeyFile isn't an armored public key"
}
$keyPath = Join-Path $Repo "crates/tools/keys/mdm-release.asc"
if (-not (Test-Path -LiteralPath $keyPath)) { throw "patch: crates/tools/keys/mdm-release.asc isn't in $Repo" }
[IO.File]::WriteAllText($keyPath, $key, (New-Object Text.UTF8Encoding $false))
"patched crates/tools/keys/mdm-release.asc"

# The release feed is the one thing that must have been patched: without it this fork's copies
# would look for updates upstream, find a release they can't verify, and fail every check.
if (-not (Select-String -LiteralPath (Join-Path $Repo "crates/app/src/help.rs") -SimpleMatch "repos/$slug/releases/latest" -Quiet)) {
  throw "patch: the release feed still isn't this fork's"
}

"patched for $slug ($changed change(s), $skipped skipped)"
