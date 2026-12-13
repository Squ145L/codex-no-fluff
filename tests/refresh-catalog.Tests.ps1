[CmdletBinding()]
param([switch]$Online)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$root = Join-Path ([IO.Path]::GetTempPath()) ('codex-prompts-tests-' + [guid]::NewGuid().ToString('N'))
$checkout = Join-Path $root 'checkout with spaces'
$profile = Join-Path $root 'profile with spaces'
$installed = Join-Path $profile '.codex\prompts'
$config = Join-Path $profile '.codex\config.toml'
$originalProfile = $env:USERPROFILE
$passed = 0

function Assert([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw "FAIL: $Message" }
}

function Pass([string]$Message) {
    $script:passed++
    Write-Host "PASS: $Message"
}

function Write-Text([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding($false)))
}

function Invoke-WebRequest {
    param($Uri, [switch]$UseBasicParsing, $TimeoutSec)
    Assert ($Uri -eq 'https://raw.githubusercontent.com/openai/codex/main/codex-rs/models-manager/models.json') 'official source URL'
    if ($global:CatalogTestNetworkError) { throw 'Simulated network failure' }
    [pscustomobject]@{ Content = $global:CatalogTestResponse }
}

try {
    New-Item -ItemType Directory -Path $checkout, $installed | Out-Null
    foreach ($name in @('refresh-catalog.ps1', 'refresh.cmd', 'install.ps1', 'claude-code-system.md')) {
        Copy-Item -LiteralPath (Join-Path $repo $name) -Destination (Join-Path $checkout $name)
    }
    $env:USERPROFILE = $profile
    $refresh = Join-Path $checkout 'refresh-catalog.ps1'
    $catalog = Join-Path $checkout 'codex-catalog.json'
    $installedCatalog = Join-Path $installed 'codex-catalog.json'
    $prompt = Join-Path $installed 'claude-code-system.md'
    Write-Text $config "model = 'my-model'`r`n# Preserve user configuration`r`n"
    Write-Text $prompt 'My customized prompt'
    $configHash = (Get-FileHash -LiteralPath $config).Hash
    $promptHash = (Get-FileHash -LiteralPath $prompt).Hash
    $valid = '{"models":[{"slug":"test-new","display_name":"\u6a21\u578b","extension":{"keep":true}},{"slug":"test-existing","base_instructions":"old","model_messages":{"instructions_template":"old","other":"keep"}},{"slug":"test-null","model_messages":null}]}'
    $global:CatalogTestResponse = $valid
    & $refresh
    $j = Get-Content -LiteralPath $catalog -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert ($j.models.Count -eq 3) 'all models retained'
    foreach ($m in $j.models) {
        Assert ($null -eq $m.base_instructions) 'base instructions removed'
        Assert ($m.model_messages.instructions_template -eq 'OVERRIDDEN_BY_MODEL_INSTRUCTIONS_FILE') 'template override present'
    }
    Assert ($j.models[0].extension.keep -eq $true -and $j.models[1].model_messages.other -eq 'keep') 'unrelated metadata retained'
    Assert ($j.models[0].display_name -eq ([string][char]0x6a21 + [char]0x578b)) 'Unicode metadata retained'
    $bytes = [IO.File]::ReadAllBytes($catalog)
    Assert (-not ($bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191)) 'UTF-8 without BOM'
    Pass 'direct refresh, missing instruction fields, metadata and encoding'

    & $refresh
    Assert (@(Get-ChildItem -LiteralPath $checkout -Filter '*.tmp').Count -eq 0) 'temporary file cleaned after replacement'
    Pass 'atomic replacement of existing catalog'

    Write-Text $catalog 'locked catalog sentinel'
    $lock = [IO.File]::Open($catalog, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    $failed = $false
    try { & $refresh } catch { $failed = $true } finally { $lock.Dispose() }
    Assert $failed 'locked catalog reports replacement failure'
    Assert ([IO.File]::ReadAllText($catalog) -eq 'locked catalog sentinel') 'failed replacement keeps previous catalog'
    Assert (@(Get-ChildItem -LiteralPath $checkout -Filter '*.tmp').Count -eq 0) 'temporary file cleaned on replacement failure'
    Pass 'failed replacement preserves previous catalog and cleans temporary file'

    $badResponses = @(
        '{invalid json',
        '{}',
        '{"models":[]}',
        '{"models":{"slug":"not-an-array"}}',
        '{"models":[{}]}',
        '{"models":[null]}',
        '{"models":[{"slug":" "}]}',
        '{"models":[{"slug":"duplicate"},{"slug":"duplicate"}]}'
    )
    foreach ($bad in $badResponses) {
        $global:CatalogTestResponse = $bad
        Write-Text $catalog 'existing catalog sentinel'
        $failed = $false
        try { & $refresh } catch { $failed = $true }
        Assert $failed "invalid response rejected: $bad"
        Assert ([IO.File]::ReadAllText($catalog) -eq 'existing catalog sentinel') 'existing catalog preserved on validation failure'
        Pass "rejected invalid catalog: $bad"
    }

    Write-Text (Join-Path $installed 'refresh-catalog.ps1') 'old refresh script'
    Write-Text (Join-Path $installed 'refresh.cmd') 'old refresh launcher'
    Write-Text $installedCatalog 'installed catalog sentinel'
    $global:CatalogTestNetworkError = $true
    $failed = $false
    try { & $refresh -UpdateInstalled } catch { $failed = $true }
    Assert $failed 'network error reported'
    Assert ([IO.File]::ReadAllText($installedCatalog) -eq 'installed catalog sentinel') 'installed catalog preserved on network failure'
    Assert ([IO.File]::ReadAllText((Join-Path $installed 'refresh-catalog.ps1')) -eq 'old refresh script') 'refresh tools preserved on network failure'
    Pass 'network failure preserves installed catalog and tools'

    $global:CatalogTestNetworkError = $false
    $global:CatalogTestResponse = $valid
    & $refresh -UpdateInstalled
    foreach ($name in @('refresh-catalog.ps1', 'refresh.cmd')) {
        Assert ((Get-FileHash -LiteralPath (Join-Path $installed $name)).Hash -eq (Get-FileHash -LiteralPath (Join-Path $checkout $name)).Hash) "upgraded $name"
    }
    Assert (@(Get-ChildItem -LiteralPath $installed -Filter '*.bak-*').Count -eq 2) 'both old tools backed up'
    Assert ((Get-Content -LiteralPath $installedCatalog -Raw | ConvertFrom-Json).models.Count -eq 3) 'installed catalog refreshed'
    Assert ([IO.File]::ReadAllText($catalog) -eq 'existing catalog sentinel') 'repository catalog untouched by installed refresh'
    Pass 'old installation upgraded with backups'

    & $refresh -UpdateInstalled
    & (Join-Path $installed 'refresh-catalog.ps1') -UpdateInstalled
    Assert (@(Get-ChildItem -LiteralPath $installed -Filter '*.bak-*').Count -eq 2) 'unchanged tools do not create more backups'
    Assert ((Get-FileHash -LiteralPath $config).Hash -eq $configHash) 'user config unchanged'
    Assert ((Get-FileHash -LiteralPath $prompt).Hash -eq $promptHash) 'custom prompt unchanged'
    Pass 'repeat refresh and installed entry preserve prompt and config'

    Remove-Item -LiteralPath (Join-Path $installed 'refresh.cmd')
    & $refresh -UpdateInstalled
    Assert (Test-Path -LiteralPath (Join-Path $installed 'refresh.cmd')) 'missing installed launcher added'
    Assert (@(Get-ChildItem -LiteralPath $installed -Filter '*.bak-*').Count -eq 2) 'adding missing launcher does not back up unchanged script'
    Pass 'old installation without refresh.cmd receives new launcher'

    Remove-Item -LiteralPath $prompt
    $failed = $false
    try { & $refresh -UpdateInstalled } catch { $failed = $true }
    Assert $failed 'missing installation rejected'
    Pass 'missing installation requires install first'

    if ($Online) {
        Remove-Item Function:\Invoke-WebRequest
        & $refresh
        $j = Get-Content -LiteralPath $catalog -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($slug in @('gpt-6.3-astra', 'gpt-6.2-sol', 'gpt-6.2-astra')) {
            Assert ($j.models.slug -contains $slug) "official catalog includes $slug"
        }
        Pass "live official download: $($j.models.Count) models including 6.2 and 6.3"

        $cli = Get-Command codex.exe -ErrorAction Stop
        $raw = & $cli.Source debug models -c ('model_catalog_json="' + ($catalog -replace '\\', '/') + '"')
        Assert ($LASTEXITCODE -eq 0) 'Codex accepts generated JSON'
        $loaded = ($raw -join "`n") | ConvertFrom-Json
        Assert ($loaded.models.slug -contains 'gpt-6.3-astra') 'Codex loads 6.3 metadata'
        Pass 'real Codex CLI parses generated official catalog'

        # Use an isolated profile; never install into the real user profile.
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $checkout 'install.ps1')
        Assert ($LASTEXITCODE -eq 0) 'fresh install succeeds'
        Assert (Test-Path -LiteralPath (Join-Path $installed 'refresh.cmd')) 'fresh install includes refresh launcher'
        Assert (Test-Path -LiteralPath (Join-Path $installed '.install-backup')) 'rollback marker created'
        Pass 'real installer with official download'

        Write-Text $prompt 'Customized after install'
        $installedPromptHash = (Get-FileHash -LiteralPath $prompt).Hash
        $installedConfigHash = (Get-FileHash -LiteralPath $config).Hash
        '' | & cmd.exe /d /c ('"' + (Join-Path $installed 'refresh.cmd') + '"')
        Assert ($LASTEXITCODE -eq 0) 'installed double-click launcher succeeds'
        Assert ((Get-FileHash -LiteralPath $prompt).Hash -eq $installedPromptHash) 'launcher preserves customized prompt'
        Assert ((Get-FileHash -LiteralPath $config).Hash -eq $installedConfigHash) 'launcher preserves config'
        Pass 'real installed CMD entry with spaces in profile path'

        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $checkout 'install.ps1') -Rollback
        Assert ($LASTEXITCODE -eq 0) 'rollback succeeds'
        Assert ((Get-FileHash -LiteralPath $config).Hash -eq $configHash) 'rollback restores original config'
        Pass 'installer rollback restores original configuration'
    }

    Write-Host "All $passed checks passed."
}
finally {
    $env:USERPROFILE = $originalProfile
    Remove-Variable -Name CatalogTestResponse, CatalogTestNetworkError -Scope Global -ErrorAction SilentlyContinue
    # Delete only files created in this unique test directory, then empty folders.
    if (Test-Path -LiteralPath $root) {
        Get-ChildItem -LiteralPath $root -Recurse -File -Force | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force }
        Get-ChildItem -LiteralPath $root -Recurse -Directory -Force | Sort-Object { $_.FullName.Length } -Descending | ForEach-Object { [IO.Directory]::Delete($_.FullName) }
        [IO.Directory]::Delete($root)
    }
}
