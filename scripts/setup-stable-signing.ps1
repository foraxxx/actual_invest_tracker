# Run by the owner in a local PowerShell window; never in a chat/CI terminal.
# The script does not copy a key or password into the repository.
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Create', 'ConfigureGithub')]
    [string]$Mode,
    [Parameter(Mandatory = $true)]
    [string]$KeyDirectory,
    [Parameter(Mandatory = $true)]
    [string]$BackupDirectory1,
    [Parameter(Mandatory = $true)]
    [string]$BackupDirectory2
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$Repo = 'github.com/foraxxx/actual_invest_tracker'
$ReleaseEnvironment = 'invest-tracker-release'
$KeyName = 'invest-tracker-release.p12'
$AliasName = 'invest-tracker-release'
$PinName = 'INVEST_TRACKER_CERT_SHA256'
$KeySecret = 'INVEST_TRACKER_KEYSTORE_BASE64'
$PasswordSecret = 'INVEST_TRACKER_KEYSTORE_PASSWORD'

function Get-ProtectedDirectory([string]$Path) {
    $directory = Get-Item -LiteralPath $Path
    if (-not $directory.PSIsContainer -or $directory.PSProvider.Name -ne 'FileSystem') {
        throw 'Choose an existing private local directory.'
    }
    if ($directory.FullName.StartsWith('\\')) {
        throw 'Do not place the release key in a network/share location.'
    }
    $ancestor = $directory
    while ($null -ne $ancestor) {
        if (Test-Path -LiteralPath (Join-Path $ancestor.FullName '.git')) {
            throw 'The signing key and its backups must be outside any Git repository.'
        }
        if (($ancestor.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw 'Do not use linked or redirected folders for signing keys.'
        }
        $ancestor = $ancestor.Parent
    }
    return $directory.FullName
}

$directories = @(
    (Get-ProtectedDirectory $KeyDirectory),
    (Get-ProtectedDirectory $BackupDirectory1),
    (Get-ProtectedDirectory $BackupDirectory2)
)
if (@($directories | Sort-Object -Unique).Count -ne 3) {
    throw 'Choose three distinct protected directories, preferably on separate storage.'
}
$paths = @($directories | ForEach-Object { Join-Path $_ $KeyName })
$keyPath = $paths[0]
$backupPaths = @($paths[1], $paths[2])
$keytool = (Get-Command keytool -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source

function Confirm-Backups {
    foreach ($path in $paths) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw 'A required key copy is missing. Do not generate a replacement signing key.'
        }
    }
    $hashes = @($paths | ForEach-Object { (Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash })
    if (@($hashes | Sort-Object -Unique).Count -ne 1) {
        throw 'The key and backup copies differ. Resolve this locally before continuing.'
    }
}

if ($Mode -eq 'Create') {
    foreach ($path in $paths) {
        if (Test-Path -LiteralPath $path) {
            throw 'A key file already exists. Nothing was overwritten. Use the existing key or recover a verified copy.'
        }
    }
    Write-Host 'Use private, encrypted storage. Keep two independent backups; never send the key or password in chat.'
    Write-Host 'Choose a unique, strong ASCII passphrase (at least 12 characters).'
    if ((Read-Host 'Type CREATE to generate the permanent key and two backup copies') -cne 'CREATE') {
        throw 'Cancelled before key generation.'
    }
    $first = Read-Host 'Choose the key password' -AsSecureString
    $second = Read-Host 'Repeat the key password' -AsSecureString
    $bstr1 = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($first)
    $bstr2 = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($second)
    $newPassword = $null
    $repeat = $null
    $keyEnv = 'IT_LOCAL_SIGNING_' + [Guid]::NewGuid().ToString('N')
    $tempDirectory = Join-Path $directories[0] ('.it-signing-' + [Guid]::NewGuid().ToString('N'))
    $tempKey = Join-Path $tempDirectory $KeyName
    try {
        $newPassword = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr1)
        $repeat = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr2)
        if ($newPassword -cne $repeat -or $newPassword.Length -lt 12 -or
            $newPassword -cnotmatch '^[\x20-\x7e]+$') {
            throw 'Passwords differ or do not meet the length/ASCII requirements.'
        }
        [void][IO.Directory]::CreateDirectory($tempDirectory)
        [Environment]::SetEnvironmentVariable($keyEnv, $newPassword, 'Process')
        & $keytool -genkeypair -v -keystore $tempKey -storetype PKCS12 -alias $AliasName -keyalg RSA -keysize 3072 -validity 12000 -dname 'CN=Invest Tracker Release' '-storepass:env' $keyEnv '-keypass:env' $keyEnv
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $tempKey -PathType Leaf)) {
            throw 'Key generation did not complete. Do not overwrite any file; inspect locally.'
        }
        # The destination cannot be overwritten even if created concurrently.
        [IO.File]::Copy($tempKey, $keyPath, $false)
    } finally {
        [Environment]::SetEnvironmentVariable($keyEnv, $null, 'Process')
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr1)
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr2)
        $first.Dispose()
        $second.Dispose()
        $newPassword = $null
        $repeat = $null
        if (Test-Path -LiteralPath $tempDirectory -PathType Container) {
            if ((Test-Path -LiteralPath $keyPath -PathType Leaf) -and
                (Test-Path -LiteralPath $tempKey -PathType Leaf)) {
                if ((Get-FileHash -LiteralPath $keyPath).Hash -eq (Get-FileHash -LiteralPath $tempKey).Hash) {
                    [IO.File]::Delete($tempKey)
                    [IO.Directory]::Delete($tempDirectory, $false)
                }
            } elseif (-not (Test-Path -LiteralPath $tempKey)) {
                [IO.Directory]::Delete($tempDirectory, $false)
            }
            # On an incomplete copy, leave the protected temporary key in place
            # for local recovery instead of deleting the only generated copy.
        }
    }
    if (-not (Test-Path -LiteralPath $keyPath -PathType Leaf)) {
        throw 'Permanent key copy is missing. Recover the local temporary copy; do not generate another.'
    }
    foreach ($backup in $backupPaths) {
        [IO.File]::Copy($keyPath, $backup, $false)
    }
    Confirm-Backups
    Write-Host 'Three encrypted key copies verified identical. Store your passphrase separately and safely.'
    Write-Host 'Next: create the protected GitHub environment, then run this script in ConfigureGithub mode.'
    return
}

