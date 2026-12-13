[CmdletBinding()]
param(
    [switch]$UpdateInstalled
)

$ErrorActionPreference = 'Stop'

$sourceDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$promptDir = $sourceDir
if ($UpdateInstalled) {
    $promptDir = Join-Path $env:USERPROFILE '.codex\prompts'
    if (-not (Test-Path -LiteralPath (Join-Path $promptDir 'claude-code-system.md'))) {
        throw 'Installed prompts not found. Run install.cmd first.'
    }
}

$catalog = Join-Path $promptDir 'codex-catalog.json'
$url = 'https://raw.githubusercontent.com/openai/codex/main/codex-rs/models-manager/models.json'
# Windows PowerShell 5.1 may otherwise negotiate an obsolete TLS version.
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$response = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 60
$j = $response.Content | ConvertFrom-Json
if (-not $j.models -or $j.models -isnot [array]) {
    throw 'Official catalog must contain a non-empty models array. Existing catalog was kept.'
}

$slugs = @{}
foreach ($m in $j.models) {
    if ($null -eq $m -or $m.slug -isnot [string] -or [string]::IsNullOrWhiteSpace($m.slug) -or $slugs.ContainsKey($m.slug)) {
        throw 'Official catalog contains a missing or duplicate model slug. Existing catalog was kept.'
    }
    $slugs[$m.slug] = $true
    $m | Add-Member -NotePropertyName base_instructions -NotePropertyValue $null -Force
    if ($null -eq $m.model_messages) {
        $m | Add-Member -NotePropertyName model_messages -NotePropertyValue ([pscustomobject]@{}) -Force
    }
    $m.model_messages | Add-Member -NotePropertyName instructions_template -NotePropertyValue 'OVERRIDDEN_BY_MODEL_INSTRUCTIONS_FILE' -Force
}

# Validate the entire response before replacing the previous catalog atomically.
$out = $j | ConvertTo-Json -Depth 100
$tmp = Join-Path $promptDir ('codex-catalog-' + [guid]::NewGuid().ToString('N') + '.tmp')
try {
    [IO.File]::WriteAllText($tmp, $out, (New-Object Text.UTF8Encoding($false)))
    if (Test-Path -LiteralPath $catalog) {
        [IO.File]::Replace($tmp, $catalog, [NullString]::Value)
    }
    else {
        [IO.File]::Move($tmp, $catalog)
    }
}
finally {
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
}

if ($UpdateInstalled) {
    # Upgrade only the refresh tools; keep the user's prompt and config untouched.
    foreach ($name in @('refresh-catalog.ps1', 'refresh.cmd')) {
        $source = Join-Path $sourceDir $name
        $dest = Join-Path $promptDir $name
        if ([IO.Path]::GetFullPath($source) -eq [IO.Path]::GetFullPath($dest)) { continue }
        if (Test-Path -LiteralPath $dest) {
            if ((Get-FileHash -LiteralPath $source).Hash -eq (Get-FileHash -LiteralPath $dest).Hash) { continue }
            $backup = $dest + '.bak-' + (Get-Date -Format 'yyyyMMdd-HHmmssfff')
            Copy-Item -LiteralPath $dest -Destination $backup
            Write-Host "Backed up old refresh tool: $backup"
        }
        Copy-Item -LiteralPath $source -Destination $dest -Force
        Write-Host "Updated refresh tool: $dest"
    }
}

Write-Host "Refreshed $($j.models.Count) models from $url -> $catalog"
Write-Host 'Restart Codex to reload the catalog. New models may also require a newer Codex runtime.'
