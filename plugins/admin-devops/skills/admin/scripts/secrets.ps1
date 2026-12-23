#Requires -Version 5.1
<#
.SYNOPSIS
    Admin Secrets - multi-backend secrets management (PowerShell)
.DESCRIPTION
    Supports three backends: infisical (cloud), vault (age-encrypted), env (plaintext).
    Uses satellite ~/.admin/.env to resolve backend, paths, and Infisical config.
.EXAMPLE
    .\secrets.ps1 HCLOUD_TOKEN              # Get from current backend
    .\secrets.ps1 -List                     # List all keys
    .\secrets.ps1 -Export                   # KEY=value format
    .\secrets.ps1 -Source                   # PowerShell $env: format
    .\secrets.ps1 -Decrypt                  # Show vault plaintext
    .\secrets.ps1 -Encrypt path.env         # Add/update keys from a file (keeps the rest)
    .\secrets.ps1 -Status                   # Show backend status
    .\secrets.ps1 -Backend infisical -List  # Force Infisical backend
    .\secrets.ps1 -MigrateToInfisical       # Push vault -> Infisical
#>

[CmdletBinding(DefaultParameterSetName = 'GetKey')]
param(
    [Parameter(Position = 0, ParameterSetName = 'GetKey')]
    [string]$KeyName,

    [Parameter(ParameterSetName = 'List')]
    [switch]$List,

    [Parameter(ParameterSetName = 'Export')]
    [switch]$Export,

    [Parameter(ParameterSetName = 'Source')]
    [switch]$Source,

    [Parameter(ParameterSetName = 'Decrypt')]
    [switch]$Decrypt,

    [Parameter(ParameterSetName = 'Encrypt')]
    [string]$Encrypt,

    [Parameter(ParameterSetName = 'Status')]
    [switch]$Status,

    [Parameter(ParameterSetName = 'Migrate')]
    [switch]$MigrateToInfisical,

    [Parameter(ParameterSetName = 'Help')]
    [switch]$Help,

    [Parameter()]
    [ValidateSet('infisical', 'vault', 'env')]
    [string]$Backend,

    [Parameter()]
    [string]$Path,

    [Parameter()]
    [Alias('ProjectSlug')]
    [string]$Project
)

# --- Resolve paths ---
function Get-AdminRoot {
    if ($env:ADMIN_ROOT) { return $env:ADMIN_ROOT }
    $satelliteEnv = Join-Path $HOME ".admin\.env"
    if (Test-Path $satelliteEnv) {
        $match = Select-String -Path $satelliteEnv -Pattern "^ADMIN_ROOT=(.+)$" | Select-Object -First 1
        if ($match) { return $match.Matches.Groups[1].Value }
    }
    return Join-Path $HOME ".admin"
}

function Resolve-AgeKey {
    if ($env:AGE_KEY_PATH) { return $env:AGE_KEY_PATH }
    $satelliteEnv = Join-Path $HOME ".admin\.env"
    if (Test-Path $satelliteEnv) {
        $match = Select-String -Path $satelliteEnv -Pattern "^AGE_KEY_PATH=(.+)$" | Select-Object -First 1
        if ($match) {
            $keyPath = $match.Matches.Groups[1].Value
            # Convert WSL paths to Windows paths (e.g., /mnt/c/Users/... -> C:\Users\...)
            if ($keyPath -match '^/mnt/([a-z])/(.+)$') {
                $keyPath = "$($matches[1].ToUpper()):\$($matches[2] -replace '/', '\')"
            }
            return $keyPath
        }
    }
    return Join-Path $HOME ".age\key.txt"
}

$AdminRoot = Get-AdminRoot
$AgeKey = Resolve-AgeKey
$VaultFile = Join-Path $AdminRoot "vault.age"

