$ErrorActionPreference = "Stop"
$projectRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..")).Path
$runtimeRoot = Join-Path $projectRoot "TadpoleWeaponFramework"
$version = (Get-Content -LiteralPath (Join-Path $runtimeRoot "version.txt") -Raw).Trim()
if ($version -notmatch "^\d+\.\d+\.\d+(-[A-Za-z0-9.]+)?$") { throw "invalid version.txt: $version" }

# Fail before packaging if release metadata is inconsistent.
foreach ($relative in @("enabled.txt", "version.txt", "README.md", "dlls\main.dll", "Scripts\main.lua", "registration.lua", "registration.en.lua")) {
    if (-not (Test-Path -LiteralPath (Join-Path $runtimeRoot $relative) -PathType Leaf)) { throw "missing runtime file: $relative" }
}
if (-not (Test-Path -LiteralPath (Join-Path $projectRoot "LICENSE") -PathType Leaf)) { throw "missing project license: LICENSE" }
$registrationZh = Get-Content -LiteralPath (Join-Path $runtimeRoot "registration.lua") -Raw
$registrationEn = Get-Content -LiteralPath (Join-Path $runtimeRoot "registration.en.lua") -Raw
$mainLua = Get-Content -LiteralPath (Join-Path $runtimeRoot "Scripts\main.lua") -Raw
$readme = Get-Content -LiteralPath (Join-Path $runtimeRoot "README.md") -Raw
$dllMain = Get-Content -LiteralPath (Join-Path $projectRoot "src\dllmain.cpp") -Raw
$nexusCopy = Get-Content -LiteralPath (Join-Path $projectRoot "NEXUS_RELEASE.md") -Raw
if (-not $registrationZh.Contains(('version = "' + $version + '"'))) { throw "registration.lua version mismatch" }
if (-not $registrationEn.Contains(('version = "' + $version + '"'))) { throw "registration.en.lua version mismatch" }
if (-not $mainLua.Contains("$version - thin bootstrap")) { throw "main.lua header version mismatch" }
if (-not $dllMain.Contains(('ModVersion = STR("' + $version + '")'))) { throw "dllmain.cpp ModVersion mismatch" }
if (-not $readme.Contains("# 蝌蚪号武器框架 $version")) { throw "README Chinese title/version mismatch" }
if (-not $readme.Contains("# Tadpole Weapon Framework $version")) { throw "README English title/version mismatch" }
if (-not $readme.Contains("（----------------分隔线-------------------）")) { throw "README bilingual separator missing" }
foreach ($heading in @("## **Description**", "## **Installation instructions**", "## **Main features**", "## **Requirements**")) {
    $count = ([regex]::Matches($nexusCopy, [regex]::Escape($heading))).Count
    if ($count -ne 2) { throw "NEXUS_RELEASE.md must contain $heading twice (English and Chinese)" }
}
if (-not $nexusCopy.Contains("(-------------分隔线------------)")) { throw "NEXUS_RELEASE.md separator missing" }

$stageRoot = Join-Path $projectRoot "build\nexus-stage-$version"
$nexusZip = Join-Path $projectRoot "TadpoleWeaponFramework-$version.zip"
if (Test-Path -LiteralPath $stageRoot) { throw "stale staging directory exists: $stageRoot" }
if (Test-Path -LiteralPath $nexusZip) { throw "release zip already exists: $nexusZip" }
$resolvedProject = (Resolve-Path -LiteralPath $projectRoot).Path
if (-not $stageRoot.StartsWith($resolvedProject, [System.StringComparison]::OrdinalIgnoreCase)) { throw "unsafe staging path" }
New-Item -ItemType Directory -Path $stageRoot -Force | Out-Null
Copy-Item -LiteralPath $runtimeRoot -Destination $stageRoot -Recurse
$stagedRuntime = Join-Path $stageRoot "TadpoleWeaponFramework"
# The release ZIP normally contains only the installable mod folder. Place the
# root license inside that folder so every distributed copy carries the MIT
# notice and permission text without keeping a second copy in source control.
Copy-Item -LiteralPath (Join-Path $projectRoot "LICENSE") -Destination (Join-Path $stagedRuntime "LICENSE")
$stateDir = Join-Path $stagedRuntime "state"
if (Test-Path -LiteralPath $stateDir) {
    if (@(Get-ChildItem -LiteralPath $stateDir -Recurse -Force -File).Count -eq 0) { Remove-Item -LiteralPath $stateDir -Recurse -Force }
}

Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::CreateFromDirectory($stageRoot, $nexusZip, [System.IO.Compression.CompressionLevel]::Optimal, $false)
$zipHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $nexusZip).Hash
$dllHash = (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $stagedRuntime "dlls\main.dll")).Hash
Remove-Item -LiteralPath $stageRoot -Recurse -Force

[pscustomobject]@{
    File = Split-Path $nexusZip -Leaf
    Bytes = (Get-Item -LiteralPath $nexusZip).Length
    SHA256 = $zipHash
    RuntimeDLLSHA256 = $dllHash
} | Format-List
