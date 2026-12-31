param(
    [switch]$Force
)

$ErrorActionPreference = "Stop"
$projectRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..")).Path
$runtimeRoot = Join-Path $projectRoot "TadpoleWeaponFramework"
$version = (Get-Content -LiteralPath (Join-Path $runtimeRoot "version.txt") -Raw).Trim()
if ($version -notmatch "^\d+\.\d+\.\d+(-[A-Za-z0-9.]+)?$") { throw "invalid version.txt: $version" }

$zipPath = Join-Path $projectRoot "TadpoleWeaponFramework-$version-source.zip"
if ((Test-Path -LiteralPath $zipPath) -and -not $Force) { throw "source zip already exists: $zipPath (use -Force to replace it)" }
$stageRoot = Join-Path $projectRoot "build\github-source-stage-$version"
if (Test-Path -LiteralPath $stageRoot) { throw "stale source staging directory exists: $stageRoot" }
$resolvedProject = (Resolve-Path -LiteralPath $projectRoot).Path
if (-not $stageRoot.StartsWith($resolvedProject, [System.StringComparison]::OrdinalIgnoreCase)) { throw "unsafe staging path" }
$archiveRoot = Join-Path $stageRoot "TadpoleWeaponFramework-$version-source"
New-Item -ItemType Directory -Path $archiveRoot -Force | Out-Null

# Explicit allowlist: local backups, analysis, artwork, release bundles, build
# output, dependency checkouts and VCS metadata can never enter by accident.
# Keep the license and public guard files with the source distribution so the
# archive does not lose the terms or contributor guidance kept in the repo.
foreach ($file in @("CMakeLists.txt", "README.md", "NEXUS_RELEASE.md", "NEXUS_DEVELOPERS.md", "LICENSE", "CLAUDE.md", ".claudeignore")) {
    Copy-Item -LiteralPath (Join-Path $projectRoot $file) -Destination $archiveRoot
}
foreach ($directory in @(".claude", ".github", "src", "tests", "tools")) {
    Copy-Item -LiteralPath (Join-Path $projectRoot $directory) -Destination $archiveRoot -Recurse
}

$stagedRuntime = Join-Path $archiveRoot "TadpoleWeaponFramework"
New-Item -ItemType Directory -Path $stagedRuntime | Out-Null
foreach ($file in @("config.lua", "enabled.txt", "README.md", "registration.lua", "registration.en.lua", "version.txt")) {
    Copy-Item -LiteralPath (Join-Path $runtimeRoot $file) -Destination $stagedRuntime
}
foreach ($directory in @("docs", "include", "Scripts", "Textures")) {
    Copy-Item -LiteralPath (Join-Path $runtimeRoot $directory) -Destination $stagedRuntime -Recurse
}

# Keep the project license inside the staged runtime folder so it remains
# self-contained when extracted and installed on its own.
Copy-Item -LiteralPath (Join-Path $projectRoot "LICENSE") -Destination (Join-Path $stagedRuntime "LICENSE")

$portableDeps = Join-Path $archiveRoot "deps"
New-Item -ItemType Directory -Path $portableDeps | Out-Null
Copy-Item -LiteralPath (Join-Path $projectRoot "tools\deps.CMakeLists.github.txt") -Destination (Join-Path $portableDeps "CMakeLists.txt")

# Reject forbidden artifacts and machine-specific content before creating ZIP.
$files = @(Get-ChildItem -LiteralPath $archiveRoot -Recurse -Force -File)
# Require the separator after .git so the allowed .github directory is not
# mistaken for version-control metadata.
$forbiddenPaths = @("\.git\", "\build\", "\backups\", "\analysis\", "\release\", "\artwork\", "\state\")
$forbiddenExt = @(".dll", ".zip", ".log", ".dmp", ".pem", ".key", ".env", ".tmp")
foreach ($file in $files) {
    $relative = $file.FullName.Substring($archiveRoot.Length)
    foreach ($marker in $forbiddenPaths) {
        if ($relative.ToLowerInvariant().Contains($marker)) { throw "forbidden source artifact path: $relative" }
    }
    if ($forbiddenExt -contains $file.Extension.ToLowerInvariant()) { throw "forbidden source artifact type: $relative" }
}
# Assemble the signatures at runtime so this public packager does not itself
# contain a literal machine path or credential name.
$sensitivePatterns = @(
    ('C:' + '\\Users\\'), ('D:' + '\\documents\\'), ('E:' + '\\Games\\'),
    ('C:' + '/Users/'), ('D:' + '/documents/'), ('E:' + '/Games/'),
    ('(?<!\\d)' + '861' + '52' + '(?!\\d)'), ('OPENAI' + '_API_KEY'),
    ('Authorization:' + '\\s*Bearer'), ('client_secret' + '\\s*='), ('private_key' + '\\s*=')
)
$textExtensions = @(".lua", ".cpp", ".hpp", ".h", ".py", ".ps1", ".md", ".txt", ".cmake")
foreach ($file in $files) {
    if ($textExtensions -notcontains $file.Extension.ToLowerInvariant() -and $file.Name -ne "CMakeLists.txt") { continue }
    $content = Get-Content -LiteralPath $file.FullName -Raw
    foreach ($pattern in $sensitivePatterns) {
        if ($content -match $pattern) {
            $relative = $file.FullName.Substring($archiveRoot.Length)
            throw "sensitive-looking content matched '$pattern' in $relative"
        }
    }
}

if (Test-Path -LiteralPath $zipPath) {
    $resolvedZip = (Resolve-Path -LiteralPath $zipPath).Path
    if (-not $resolvedZip.StartsWith($resolvedProject, [System.StringComparison]::OrdinalIgnoreCase)) { throw "unsafe existing zip path" }
    Remove-Item -LiteralPath $resolvedZip -Force
}
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::CreateFromDirectory($stageRoot, $zipPath, [System.IO.Compression.CompressionLevel]::Optimal, $false)
$sha = (Get-FileHash -Algorithm SHA256 -LiteralPath $zipPath).Hash
$count = $files.Count
Remove-Item -LiteralPath $stageRoot -Recurse -Force

[pscustomobject]@{
    File = Split-Path $zipPath -Leaf
    Bytes = (Get-Item -LiteralPath $zipPath).Length
    Files = $count
    SHA256 = $sha
} | Format-List