# --- Backend resolution ---
function Resolve-SecretsBackend {
    if ($Backend) { return $Backend }
    if ($env:ADMIN_SECRETS_BACKEND) { return $env:ADMIN_SECRETS_BACKEND }
    $satelliteEnv = Join-Path $HOME ".admin\.env"
    if (Test-Path $satelliteEnv) {
        $match = Select-String -Path $satelliteEnv -Pattern "^ADMIN_SECRETS_BACKEND=(.+)$" | Select-Object -First 1
        if ($match) { return $match.Matches.Groups[1].Value }
    }
    return "vault"
}

function Resolve-InfisicalProjectId {
    if ($env:INFISICAL_PROJECT_ID) { return $env:INFISICAL_PROJECT_ID }
    $satelliteEnv = Join-Path $HOME ".admin\.env"
    if (Test-Path $satelliteEnv) {
        $match = Select-String -Path $satelliteEnv -Pattern "^INFISICAL_PROJECT_ID=(.+)$" | Select-Object -First 1
        if ($match) { return $match.Matches.Groups[1].Value }
    }
    return $null
}

function Resolve-InfisicalEnv {
    if ($env:INFISICAL_ENVIRONMENT) { return $env:INFISICAL_ENVIRONMENT }
    $satelliteEnv = Join-Path $HOME ".admin\.env"
    if (Test-Path $satelliteEnv) {
        $match = Select-String -Path $satelliteEnv -Pattern "^INFISICAL_ENVIRONMENT=(.+)$" | Select-Object -First 1
        if ($match) { return $match.Matches.Groups[1].Value }
    }
    return "prod"
}

$SecretsBackend = Resolve-SecretsBackend

# --- Project slug resolution ---
$ProjectsFile = Join-Path $AdminRoot "config\infisical-projects.json"

function Resolve-ProjectSlug {
    param([string]$Slug)
    if (Test-Path $ProjectsFile) {
        try {
            $config = Get-Content $ProjectsFile -Raw | ConvertFrom-Json
            $pid = $config.projects.$Slug.id
            if ($pid) { return $pid }
        } catch {}
    }
    if ($Slug -match '^[0-9a-f-]{36}$') { return $Slug }
    $envVarName = "INFISICAL_PROJECT_ID_" + ($Slug.ToUpper() -replace '-', '_')
    $envVal = [Environment]::GetEnvironmentVariable($envVarName)
    if ($envVal) { return $envVal }
    Write-Error "Cannot resolve project slug '$Slug'"
    return $null
}

# Resolve --Project flag to project ID override
$ProjectIdOverride = $null
if ($Project) {
    $ProjectIdOverride = Resolve-ProjectSlug -Slug $Project
    if (-not $ProjectIdOverride) { exit 1 }
}

# --- Infisical operations ---
function Test-InfisicalReady {
    if (-not (Get-Command infisical -ErrorAction SilentlyContinue)) {
        Write-Error "infisical CLI not installed. See: https://infisical.com/docs/cli/overview"
        return $false
    }
    $projectId = Resolve-InfisicalProjectId
    if (-not $projectId) {
        Write-Error "INFISICAL_PROJECT_ID not set in satellite .env or environment"
        return $false
    }
    return $true
}

function Get-InfisicalSecret {
    param([string]$Key)
    $projectId = if ($ProjectIdOverride) { $ProjectIdOverride } else { Resolve-InfisicalProjectId }
    $envSlug = Resolve-InfisicalEnv
    $args = @("secrets", "get", $Key, "--projectId", $projectId, "--env", $envSlug, "--plain")
    if ($Path) { $args += @("--path", $Path) }
    & infisical @args 2>$null
}

function Get-InfisicalKeys {
    $projectId = if ($ProjectIdOverride) { $ProjectIdOverride } else { Resolve-InfisicalProjectId }
    $envSlug = Resolve-InfisicalEnv
    $args = @("secrets", "--projectId", $projectId, "--env", $envSlug)
    if ($Path) { $args += @("--path", $Path) }
    $output = & infisical @args 2>$null
    $output | Select-Object -Skip 1 | ForEach-Object { ($_ -split '\s+')[1] } | Where-Object { $_ } | Sort-Object
}

