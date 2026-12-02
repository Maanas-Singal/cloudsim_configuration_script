<#
.SYNOPSIS
  Downloads, installs and configures CloudSim (latest release) and everything it needs
  inside C:\Alpha : JDK, Maven, Eclipse IDE, environment variables, workspace.

.USAGE
  Right-click PowerShell -> Run as Administrator (recommended), then:
    Set-ExecutionPolicy -Scope Process Bypass -Force
    .\Setup-CloudSim.ps1
  Works without admin too (then variables are set for your user only).
#>

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'      # much faster downloads
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# ----------------------------- Settings ---------------------------------
$Root      = 'C:\Alpha'
$JavaMajor = 21                                   # LTS; satisfies CloudSim + latest Eclipse
$Dirs = @{
    Downloads = "$Root\downloads"
    Java      = "$Root\java"
    Maven     = "$Root\maven"
    Eclipse   = "$Root\eclipse"
    CloudSim  = "$Root\cloudsim"
    Lib       = "$Root\lib"
    Workspace = "$Root\workspace"
}
$JavaHome  = "$($Dirs.Java)\jdk"
$MavenHome = "$($Dirs.Maven)\apache-maven"

$IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
           ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$EnvScope = if ($IsAdmin) { 'Machine' } else { 'User' }

function Step($m) { Write-Host "`n=== $m ===" -ForegroundColor Cyan }
function Info($m) { Write-Host "    $m" -ForegroundColor Gray }

function Download($url, $dest) {
    Info "Downloading $url"
    Invoke-WebRequest -Uri $url -OutFile $dest -UseBasicParsing -Headers @{ 'User-Agent' = 'Alpha-Setup' }
    if (-not (Test-Path $dest) -or (Get-Item $dest).Length -lt 1MB) { throw "Download failed or file too small: $url" }
}