# Configure only after the owner has created the protected GitHub environment.
# No private material will be printed or stored in command-line arguments.
Confirm-Backups
$gh = (Get-Command gh -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
if ($env:GH_DEBUG) { throw 'Close debug logging and unset GH_DEBUG before configuring secrets.' }
& $gh auth status --hostname github.com
if ($LASTEXITCODE -ne 0) { throw 'Sign in to GitHub CLI on your computer, then retry.' }
$environmentData = & $gh api --hostname github.com "repos/foraxxx/actual_invest_tracker/environments/$ReleaseEnvironment"
if ($LASTEXITCODE -ne 0) { throw 'Create the protected GitHub environment first.' }
$deployment = $environmentData | ConvertFrom-Json
if ($null -eq $deployment.deployment_branch_policy -or
    -not $deployment.deployment_branch_policy.custom_branch_policies -or
    $deployment.deployment_branch_policy.protected_branches) {
    throw 'The environment must use selected deployment branches, not unrestricted or all protected branches.'
}
$policiesData = & $gh api --hostname github.com "repos/foraxxx/actual_invest_tracker/environments/$ReleaseEnvironment/deployment-branch-policies"
if ($LASTEXITCODE -ne 0) { throw 'Could not verify the deployment branch rules.' }
$policies = $policiesData | ConvertFrom-Json
if ($policies.total_count -ne 1 -or $policies.branch_policies[0].name -cne 'main' -or
    $policies.branch_policies[0].type -cne 'branch') {
    throw 'The protected environment must allow exactly the main branch and no tags.'
}

# Read existing names only, never retrieve secret values.
$secretData = & $gh secret list --repo $Repo --env $ReleaseEnvironment --json name
if ($LASTEXITCODE -ne 0) { throw 'Could not inspect release secret names.' }
$secretNames = @((($secretData -join [Environment]::NewLine) | ConvertFrom-Json) | ForEach-Object { $_.name })
$variableData = & $gh variable list --repo $Repo --env $ReleaseEnvironment --json name
if ($LASTEXITCODE -ne 0) { throw 'Could not inspect release variable names.' }
$variableNames = @((($variableData -join [Environment]::NewLine) | ConvertFrom-Json) | ForEach-Object { $_.name })
if (($PinName -notin $variableNames) -and (($KeySecret -in $secretNames) -or ($PasswordSecret -in $secretNames))) {
    throw 'Existing signing secrets have no certificate pin. Stop and reconcile them with the owner before changing anything.'
}

function Set-SecretFromStdin([string]$Name, [string]$Value) {
    if ($Name -notin @($KeySecret, $PasswordSecret)) { throw 'Invalid secret name.' }
    $start = New-Object System.Diagnostics.ProcessStartInfo
    $start.FileName = $gh
    $start.Arguments = "secret set $Name --repo $Repo --env $ReleaseEnvironment"
    $start.RedirectStandardInput = $true
    $start.UseShellExecute = $false
    $process = [Diagnostics.Process]::Start($start)
    try {
        # No password or base64 in argv, files, shell history, or console output.
        $process.StandardInput.Write($Value)
        $process.StandardInput.Close()
        $process.WaitForExit()
        if ($process.ExitCode -ne 0) { throw "GitHub refused to set $Name. Keep the existing key; retry configuration only." }
    } finally {
        $process.Dispose()
    }
}

$securePassword = Read-Host 'Enter the existing keystore password in this local window' -AsSecureString
$bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($securePassword)
$password = $null
$encoded = $null
$validationEnv = 'IT_LOCAL_SIGNING_' + [Guid]::NewGuid().ToString('N')
try {
    $password = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
    if ($password.Length -lt 12 -or $password -cnotmatch '^[\x20-\x7e]+$') {
        throw 'Use the strong ASCII passphrase chosen for this key, at least 12 characters.'
    }
    # keytool receives the password using a temporary local process environment
    # value (never a plaintext command-line argument). Erase it immediately.
    try {
        [Environment]::SetEnvironmentVariable($validationEnv, $password, 'Process')
        $certificateData = & $keytool '-J-Duser.language=en' '-J-Duser.country=US' -list -v -keystore $keyPath -storetype PKCS12 -alias $AliasName '-storepass:env' $validationEnv
        if ($LASTEXITCODE -ne 0) { throw 'Cannot open existing key with this password.' }
    } finally {
        [Environment]::SetEnvironmentVariable($validationEnv, $null, 'Process')
    }
    $certificateText = $certificateData -join [Environment]::NewLine
    if ($certificateText -notmatch '(?m)^Entry type: PrivateKeyEntry\s*$') { throw 'The alias does not contain a private key.' }
    $pinMatch = [regex]::Match($certificateText, '(?m)^\s*SHA256:\s*([0-9A-Fa-f:]{64,95})\s*$')
    if (-not $pinMatch.Success) { throw 'Cannot read public SHA-256 certificate fingerprint.' }
    $pin = $pinMatch.Groups[1].Value.Replace(':', '').ToUpperInvariant()
    if ($pin -cnotmatch '^[0-9A-F]{64}$') { throw 'Invalid public certificate fingerprint.' }
    if ($PinName -in $variableNames) {
        $previousPin = & $gh variable get $PinName --repo $Repo --env $ReleaseEnvironment
        if ($LASTEXITCODE -ne 0 -or ($previousPin.Trim().Replace(':', '').ToUpperInvariant()) -cne $pin) {
            throw 'The existing GitHub certificate pin does not match your key. Nothing was overwritten.'
        }
    }
    Write-Host "Public certificate SHA-256: $pin"
    Write-Host "Destination: $Repo / $ReleaseEnvironment (only main). Existing matching configuration will not be overwritten."
    if ((Read-Host 'Type CONFIGURE to store the encrypted signing key and password as protected GitHub Actions secrets') -cne 'CONFIGURE') {
        throw 'Cancelled before any GitHub write.'
    }
    if ($PinName -notin $variableNames) {
        & $gh variable set $PinName --repo $Repo --env $ReleaseEnvironment --body $pin
        if ($LASTEXITCODE -ne 0) { throw 'GitHub refused the public certificate pin.' }
    }
    if ($KeySecret -notin $secretNames) {
        $encoded = [Convert]::ToBase64String([IO.File]::ReadAllBytes($keyPath))
        Set-SecretFromStdin $KeySecret $encoded
        $encoded = $null
    }
    if ($PasswordSecret -notin $secretNames) {
        Set-SecretFromStdin $PasswordSecret $password
    }
    Write-Host 'Release certificate is pinned and both signing secret names are configured.'
    Write-Host 'If a previous partial configuration had a wrong secret, CI will fail safely; correct it locally, never change the key or public pin.'
    Write-Host 'Keep both backups and the password. Only the public fingerprint may be shared for verification.'
} finally {
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    $securePassword.Dispose()
    $password = $null
    $encoded = $null
}