function Get-InfisicalExport {
    $projectId = if ($ProjectIdOverride) { $ProjectIdOverride } else { Resolve-InfisicalProjectId }
    $envSlug = Resolve-InfisicalEnv
    $args = @("export", "--projectId", $projectId, "--env", $envSlug, "--format=dotenv")
    if ($Path) { $args += @("--path", $Path) }
    & infisical @args 2>$null
}

# --- Fallback wrappers ---
function Get-SecretWithFallback {
    param([string]$Key)
    $value = $null
    switch ($SecretsBackend) {
        'infisical' {
            if (Test-InfisicalReady) {
                $value = Get-InfisicalSecret -Key $Key
            }
            if (-not $value -and (Test-Path $VaultFile) -and (Test-Path $AgeKey)) {
                $lines = Invoke-DecryptVault
                foreach ($line in $lines) {
                    if ($line -match "^${Key}=(.*)$") { $value = $matches[1] -replace '^["'']|["'']$'; break }
                }
            }
        }
        'vault' {
            $value = Get-SecretValue -Key $Key
            return $value
        }
        'env' {
            $masterEnv = Join-Path $AdminRoot ".env"
            if (Test-Path $masterEnv) {
                $match = Select-String -Path $masterEnv -Pattern "^${Key}=(.+)$" | Select-Object -First 1
                if ($match) { $value = $match.Matches.Groups[1].Value }
            }
        }
    }
    if (-not $value) {
        Write-Error "Secret '$Key' not found (backend: $SecretsBackend)"
        exit 1
    }
    return $value
}

function Get-KeysWithFallback {
    switch ($SecretsBackend) {
        'infisical' {
            if (Test-InfisicalReady) { return Get-InfisicalKeys }
            return Get-SecretKeys
        }
        'vault' { return Get-SecretKeys }
        'env' {
            $masterEnv = Join-Path $AdminRoot ".env"
            if (Test-Path $masterEnv) {
                Get-Content $masterEnv | Where-Object { $_ -notmatch '^\s*#' -and $_ -match '=' } |
                    ForEach-Object { ($_ -split '=', 2)[0] } | Sort-Object
            }
        }
    }
}

function Get-ExportWithFallback {
    switch ($SecretsBackend) {
        'infisical' {
            if (Test-InfisicalReady) { return Get-InfisicalExport }
            return Get-SecretExport
        }
        'vault' { return Get-SecretExport }
        'env' {
            $masterEnv = Join-Path $AdminRoot ".env"
            if (Test-Path $masterEnv) {
                Get-Content $masterEnv | Where-Object { $_ -notmatch '^\s*#' -and $_ -notmatch '^\s*$' -and $_ -match '=' }
            }
        }
    }
}

function Invoke-MigrateToInfisical {
    Assert-AgeKey
    Assert-Vault
    if (-not (Test-InfisicalReady)) { exit 1 }

    $projectId = Resolve-InfisicalProjectId
    $envSlug = Resolve-InfisicalEnv
    Write-Host "Migrating vault secrets to Infisical..."
    $count = 0

    $lines = Invoke-DecryptVault
    foreach ($line in $lines) {
        if ($line -match '^\s*#' -or $line -notmatch '=') { continue }
        $key = ($line -split '=', 2)[0]
        $val = ($line -split '=', 2)[1]
        Write-Host -NoNewline "  $key... "
        try {
            & infisical secrets set "${key}=${val}" --projectId $projectId --env $envSlug 2>$null | Out-Null
            Write-Host "OK"
            $count++
        } catch {
            Write-Host "FAILED" -ForegroundColor Red
        }
    }
    Write-Host ""
    Write-Host "Migrated $count secrets to Infisical (project: $projectId, env: $envSlug)"
    Write-Host ""
    Write-Host "Next steps:"
    Write-Host "  1. Verify: .\secrets.ps1 -Backend infisical -List"
    Write-Host "  2. Update satellite .env: ADMIN_SECRETS_BACKEND=infisical"
    Write-Host "  3. Keep vault.age as offline fallback"
}