# Extract a zip and move its single top-level folder to $target
function Expand-ToFolder($zip, $target) {
    $tmp = Join-Path $Dirs.Downloads ("x_" + [guid]::NewGuid().ToString('N').Substring(0,8))
    Expand-Archive -Path $zip -DestinationPath $tmp -Force
    $inner = Get-ChildItem $tmp
    if (Test-Path $target) { Remove-Item $target -Recurse -Force }
    if ($inner.Count -eq 1 -and $inner[0].PSIsContainer) { Move-Item $inner[0].FullName $target }
    else { Move-Item $tmp $target; return }
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

function Add-ToPath($dir) {
    $cur = [Environment]::GetEnvironmentVariable('Path', $EnvScope)
    $parts = @($cur -split ';' | Where-Object { $_ })
    if ($parts -notcontains $dir) {
        [Environment]::SetEnvironmentVariable('Path', (($parts + $dir) -join ';'), $EnvScope)
    }
    if (($env:Path -split ';') -notcontains $dir) { $env:Path = "$dir;$env:Path" }
}

# ----------------------------- 1. Folders -------------------------------
Step "Creating folder structure in $Root"
$Dirs.Values | ForEach-Object { New-Item -ItemType Directory -Path $_ -Force | Out-Null }

# ----------------------------- 2. Java JDK ------------------------------
Step "Installing Java JDK $JavaMajor (Eclipse Temurin)"
if (-not (Test-Path "$JavaHome\bin\java.exe")) {
    $zip = "$($Dirs.Downloads)\jdk$JavaMajor.zip"
    Download "https://api.adoptium.net/v3/binary/latest/$JavaMajor/ga/windows/x64/jdk/hotspot/normal/eclipse" $zip
    Expand-ToFolder $zip $JavaHome
} else { Info "JDK already present, skipping." }

[Environment]::SetEnvironmentVariable('JAVA_HOME', $JavaHome, $EnvScope)
$env:JAVA_HOME = $JavaHome
Add-ToPath "$JavaHome\bin"
& "$JavaHome\bin\java.exe" -version

# ----------------------------- 3. Maven ---------------------------------
Step "Installing latest Apache Maven 3.x"
if (-not (Test-Path "$MavenHome\bin\mvn.cmd")) {
    $meta = [xml](Invoke-WebRequest -UseBasicParsing "https://repo.maven.apache.org/maven2/org/apache/maven/apache-maven/maven-metadata.xml").Content
    $mvnVer = $meta.metadata.versioning.versions.version |
        Where-Object { $_ -match '^3\.\d+\.\d+$' } |
        Sort-Object { [version]$_ } | Select-Object -Last 1
    Info "Maven version: $mvnVer"
    $zip = "$($Dirs.Downloads)\maven.zip"
    Download "https://repo.maven.apache.org/maven2/org/apache/maven/apache-maven/$mvnVer/apache-maven-$mvnVer-bin.zip" $zip
    Expand-ToFolder $zip $MavenHome
} else { Info "Maven already present, skipping." }

[Environment]::SetEnvironmentVariable('MAVEN_HOME', $MavenHome, $EnvScope)
[Environment]::SetEnvironmentVariable('M2_HOME',    $MavenHome, $EnvScope)
$env:MAVEN_HOME = $MavenHome
Add-ToPath "$MavenHome\bin"
& "$MavenHome\bin\mvn.cmd" -version

# ----------------------------- 4. CloudSim ------------------------------
Step "Downloading latest CloudSim release from GitHub"
$rel = $null
foreach ($repo in 'Cloudslab/cloudsim', 'cloudbus/cloudsim') {
    try {
        $rels = Invoke-RestMethod "https://api.github.com/repos/$repo/releases?per_page=10" -Headers @{ 'User-Agent' = 'Alpha-Setup' }
        $rel  = $rels | Where-Object { -not $_.draft } | Select-Object -First 1
        if ($rel) { break }
    } catch { Info "Repo $repo not available: $($_.Exception.Message)" }
}
if (-not $rel) {   # last-resort fallback: known latest release
    Info "GitHub API lookup failed, falling back to tag 7.0.1"
    $rel = [pscustomobject]@{ tag_name = '7.0.1'; zipball_url = 'https://github.com/Cloudslab/cloudsim/archive/refs/tags/7.0.1.zip' }
}
Info "CloudSim release: $($rel.tag_name)"

$csZip = "$($Dirs.Downloads)\cloudsim.zip"
Download $rel.zipball_url $csZip
Expand-ToFolder $csZip $Dirs.CloudSim

Step "Building CloudSim with Maven (downloads all library dependencies, a few minutes)"
Push-Location $Dirs.CloudSim
try {
    & "$MavenHome\bin\mvn.cmd" -B "-DskipTests=true" "-Dmaven.javadoc.skip=true" clean install
    if ($LASTEXITCODE -ne 0) { throw "Maven build failed (exit $LASTEXITCODE)." }

    # Collect the jars + runtime dependencies into C:\Alpha\lib for non-Maven use
    & "$MavenHome\bin\mvn.cmd" -B dependency:copy-dependencies -pl modules/cloudsim "-DoutputDirectory=$($Dirs.Lib)"
    Get-ChildItem "modules\cloudsim\target\cloudsim-*.jar" |
        Where-Object { $_.Name -notmatch 'sources|javadoc|tests' } |
        Copy-Item -Destination $Dirs.Lib -Force
} finally { Pop-Location }

[Environment]::SetEnvironmentVariable('CLOUDSIM_HOME', $Dirs.CloudSim, $EnvScope)
$env:CLOUDSIM_HOME = $Dirs.CloudSim

# ----------------------------- 5. Eclipse IDE ---------------------------
Step "Installing latest Eclipse IDE for Java Developers"
$ecl = "$($Dirs.Eclipse)\eclipse"
if (-not (Test-Path "$ecl\eclipse.exe")) {
    $found = $null
    foreach ($year in 2028..2024) {
        foreach ($mon in '12','09','06','03') {
            $rel2 = "$year-$mon"
            $u = "https://download.eclipse.org/technology/epp/downloads/release/$rel2/R/eclipse-java-$rel2-R-win32-x86_64.zip"
            try {
                $r = Invoke-WebRequest -Uri $u -Method Head -UseBasicParsing -ErrorAction Stop
                if ($r.StatusCode -eq 200) { $found = @{ Url = $u; Ver = $rel2 }; break }
            } catch { }
        }
        if ($found) { break }
    }
    if (-not $found) { throw "Could not locate an Eclipse release to download." }
    Info "Eclipse release: $($found.Ver)"
    $zip = "$($Dirs.Downloads)\eclipse.zip"
    Download $found.Url $zip
    Expand-ToFolder $zip $ecl
} else { Info "Eclipse already present, skipping." }

# Point Eclipse at our JDK (the -vm option must come before -vmargs)
$ini = "$ecl\eclipse.ini"
$iniText = Get-Content $ini
if ($iniText -notcontains '-vm') {
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($line in $iniText) {
        if ($line -eq '-vmargs') { $out.Add('-vm'); $out.Add("$JavaHome\bin\javaw.exe") }
        $out.Add($line)
    }
    Set-Content -Path $ini -Value $out -Encoding ASCII
}

# Desktop shortcut opening the Alpha workspace
$lnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Eclipse (Alpha).lnk'
$ws  = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
$ws.TargetPath       = "$ecl\eclipse.exe"
$ws.Arguments        = "-data `"$($Dirs.Workspace)`""
$ws.WorkingDirectory = $ecl
$ws.Save()

# ----------------------------- 6. Verify --------------------------------
Step "Verification"
$jar = Get-ChildItem $Dirs.Lib -Filter 'cloudsim-*.jar' | Select-Object -First 1
Info "JAVA_HOME     = $JavaHome"
Info "MAVEN_HOME    = $MavenHome"
Info "CLOUDSIM_HOME = $($Dirs.CloudSim)"
Info "CloudSim jar  = $($jar.FullName)"
Info "Env scope     = $EnvScope"

Write-Host @"

All done. Everything lives in $Root
  java\       JDK $JavaMajor
  maven\      Apache Maven
  eclipse\    Eclipse IDE (shortcut on Desktop: 'Eclipse (Alpha)')
  cloudsim\   CloudSim $($rel.tag_name) source, built and installed
  lib\        cloudsim jar + dependency jars
  workspace\  Eclipse workspace

Next steps in Eclipse:
  File > Import > Maven > Existing Maven Projects > select $($Dirs.CloudSim)
  Then run any class in cloudsim-examples (e.g. org.cloudbus.cloudsim.examples.CloudSimExample1).

Open a NEW terminal so the updated PATH / JAVA_HOME take effect.
"@ -ForegroundColor Green
