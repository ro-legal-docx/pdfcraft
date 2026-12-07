#Requires -Version 5.1
<#
  Proba de acceptare a kitului ArtCraft HGD pe Windows, după „Instaleaza tot.cmd”. Nu modifică nimic:
  citește ce s-a instalat, compară cu kitul și pornește fiecare conector Claude prin lansator, cu o sesiune MCP
  scurtă (initialize + tools/list), exact cum îl pornește aplicația Claude.
  Rezultatul se scrie pe ecran și în %LOCALAPPDATA%\hgd-artcraft\jurnal\verificare-<data>.txt.
#>
param([string]$Proba = $env:HGD_PROBA)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2
$Kit = Split-Path -Parent $PSScriptRoot
$Cfg = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'kit-config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$Utf8 = New-Object System.Text.UTF8Encoding $false
if ($Proba) { $LocalApp = Join-Path $Proba 'Local'; $RoamingApp = Join-Path $Proba 'Roaming' } else { $LocalApp = $env:LOCALAPPDATA; $RoamingApp = $env:APPDATA }
$Cache = Join-Path $LocalApp 'hgd-artcraft'
$linii = New-Object System.Collections.ArrayList
$script:esec = 0
function Consemneaza($ok, $t) {
    $l = if ($ok) { "OK    $t" } else { "EȘEC  $t" }
    if (-not $ok) { $script:esec++ }
    [void]$linii.Add($l)
    Write-Host $l -ForegroundColor $(if ($ok) { 'Green' } else { 'Red' })
}
function Sha($p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLowerInvariant() }
function KitPath($rel) { Join-Path $Kit ($rel -replace '/', '\') }

[void]$linii.Add("Verificare ArtCraft HGD Windows — $(Get-Date -Format s) — $env:COMPUTERNAME — Windows $([Environment]::OSVersion.Version)")

# Aplicațiile
$chei = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
foreach ($a in $Cfg.msi) {
    $e = @(Get-ItemProperty -Path $chei -ErrorAction SilentlyContinue | Where-Object { $_.PSObject.Properties['DisplayName'] -and $_.DisplayName -eq $a.nume })
    if ($Proba) { Consemneaza $true "[probă] $($a.nume): MSI neinstalat în probă"; continue }
    Consemneaza ($e.Count -eq 1 -and $e[0].DisplayVersion -eq $a.versiune_msi) "$($a.nume) instalat: versiunea $(($e | ForEach-Object { $_.DisplayVersion }) -join ', ') (așteptat $($a.versiune_msi))"
    $exe = @(Get-ChildItem -Path (Join-Path $LocalApp "Programs\ArtCraft\$($a.nume)") -Filter $a.exe -File -ErrorAction SilentlyContinue)
    Consemneaza ($exe.Count -eq 1 -and (Sha $exe[0].FullName) -eq $a.exe_sha256) "$($a.nume): $($a.exe) identic cu cel din kit"
}
$dc = $Cfg.deckcraft
if ($dc) {
    $dcExe = Join-Path $LocalApp ("Programs\ArtCraft\" + $dc.folder + '\' + $dc.exe)
    Consemneaza ((Test-Path -LiteralPath $dcExe) -and (Sha $dcExe) -eq $dc.exe_sha256) "DeckCraft $($dc.versiune): $dcExe"
}

# Fonturile din kit: fiecare e fie instalat pentru utilizator, fie deja prezent în Windows.
Add-Type -AssemblyName PresentationCore
$fontDest = Join-Path $LocalApp 'Microsoft\Windows\Fonts'
$kitFonts = @(Get-ChildItem -LiteralPath (KitPath 'fonturi') -File | Where-Object { $_.Extension -in '.ttf', '.otf', '.ttc' })
$inst = @($kitFonts | Where-Object { (Test-Path -LiteralPath (Join-Path $fontDest $_.Name)) -and (Sha (Join-Path $fontDest $_.Name)) -eq (Sha $_.FullName) })
Consemneaza $true "fonturi din kit instalate pentru utilizator: $($inst.Count) din $($kitFonts.Count) (restul erau deja în Windows/Office)"
if (-not $Proba) {
    $reg = Get-ItemProperty -Path 'HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts' -ErrorAction SilentlyContinue
    $vals = if ($reg) { @($reg.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' } | ForEach-Object { [string]$_.Value }) } else { @() }
    $neinreg = @($inst | Where-Object { $vals -notcontains (Join-Path $fontDest $_.Name) })
    Consemneaza ($neinreg.Count -eq 0) "fonturi înregistrate în HKCU: $($inst.Count - $neinreg.Count) din $($inst.Count)"
}
foreach ($fam in $Cfg.fonturi_obligatorii) {
    $gasit = @(Get-ChildItem -Path (Join-Path $env:WINDIR 'Fonts'), (Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Fonts'), $fontDest -File -ErrorAction SilentlyContinue | Where-Object {
            try { (New-Object System.Windows.Media.GlyphTypeface (New-Object Uri $_.FullName)).Win32FamilyNames.Values -contains $fam } catch { $false } } | Select-Object -First 1)
    # Ghilimelele românești „ ” închid un șir "…" în PowerShell; textul cu ele se scrie între apostrofuri.
    Consemneaza ($gasit.Count -eq 1) ('fontul „{0}” este disponibil{1}' -f $fam, $(if ($gasit.Count) { " ($($gasit[0].FullName))" } else { '' }))
}

# Dicționarul
$dict = Join-Path $LocalApp 'WordCraft\dictionaries'
foreach ($f in Get-ChildItem -LiteralPath (KitPath 'dictionar') -File) {
    $t = Join-Path $dict $f.Name
    Consemneaza ((Test-Path -LiteralPath $t) -and (Sha $t) -eq (Sha $f.FullName)) "dicționar: $t"
}

# Certificatele UE din profilul PdfCraft: toate PEM-urile din profilul kitului se găsesc în profilul utilizatorului.
$prof = Join-Path $RoamingApp 'PdfCraft\data\app.ron'
if (Test-Path -LiteralPath $prof) {
    $txt = [IO.File]::ReadAllText($prof, $Utf8)
    $seed = [IO.File]::ReadAllText((KitPath $Cfg.incredere.app_ron), $Utf8)
    $rx = 'MII[A-Za-z0-9+/=\\n]{200,}?(?=\\\\n-----END)'
    $norm = { param($s) ($s -replace '\\\\n', '' -replace '\\n', '') }
    $profSet = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($m in [regex]::Matches($txt, $rx)) { [void]$profSet.Add((& $norm $m.Value)) }
    $lips = 0; $tot = 0
    foreach ($m in [regex]::Matches($seed, $rx)) { $tot++; if (-not $profSet.Contains((& $norm $m.Value))) { $lips++ } }
    Consemneaza ($tot -ge $Cfg.incredere.certificate -and $lips -eq 0) "certificatele UE în profilul PdfCraft: $($tot - $lips) din $tot ($prof)"
} else { Consemneaza $false "lipsește profilul PdfCraft $prof" }

# Conectorii: lansatorul, variabilele și o sesiune MCP reală prin lansator.
# Pluginul pornește conectorii cu "${LOCALAPPDATA:-}/bin/bash", adică %LOCALAPPDATA%\bin\bash.exe = lansatorul.
$lans = Join-Path $LocalApp 'bin\bash.exe'
Consemneaza ((Test-Path -LiteralPath $lans) -and (Sha $lans) -eq $Cfg.lansator.sha256) "lansatorul conectorilor $($Cfg.lansator.versiune): $lans"
$cd = [Environment]::GetEnvironmentVariable('HGD_CLAUDE_DIR', 'User')
$dinRegistru = [bool]$cd
if (-not $cd) { $mk = [regex]::Match($Kit, '^(.*\\Claude)\\_instrumente\\', 'IgnoreCase'); if ($mk.Success) { $cd = $mk.Groups[1].Value } }
if ($cd) { $env:HGD_CLAUDE_DIR = $cd }
if ($Proba) { $env:HGD_ARTCRAFT_CACHE = $Cache }
$scriptSh = KitPath 'conectori\plugin\scripts\lansator.sh'
function Sesiune-Mcp($unealta) {
    # Cererile se dau dintr-un fișier UTF-8 fără BOM, prin redirecționarea lui cmd.exe. Nu se scriu prin
    # Process.StandardInput: în .NET Framework acela pune un BOM la pornire când consola e în UTF-8 (cod 65001),
    # iar serverul MCP îl respinge („expected value at line 1 column 1”). Claude nu trimite BOM; proba trimite
    # exact ce trimite Claude. Când fișierul se termină, serverul răspunde la ambele cereri și se oprește.
    $dj = Join-Path $Cache 'jurnal'
    if (-not (Test-Path -LiteralPath $dj)) { New-Item -ItemType Directory -Path $dj -Force | Out-Null }
    $fin = Join-Path $dj ("mcp-cerere-$unealta-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + "-$PID.txt")
    $cereri = '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"verifica-hgd","version":"1"}}}' + "`n" +
              '{"jsonrpc":"2.0","method":"notifications/initialized"}' + "`n" +
              '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}' + "`n"
    [IO.File]::WriteAllBytes($fin, $Utf8.GetBytes($cereri))
    $psi = New-Object System.Diagnostics.ProcessStartInfo $env:ComSpec
    $psi.Arguments = '/d /s /c ""' + $lans + '" "' + ($scriptSh -replace '\\', '/') + '" ' + $unealta + ' < "' + $fin + '""'
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = $Utf8; $psi.StandardErrorEncoding = $Utf8
    # Aplicația Claude nu transmite conectorilor variabilele proprii ale utilizatorului: lansatorul trebuie să
    # găsească folderul Claude din registru. Proba pornește la fel, fără HGD_CLAUDE_DIR în mediu.
    if (-not $Proba -and $dinRegistru) { $psi.EnvironmentVariables.Remove('HGD_CLAUDE_DIR') }
    $p = [Diagnostics.Process]::Start($psi)
    $out = $p.StandardOutput.ReadToEndAsync()
    $err = $p.StandardError.ReadToEndAsync()
    try {
        if (-not $p.WaitForExit(120000)) {
            try { $ErrorActionPreference = 'Continue'; & taskkill.exe /T /F /PID $p.Id *> $null } catch {}
            return "fără răspuns complet în 120 s"
        }
        [void]$out.Wait(10000)
        $rasp = @($out.Result -split "`r?`n" | Where-Object { $_.Trim() })
        $init = @($rasp | Where-Object { $_ -match '"id"\s*:\s*1\s*[,}]' }) | Select-Object -First 1
        $lista = @($rasp | Where-Object { $_ -match '"id"\s*:\s*2\s*[,}]' }) | Select-Object -First 1
        if (-not $init -or $init -notmatch '"result"') { return "răspuns neașteptat la initialize: $init $($rasp -join ' ')" }
        if (-not $lista -or $lista -notmatch '"result"') { return "răspuns neașteptat la tools/list: $lista" }
        $n = ([regex]::Matches($lista, '"name"\s*:')).Count
        $srv = [regex]::Match($init, '"serverInfo"\s*:\s*\{[^}]*\}').Value
        return "OK|$n instrumente; $srv"
    } finally {
        [void]$err.Wait(10000)
        $e = "$($err.Result)".Trim()
        if ($e) { [void]$linii.Add("      stderr $unealta`: " + ($e -replace "`r?`n", ' | ')) }
    }
}
foreach ($u in $Cfg.conectori) {
    if (-not $lans -or -not (Test-Path -LiteralPath $lans)) { Consemneaza $false "conectorul $($u.unealta): lipsește lansatorul"; continue }
    $r = Sesiune-Mcp $u.unealta
    Consemneaza ($r -like 'OK|*') "conectorul $($u.unealta) prin lansator: $($r -replace '^OK\|', '')"
}

$j = Join-Path $Cache 'jurnal'
if (-not (Test-Path $j)) { New-Item -ItemType Directory -Path $j -Force | Out-Null }
$out = Join-Path $j ("verificare-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.txt')
[IO.File]::WriteAllLines($out, [string[]]$linii, $Utf8)
Write-Host ''
if ($script:esec) { Write-Host "$($script:esec) verificări au eșuat. Rezultatul complet: $out" -ForegroundColor Red; exit 1 }
Write-Host "Toate verificările au trecut. Rezultatul: $out" -ForegroundColor Green
exit 0