# --- Validation ---
function Assert-AgeKey {
    if (-not (Test-Path $AgeKey)) {
        Write-Error "Age key not found at $AgeKey`nGenerate one with: age-keygen -o $AgeKey"
        exit 1
    }
}

function Assert-Vault {
    if (-not (Test-Path $VaultFile)) {
        Write-Error "Vault not found at $VaultFile`nCreate one with: .\secrets.ps1 -Encrypt path\to\.env"
        exit 1
    }
}

# --- Core operations ---
function Invoke-DecryptVault {
    Assert-AgeKey
    Assert-Vault
    & age --decrypt -i $AgeKey $VaultFile 2>$null
}

function Get-SecretValue {
    param([string]$Key)
    $lines = Invoke-DecryptVault
    foreach ($line in $lines) {
        if ($line -match "^${Key}=(.*)$") {
            return $matches[1] -replace '^["'']|["'']$'
        }
    }
    Write-Error "Secret '$Key' not found in vault"
    exit 1
}

function Get-SecretKeys {
    $lines = Invoke-DecryptVault
    $lines | Where-Object { $_ -notmatch '^\s*#' -and $_ -notmatch '^\s*$' -and $_ -match '=' } |
        ForEach-Object { ($_ -split '=', 2)[0] } | Sort-Object
}

function Get-SecretExport {
    $lines = Invoke-DecryptVault
    $lines | Where-Object { $_ -notmatch '^\s*#' -and $_ -notmatch '^\s*$' -and $_ -match '=' }
}

