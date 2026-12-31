#Requires -Version 5.1
$ErrorActionPreference = "Stop"

$Repo = "hiunguyn/hcp-cli"
$Version = if ($env:HCP_VERSION) { $env:HCP_VERSION } else { "latest" }
$WintunUrl = "https://www.wintun.net/builds/wintun-0.14.1.zip"
$WintunSha256 = "07c256185d6ee3652e09fa55c0b673e2624b565e02c4b9091c79ca7d2f24ef51"

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw "Please run PowerShell as Administrator."
}

$rawArch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
switch ($rawArch.ToUpperInvariant()) {
    "AMD64" { $Arch = "amd64" }
    "ARM64" { $Arch = "arm64" }
    default { throw "Unsupported Windows architecture: $rawArch" }
}

$BaseUrl = if ($Version -eq "latest") {
    "https://github.com/$Repo/releases/latest/download"
} else {
    "https://github.com/$Repo/releases/download/$Version"
}

$InstallDir = Join-Path $env:ProgramFiles "hcp"
$TmpDir = Join-Path ([IO.Path]::GetTempPath()) ("hcp-install-" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $TmpDir -Force | Out-Null

try {
    $HcpAsset = "hcp-windows-$Arch.exe"
    $CliAsset = "hcp-cli-windows-$Arch.exe"

    Write-Host "Downloading $HcpAsset and $CliAsset ($Version)..."
    Invoke-WebRequest -UseBasicParsing -Uri "$BaseUrl/$HcpAsset" -OutFile (Join-Path $TmpDir $HcpAsset)
    Invoke-WebRequest -UseBasicParsing -Uri "$BaseUrl/$CliAsset" -OutFile (Join-Path $TmpDir $CliAsset)

    $SumsFile = Join-Path $TmpDir "SHA256SUMS.txt"
    try {
        Invoke-WebRequest -UseBasicParsing -Uri "$BaseUrl/SHA256SUMS.txt" -OutFile $SumsFile
        $Sums = Get-Content $SumsFile
        foreach ($asset in @($HcpAsset, $CliAsset)) {
            $line = $Sums | Where-Object { $_ -match ("\s+" + [regex]::Escape($asset) + "$") } | Select-Object -First 1
            if ($line) {
                $want = ($line -split "\s+")[0].ToLowerInvariant()
                $got = (Get-FileHash -Algorithm SHA256 -Path (Join-Path $TmpDir $asset)).Hash.ToLowerInvariant()
                if ($got -ne $want) {
                    throw "Checksum mismatch for $asset (got $got, want $want)"
                }
            }
        }
    } catch [System.Net.WebException] {
        Write-Warning "SHA256SUMS.txt not found; skipping checksum check."
    }

    $WintunZip = Join-Path $TmpDir "wintun.zip"
    $WintunExtract = Join-Path $TmpDir "wintun"
    Write-Host "Downloading wintun.dll..."
    Invoke-WebRequest -UseBasicParsing -Uri $WintunUrl -OutFile $WintunZip
    $gotWintun = (Get-FileHash -Algorithm SHA256 -Path $WintunZip).Hash.ToLowerInvariant()
    if ($gotWintun -ne $WintunSha256) {
        throw "Checksum mismatch for wintun.zip (got $gotWintun, want $WintunSha256)"
    }
    Expand-Archive -Path $WintunZip -DestinationPath $WintunExtract -Force
    $WintunDll = Join-Path $WintunExtract "wintun\bin\$Arch\wintun.dll"
    if (-not (Test-Path $WintunDll)) {
        throw "wintun.dll not found in archive at $WintunDll"
    }

    $ExistingSvc = Get-CimInstance Win32_Service -Filter "Name='Tailscale'" -ErrorAction SilentlyContinue
    if ($ExistingSvc -and ($ExistingSvc.PathName -notlike "*$InstallDir\hcp.exe*")) {
        throw "Existing 'Tailscale' service points to $($ExistingSvc.PathName). Uninstall official Tailscale first."
    }

    if ($ExistingSvc) {
        Stop-Service -Name "Tailscale" -Force -ErrorAction SilentlyContinue
    }

    New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
    Copy-Item -Force (Join-Path $TmpDir $HcpAsset) (Join-Path $InstallDir "hcp.exe")
    Copy-Item -Force (Join-Path $TmpDir $CliAsset) (Join-Path $InstallDir "hcp-cli.exe")
    Copy-Item -Force $WintunDll (Join-Path $InstallDir "wintun.dll")

    if (-not $ExistingSvc) {
        & (Join-Path $InstallDir "hcp.exe") install-system-daemon
    }
    Start-Service -Name "Tailscale"

    $machinePath = [Environment]::GetEnvironmentVariable("Path", "Machine")
    $parts = @()
    if ($machinePath) { $parts = $machinePath.Split(";", [StringSplitOptions]::RemoveEmptyEntries) }
    if ($parts -notcontains $InstallDir) {
        $newPath = ($parts + $InstallDir) -join ";"
        [Environment]::SetEnvironmentVariable("Path", $newPath, "Machine")
    }
    if (($env:Path.Split(";")) -notcontains $InstallDir) {
        $env:Path = "$env:Path;$InstallDir"
    }

    Write-Host "Installed hcp into $InstallDir successfully."

    if ($env:HCP_LOGIN_SERVER -or $env:HCP_AUTHKEY) {
        $upArgs = @("up")
        if ($env:HCP_LOGIN_SERVER) { $upArgs += "--login-server=$env:HCP_LOGIN_SERVER" }
        if ($env:HCP_AUTHKEY) { $upArgs += "--authkey=$env:HCP_AUTHKEY" }
        if ($env:HCP_HOSTNAME) { $upArgs += "--hostname=$env:HCP_HOSTNAME" }
        & (Join-Path $InstallDir "hcp-cli.exe") @upArgs
    } else {
        Write-Host "Next: hcp-cli.exe up --login-server=https://<control-server-url>"
    }
} finally {
    Remove-Item -Recurse -Force $TmpDir -ErrorAction SilentlyContinue
}