# Run age with raw UTF-8 on stdin/stdout. A PowerShell pipeline would re-encode
# non-ASCII secrets, and a temp file would leave the vault on disk in plaintext.
function Invoke-AgeText {
    param([string]$Arguments, [string]$InputText)
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = (Get-Command age -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    $psi.Arguments = $Arguments
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.StandardOutputEncoding = $utf8
    $proc = [System.Diagnostics.Process]::Start($psi)
    $reader = $proc.StandardOutput.ReadToEndAsync()
    if ($InputText) {
        $bytes = $utf8.GetBytes($InputText)
        $proc.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
        $proc.StandardInput.BaseStream.Flush()
    }
    $proc.StandardInput.Close()
    $text = $reader.Result
    $proc.WaitForExit()
    if ($proc.ExitCode -ne 0) { throw "age exited with code $($proc.ExitCode)" }
    return $text
}

function Get-EnvLineKey {
    param([string]$Line)
    if ($Line -cmatch '^([^#=\s][^=\s]*)=') { return $matches[1] }
    return ''
}

function Test-EnvLineBlank {
    param([string]$Line)
    return ($Line -replace '^[^=]*=') -match '^\s*(""|'''')?(\s+#.*)?\s*$'
}

# Encrypt a file into the vault. An existing vault is merged into, never replaced.
function Invoke-EncryptFile {
    param([string]$InputFile)
    if (-not (Test-Path -LiteralPath $InputFile -PathType Leaf)) {
        Write-Error "File not found: $InputFile"
        exit 1
    }
    Assert-AgeKey
    $InputFile = (Resolve-Path -LiteralPath $InputFile).ProviderPath
    $tmp = "$VaultFile.tmp.$PID"
    try {
        $publicKey = & age-keygen -y $AgeKey
        if (-not $publicKey) { throw "Cannot read the public key from $AgeKey" }

        # ReadAllLines drops any BOM and CRLF, which would hide keys from lookups
        $incoming = [System.IO.File]::ReadAllLines($InputFile)
        # Case-sensitive, unlike @{}
        $have = New-Object 'System.Collections.Generic.Dictionary[string,bool]'
        $seen = New-Object 'System.Collections.Generic.HashSet[string]'
        foreach ($line in $incoming) {
            $key = Get-EnvLineKey $line
            if ($key) { $have[$key] = Test-EnvLineBlank $line } else { [void]$seen.Add($line) }
        }
        if ($have.Count -eq 0) { throw "No KEY=value lines in $InputFile" }

        $merged = New-Object 'System.Collections.Generic.List[string]'
        $vaultExists = Test-Path -LiteralPath $VaultFile
        if ($vaultExists) {
            try { $existing = Invoke-AgeText "--decrypt -i `"$AgeKey`" `"$VaultFile`"" }
            catch { throw "Cannot decrypt existing $VaultFile, so its keys would be lost ($_)" }
            $lost = @()
            foreach ($line in ($existing.TrimEnd("`r", "`n") -split '\r?\n')) {
                $key = Get-EnvLineKey $line
                if (-not $key) {
                    if (-not $seen.Contains($line)) { $merged.Add($line) }
                } elseif (-not $have.ContainsKey($key)) {
                    $merged.Add($line)
                } elseif ($have[$key] -and -not (Test-EnvLineBlank $line)) {
                    $lost += $key
                }
            }
            if ($lost) {
                throw "Input has no value for keys already stored: $($lost -join ', '). Remove those lines from the input"
            }
        }
        foreach ($line in $incoming) { $merged.Add($line) }
        $content = ($merged -join "`n") + "`n"

        # Encrypt beside the vault and read it back before touching the vault
        [void](Invoke-AgeText "-e -r $publicKey -a -o `"$tmp`"" $content)
        if ((Invoke-AgeText "--decrypt -i `"$AgeKey`" `"$tmp`"") -cne $content) {
            throw "Encrypted copy did not verify"
        }

        if ($vaultExists) {
            $base = "$VaultFile.bak-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
            $backup = $base
            $n = 1
            while (Test-Path -LiteralPath $backup) { $backup = "$base-$n"; $n++ }
            [System.IO.File]::Copy($VaultFile, $backup)
            Write-Host "Backup: $backup"
        }
    } catch {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        Write-Error "$_. Vault not changed."
        exit 1
    }
    try {
        [System.IO.File]::Copy($tmp, $VaultFile, $true)
    } catch {
        Write-Error "Could not write ${VaultFile}: $_. Restore it from the newest vault.age.bak-* file if needed."
        exit 1
    } finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
    $total = @($merged | Where-Object { Get-EnvLineKey $_ }).Count
    Write-Host "Encrypted: $InputFile -> $VaultFile ($($have.Count) from input, $total in vault)"
}

function Show-VaultStatus {
    Write-Host "Admin Secrets Status"
    Write-Host ("-" * 36)
    Write-Host "Backend:     $SecretsBackend"
    Write-Host ""

    # Infisical status
    if ($SecretsBackend -eq 'infisical' -or (Get-Command infisical -ErrorAction SilentlyContinue)) {
        Write-Host "Infisical:"
        if (Get-Command infisical -ErrorAction SilentlyContinue) {
            $projectId = Resolve-InfisicalProjectId
            $envSlug = Resolve-InfisicalEnv
            Write-Host "  CLI:       installed"
            Write-Host "  Project:   $(if ($projectId) { $projectId } else { 'not set' })"
            Write-Host "  Env:       $envSlug"
            if ($projectId) {
                try {
                    & infisical secrets --projectId $projectId --env $envSlug 2>$null | Out-Null
                    Write-Host "  Auth:      OK"
                } catch {
                    Write-Host "  Auth:      FAILED (run: infisical login)" -ForegroundColor Red
                }
            }
        } else {
            Write-Host "  CLI:       NOT INSTALLED" -ForegroundColor Yellow
        }
        Write-Host ""
    }

    Write-Host "Age key:     $AgeKey"
    if (Test-Path $AgeKey) {
        $publicKey = & age-keygen -y $AgeKey 2>$null
        Write-Host "  Status:    OK"
        Write-Host "  Public:    $publicKey"
    } else {
        Write-Host "  Status:    MISSING" -ForegroundColor Red
    }

    Write-Host ""
    Write-Host "Vault:       $VaultFile"
    if (Test-Path $VaultFile) {
        $size = (Get-Item $VaultFile).Length
        Write-Host "  Status:    OK ($size bytes)"
        try {
            $count = (Invoke-DecryptVault | Where-Object { $_ -match '=' -and $_ -notmatch '^\s*#' }).Count
            Write-Host "  Secrets:   $count"
        } catch {
            Write-Host "  Secrets:   ? (decrypt failed)"
        }
    } else {
        Write-Host "  Status:    NOT CREATED" -ForegroundColor Yellow
    }

    Write-Host ""
    Write-Host "Satellite:   $(Join-Path $HOME '.admin\.env')"
    $satelliteEnv = Join-Path $HOME ".admin\.env"
    if (Test-Path $satelliteEnv) {
        Write-Host "  ADMIN_ROOT=$AdminRoot"
        $vaultMatch = Select-String -Path $satelliteEnv -Pattern "^ADMIN_VAULT=(.+)$" | Select-Object -First 1
        $vaultMode = if ($vaultMatch) { $vaultMatch.Matches.Groups[1].Value } else { "not set" }
        Write-Host "  ADMIN_VAULT=$vaultMode"
        $backendMatch = Select-String -Path $satelliteEnv -Pattern "^ADMIN_SECRETS_BACKEND=(.+)$" | Select-Object -First 1
        $backendMode = if ($backendMatch) { $backendMatch.Matches.Groups[1].Value } else { "not set" }
        Write-Host "  ADMIN_SECRETS_BACKEND=$backendMode"
    } else {
        Write-Host "  Status:    MISSING" -ForegroundColor Red
    }
}

function Show-Help {
    Write-Host @"
Admin Vault - age-encrypted secrets management (PowerShell)

Usage:
  .\secrets.ps1 KEY                - Get value for KEY
  .\secrets.ps1 -List              - List all secret keys
  .\secrets.ps1 -Export            - Export all secrets (KEY=value format)
  .\secrets.ps1 -Source            - Output for PowerShell env (set-item)
  .\secrets.ps1 -Decrypt           - Decrypt and display all secrets
  .\secrets.ps1 -Encrypt FILE      - Add/update keys from FILE (keeps the rest)
  .\secrets.ps1 -Status            - Show vault status and paths
  .\secrets.ps1 -Help              - Show this help

Examples:
  .\secrets.ps1 HCLOUD_TOKEN              # Get Hetzner API token
  `$token = .\secrets.ps1 HCLOUD_TOKEN    # Store in variable
  .\secrets.ps1 -Source | Invoke-Expression  # Load all to env

Files:
  Key:       $AgeKey
  Vault:     $VaultFile
"@
}

# --- Main ---
if ($Help) { Show-Help; return }
if ($Status) { Show-VaultStatus; return }
if ($MigrateToInfisical) { Invoke-MigrateToInfisical; return }
if ($List) { Get-KeysWithFallback; return }
if ($Export) { Get-ExportWithFallback; return }
if ($Decrypt) { Invoke-DecryptVault; return }
if ($Encrypt) { Invoke-EncryptFile -InputFile $Encrypt; return }
if ($Source) {
    Get-ExportWithFallback | ForEach-Object {
        if ($_ -match '^([A-Za-z_][A-Za-z0-9_]*)=(.*)$') {
            $val = $matches[2] -replace '^["'']|["'']$'
            "`$env:$($matches[1]) = '$val'"
        }
    }
    return
}

if ($KeyName) {
    Get-SecretWithFallback -Key $KeyName
    return
}

Write-Host "Usage: .\secrets.ps1 KEY | -List | -Export | -Source | -Decrypt | -Encrypt FILE | -Status | -Backend | -MigrateToInfisical | -Help" -ForegroundColor Yellow
exit 1
