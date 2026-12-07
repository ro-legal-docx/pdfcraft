#Requires -Version 5.1
<#
  Instalarea ArtCraft HGD pe un calculator Windows x64 (WordCraft, GridCraft, PdfCraft, DeckCraft, fonturile,
  dicționarul român, certificatele UE pentru PdfCraft și conectorii Claude). Se pornește din „Instaleaza tot.cmd”.

  Nu șterge și nu suprascrie nimic: ce există deja rămâne neschimbat și se raportează. Se poate rula de oricâte ori.
  Totul se instalează numai pentru utilizatorul curent (fără drepturi de administrator).

  Probă fără a atinge sistemul:  powershell -ExecutionPolicy Bypass -File instaleaza-tot.ps1 -Proba C:\un\dosar\gol
  (în probă nu se rulează msiexec, nu se scrie în registru și nu se setează variabile de mediu).
#>
param([string]$Proba = $env:HGD_PROBA)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2
$Kit = Split-Path -Parent $PSScriptRoot
$Cfg = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'kit-config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$script:Probleme = 0
$Utf8 = New-Object System.Text.UTF8Encoding $false

function Info($t) { Write-Host $t }
function Ok($t) { Write-Host "OK   $t" -ForegroundColor Green }
function Atentie($t) { Write-Host "ATENȚIE: $t" -ForegroundColor Yellow; $script:Probleme++ }
function Sha($p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLowerInvariant() }
function KitPath($rel) { Join-Path $Kit ($rel -replace '/', '\') }
function Scrie-Text($p, $t) {
    # Creează fișierul numai dacă nu există (FileMode.CreateNew).
    $fs = New-Object System.IO.FileStream($p, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write)
    try { $b = $Utf8.GetBytes($t); $fs.Write($b, 0, $b.Length) } finally { $fs.Close() }
}

if ($Proba) {
    if (-not (Test-Path -LiteralPath $Proba)) { New-Item -ItemType Directory -Path $Proba | Out-Null }
    $LocalApp = Join-Path $Proba 'Local'; $RoamingApp = Join-Path $Proba 'Roaming'
    foreach ($d in $LocalApp, $RoamingApp) { if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d | Out-Null } }
    Info "PROBĂ în $Proba (sistemul nu este atins)."
} else {
    $LocalApp = $env:LOCALAPPDATA; $RoamingApp = $env:APPDATA
}
$Cache = Join-Path $LocalApp 'hgd-artcraft'
$Jurnal = Join-Path $Cache ('jurnal\' + (Get-Date -Format 'yyyyMMdd-HHmmss'))

Info "ArtCraft HGD pentru Windows x64 — kitul din $($Cfg.data_kit)"
Info "Kitul: $Kit"
Info ''

# --- 0. Condiții -------------------------------------------------------------------------------------------------
if (-not [Environment]::Is64BitOperatingSystem -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64') {
    Write-Host 'Kitul este numai pentru Windows x64 (Intel/AMD pe 64 de biți). Nu continui.' -ForegroundColor Red; exit 1
}
$deschise = Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -in @('wordcraft', 'gridcraft', 'pdfcraft', 'DeckCraft', 'deckcraft') }
if ($deschise -and -not $Proba) {
    Write-Host ('Închideți întâi: ' + (($deschise | Select-Object -ExpandProperty ProcessName -Unique) -join ', ') + '. Apoi reluați.') -ForegroundColor Red; exit 1
}

# --- 1. Amprentele kitului ----------------------------------------------------------------------------------------
Info 'Verific amprentele tuturor fișierelor din kit (SHA256SUMS.txt)...'
$sume = @(Get-Content -LiteralPath (Join-Path $Kit 'SHA256SUMS.txt') -Encoding UTF8 | Where-Object { $_ -match '^[0-9a-f]{64}  ' })
$gresite = @()
foreach ($l in $sume) {
    $h = $l.Substring(0, 64); $rel = $l.Substring(66)
    $p = KitPath $rel
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { $gresite += "lipsește $rel"; continue }
    if ((Sha $p) -ne $h) { $gresite += "amprentă greșită: $rel" }
}
if ($gresite.Count -or $sume.Count -lt $Cfg.numar_fisiere) {
    $gresite | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
    Write-Host "Kitul nu corespunde amprentelor ($($sume.Count) intrări verificate). Nu instalez nimic." -ForegroundColor Red; exit 1
}
Ok "$($sume.Count) fișiere verificate"
Info ''

# --- 2. Aplicațiile (MSI, numai pentru utilizatorul curent) -------------------------------------------------------
function Instalate($nume) {
    $chei = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    Get-ItemProperty -Path $chei -ErrorAction SilentlyContinue | Where-Object { $_.PSObject.Properties['DisplayName'] -and $_.DisplayName -eq $nume }
}
foreach ($a in $Cfg.msi) {
    $msi = KitPath $a.fisier
    $exist = @(Instalate $a.nume)
    if ($exist.Count) {
        $v = ($exist | ForEach-Object { $_.DisplayVersion }) -join ', '
        if ($v -eq $a.versiune_msi) { Ok "$($a.nume) $v este deja instalat" }
        else { Atentie "$($a.nume) este deja instalat în versiunea $v. Nu îl ating (actualizarea l-ar înlocui); spuneți-i lui Claude." }
        continue
    }
    if ($Proba) { Ok "[probă] aș rula: msiexec /i `"$msi`" /passive /norestart INSTALLDESKTOPSHORTCUT=0"; continue }
    if (-not (Test-Path $Jurnal)) { New-Item -ItemType Directory -Path $Jurnal | Out-Null }
    $log = Join-Path $Jurnal ($a.nume + '-msi.log')
    Info "...  instalez $($a.nume) $($a.versiune) (fereastra Windows Installer se închide singură)"
    $p = Start-Process -FilePath 'msiexec.exe' -Wait -PassThru -ArgumentList @('/i', "`"$msi`"", '/passive', '/norestart', 'INSTALLDESKTOPSHORTCUT=0', '/l*v', "`"$log`"")
    if ($p.ExitCode -in 0, 3010) { Ok "$($a.nume) $($a.versiune) instalat (jurnal: $log)" }
    else { Atentie "msiexec a întors codul $($p.ExitCode) pentru $($a.nume). Jurnal: $log" }
}

# DeckCraft: arhivă portabilă (nu are MSI), copiată în Programs\ArtCraft și cu scurtătură în meniul Start.
$dc = $Cfg.deckcraft
$dcDest = if ($dc) { Join-Path $LocalApp ("Programs\ArtCraft\" + $dc.folder) } else { $null }
$dcExe = if ($dc) { Join-Path $dcDest $dc.exe } else { $null }
if (-not $dc) { Info 'DeckCraft nu face parte din acest kit.' }
elseif (Test-Path -LiteralPath $dcDest) {
    if ((Test-Path -LiteralPath $dcExe) -and (Sha $dcExe) -eq $dc.exe_sha256) { Ok "DeckCraft $($dc.versiune) este deja instalat ($dcDest)" }
    else { Atentie "$dcDest există, dar nu conține DeckCraft $($dc.versiune). Nu îl ating." }
} else {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $tmp = "$dcDest.partial.$PID"
    [System.IO.Compression.ZipFile]::ExtractToDirectory((KitPath $dc.zip), $tmp)
    $inner = Join-Path $tmp $dc.folder_in_zip
    if (-not (Test-Path -LiteralPath (Join-Path $inner $dc.exe)) -or (Sha (Join-Path $inner $dc.exe)) -ne $dc.exe_sha256) {
        Atentie "DeckCraft din arhivă nu corespunde amprentei; rămâne neinstalat (în $tmp)."
    } else {
        Move-Item -LiteralPath $inner -Destination $dcDest
        Ok "DeckCraft $($dc.versiune) copiat în $dcDest"
    }
}
if ($dc -and (Test-Path -LiteralPath $dcExe)) {
    $start = if ($Proba) { Join-Path $RoamingApp 'Start Menu\Programs' } else { [Environment]::GetFolderPath('Programs') }
    if (-not (Test-Path $start)) { New-Item -ItemType Directory -Path $start | Out-Null }
    $lnk = Join-Path $start 'DeckCraft (HGD).lnk'
    if (Test-Path -LiteralPath $lnk) { Ok 'scurtătura DeckCraft din meniul Start există' }
    else {
        $s = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
        $s.TargetPath = $dcExe; $s.WorkingDirectory = $dcDest; $s.Description = 'DeckCraft (HGD) — prezentări'; $s.Save()
        Ok 'scurtătură DeckCraft (HGD) în meniul Start'
    }
}
Info ''

# --- 3. Fonturile (numai pentru utilizatorul curent; cele existente deja în Windows se sar) -----------------------
Add-Type -AssemblyName PresentationCore
$enUS = [Globalization.CultureInfo]::GetCultureInfo('en-US')
function NumeFont($path) {
    try {
        $g = New-Object System.Windows.Media.GlyphTypeface (New-Object Uri $path)
        $fam = $null; $face = $null
        if (-not $g.Win32FamilyNames.TryGetValue($enUS, [ref]$fam) -or -not $fam) { $fam = @($g.Win32FamilyNames.Values)[0] }
        if (-not $g.Win32FaceNames.TryGetValue($enUS, [ref]$face) -or -not $face) { $face = @($g.Win32FaceNames.Values)[0] }
        if ($face -eq 'Regular') { return $fam } else { return "$fam $face" }
    } catch { return $null }
}
$cheiFonturi = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts', 'HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts'
$existente = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
$fisiereExistente = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
# Contează numai fonturile ale căror fișiere stau unde le caută aplicațiile ArtCraft: %WINDIR%\Fonts și dosarul de
# fonturi al utilizatorului (un font Office „din nor”, înregistrat în alt dosar, nu e văzut de ele).
$dosareFonturi = @((Join-Path $env:WINDIR 'Fonts'), (Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Fonts'))
foreach ($k in $cheiFonturi) {
    $props = Get-ItemProperty -Path $k -ErrorAction SilentlyContinue
    if (-not $props) { continue }
    foreach ($pr in $props.PSObject.Properties) {
        if ($pr.Name -like 'PS*') { continue }
        $v = [string]$pr.Value
        if (-not $v) { continue }
        $cale = if ([IO.Path]::IsPathRooted($v)) { $v } else { Join-Path $dosareFonturi[0] $v }
        if (-not (Test-Path -LiteralPath $cale -PathType Leaf) -or (Split-Path -Parent $cale) -notin $dosareFonturi) { continue }
        foreach ($n in ($pr.Name -replace '\s*\((TrueType|OpenType|All res)\)\s*$', '') -split '\s*&\s*') { [void]$existente.Add($n.Trim()) }
        [void]$fisiereExistente.Add([IO.Path]::GetFileName($cale))
    }
}
$fontDest = Join-Path $LocalApp 'Microsoft\Windows\Fonts'
if (-not (Test-Path $fontDest)) { New-Item -ItemType Directory -Path $fontDest | Out-Null }
$cheieUser = 'HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts'
if (-not $Proba -and -not (Test-Path $cheieUser)) { New-Item -Path $cheieUser -Force | Out-Null }
$nou = 0; $sarit = 0; $deja = 0
foreach ($f in Get-ChildItem -LiteralPath (KitPath 'fonturi') -File | Where-Object { $_.Extension -in '.ttf', '.otf', '.ttc' }) {
    $nume = NumeFont $f.FullName
    if (-not $nume) { Atentie "nu pot citi numele fontului $($f.Name); îl sar"; continue }
    $tinta = Join-Path $fontDest $f.Name
    if (Test-Path -LiteralPath $tinta) {
        if ((Sha $tinta) -eq (Sha $f.FullName)) { $deja++ } else { Atentie "$tinta există cu alt conținut; nu îl ating" }
        continue
    }
    if ($existente.Contains($nume) -or $fisiereExistente.Contains($f.Name)) { $sarit++; continue }
    Copy-Item -LiteralPath $f.FullName -Destination $tinta
    $tip = if ($f.Extension -eq '.otf') { 'OpenType' } else { 'TrueType' }
    if (-not $Proba) {
        $vn = "$nume ($tip)"
        if ($null -ne (Get-ItemProperty -Path $cheieUser -Name $vn -ErrorAction SilentlyContinue)) { Atentie ('intrarea de registru „{0}” există deja; nu o ating ({1} rămâne copiat, dar neînregistrat)' -f $vn, $f.Name) }
        else { New-ItemProperty -Path $cheieUser -Name $vn -Value $tinta -PropertyType String | Out-Null }
    }
    [void]$existente.Add($nume); $nou++
}
Ok "fonturi: $nou instalate acum, $deja instalate anterior, $sarit sărite (vin deja cu Windows sau Office)"
Info ''

# --- 4. Dicționarul român (WordCraft îl caută în %LOCALAPPDATA%\WordCraft\dictionaries) ---------------------------
$dictDest = Join-Path $LocalApp 'WordCraft\dictionaries'
if (-not (Test-Path $dictDest)) { New-Item -ItemType Directory -Path $dictDest | Out-Null }
$dictOk = $true
foreach ($f in Get-ChildItem -LiteralPath (KitPath 'dictionar') -File) {
    $t = Join-Path $dictDest $f.Name
    if (Test-Path -LiteralPath $t) {
        if ((Sha $t) -ne (Sha $f.FullName)) { Atentie "$t există cu alt conținut; nu îl ating"; $dictOk = $false }
    } else { Copy-Item -LiteralPath $f.FullName -Destination $t }
}
if ($dictOk) { Ok "dicționarul român în $dictDest" }

# --- 5. Certificatele UE în profilul PdfCraft (%APPDATA%\PdfCraft\data\app.ron) ----------------------------------
# Ca pe Mac (SetupPdfCraft): profil nou = profilul pregătit; profil existent = se adaugă numai certificatele
# lipsă, restul preferințelor rămâne neatins, iar originalul se păstrează ca app.ron.inainte-UE-<id>.
function Gaseste-Pdfcraft([string]$ron) {
    $m = [regex]::Match($ron, '"pdfcraft"\s*:\s*')
    if (-not $m.Success) { throw 'Profilul PdfCraft nu are încă preferințe. Porniți PdfCraft, închideți-l, apoi reluați instalarea.' }
    $i = $m.Index + $m.Length
    if ($ron[$i] -ne '"') { throw 'Valoare RON incompatibilă pentru PdfCraft (nu este un șir obișnuit).' }
    $sb = New-Object System.Text.StringBuilder; $j = $i + 1
    while ($j -lt $ron.Length) {
        $c = $ron[$j]
        if ($c -eq '"') { return @{ Start = $i; End = $j + 1; Text = $sb.ToString() } }
        if ($c -ne '\') { [void]$sb.Append($c); $j++; continue }
        $e = $ron[$j + 1]; $j += 2
        switch -CaseSensitive ($e) {
            'n' { [void]$sb.Append("`n") } 'r' { [void]$sb.Append("`r") } 't' { [void]$sb.Append("`t") }
            '0' { [void]$sb.Append([char]0) } 'b' { [void]$sb.Append([char]8) } 'f' { [void]$sb.Append([char]12) }
            'u' {
                if ($ron[$j] -eq '{') { $k = $ron.IndexOf('}', $j); $cp = [Convert]::ToInt32($ron.Substring($j + 1, $k - $j - 1), 16); [void]$sb.Append([char]::ConvertFromUtf32($cp)); $j = $k + 1 }
                else { [void]$sb.Append([char][Convert]::ToInt32($ron.Substring($j, 4), 16)); $j += 4 }
            }
            default { [void]$sb.Append($e) }
        }
    }
    throw 'Șir RON incomplet în profilul PdfCraft.'
}
function Ca-Sir([string]$s) {
    $sb = New-Object System.Text.StringBuilder; [void]$sb.Append('"')
    foreach ($c in $s.ToCharArray()) {
        switch ([int]$c) {
            34 { [void]$sb.Append('\"') } 92 { [void]$sb.Append('\\') } 10 { [void]$sb.Append('\n') } 13 { [void]$sb.Append('\r') } 9 { [void]$sb.Append('\t') }
            default { if ([int]$c -lt 32) { [void]$sb.Append(('\u{0:x4}' -f [int]$c)) } else { [void]$sb.Append($c) } }
        }
    }
    [void]$sb.Append('"'); return $sb.ToString()
}
Add-Type -AssemblyName System.Web.Extensions
$js = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$js.MaxJsonLength = [int]::MaxValue; $js.RecursionLimit = 1000
function Cheie-Cert([string]$pem) { $pem -replace '\s', '' }
try {
    $seedPath = KitPath $Cfg.incredere.app_ron
    $seed = [IO.File]::ReadAllText($seedPath, $Utf8)
    $bundled = @($js.DeserializeObject((Gaseste-Pdfcraft $seed).Text)['trusted'])
    $unice = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($p in $bundled) { [void]$unice.Add((Cheie-Cert $p)) }
    if ($unice.Count -ne $Cfg.incredere.certificate) { throw "Profilul din kit are $($unice.Count) certificate, nu $($Cfg.incredere.certificate)." }
    $profDir = Join-Path $RoamingApp 'PdfCraft\data'
    $prof = Join-Path $profDir 'app.ron'
    if (-not (Test-Path -LiteralPath $prof)) {
        if (-not (Test-Path $profDir)) { New-Item -ItemType Directory -Path $profDir | Out-Null }
        Copy-Item -LiteralPath $seedPath -Destination $prof
        Ok "profil PdfCraft nou, cu $($unice.Count) certificate UE ($prof)"
    } else {
        $old = [IO.File]::ReadAllText($prof, $Utf8)
        $g = Gaseste-Pdfcraft $old
        $state = $js.DeserializeObject($g.Text)
        if ($state -isnot [System.Collections.Generic.Dictionary[string, object]]) { throw 'Preferințele PdfCraft nu sunt un obiect JSON.' }
        $lista = New-Object System.Collections.ArrayList
        if ($state.ContainsKey('trusted')) {
            if ($state['trusted'] -isnot [object[]]) { throw 'Format incompatibil pentru lista de încredere existentă.' }
            foreach ($x in $state['trusted']) { if ($x -isnot [string]) { throw 'Format incompatibil pentru lista de încredere existentă.' }; [void]$lista.Add($x) }
        }
        $vazute = New-Object 'System.Collections.Generic.HashSet[string]'
        foreach ($x in $lista) { [void]$vazute.Add((Cheie-Cert $x)) }
        $inainte = $lista.Count
        foreach ($p in $bundled) { if ($vazute.Add((Cheie-Cert $p))) { [void]$lista.Add($p) } }
        if ($lista.Count -eq $inainte) { Ok "toate cele $($unice.Count) certificate UE sunt deja în profilul PdfCraft" }
        else {
            $state['trusted'] = $lista.ToArray()
            $nouRon = $old.Substring(0, $g.Start) + (Ca-Sir ($js.Serialize($state))) + $old.Substring($g.End)
            $verif = $js.DeserializeObject((Gaseste-Pdfcraft $nouRon).Text)
            if (@($verif['trusted']).Count -ne $lista.Count -or @($verif.Keys).Count -ne @($state.Keys).Count) { throw 'Controlul de integritate a eșuat; profilul nu a fost modificat.' }
            $id = [guid]::NewGuid().ToString()
            $nouFis = Join-Path $profDir "app.ron.nou-$id"
            $copie = Join-Path $profDir "app.ron.inainte-UE-$id"
            Scrie-Text $nouFis $nouRon
            if ([IO.File]::ReadAllText($prof, $Utf8) -ne $old) { throw 'Profilul s-a schimbat în timpul instalării; reluați.' }
            [IO.File]::Replace($nouFis, $prof, $copie)
            Ok "certificate în profilul PdfCraft: $inainte → $($lista.Count); originalul păstrat în $copie"
        }
    }
} catch { Atentie "certificatele UE: $($_.Exception.Message)" }
Info ''

# --- 6. Conectorii Claude (PdfCraft, WordCraft, GridCraft) --------------------------------------------------------
Add-Type -AssemblyName System.IO.Compression.FileSystem
function Cache-Valid($d) {
    $c = Join-Path $d '.binar.cale'; $s = Join-Path $d '.binar.sha256'
    if (-not (Test-Path -LiteralPath $c) -or -not (Test-Path -LiteralPath $s)) { return $false }
    $exe = Join-Path $d (([IO.File]::ReadAllText($c, $Utf8)).Trim() -replace '/', '\')
    (Test-Path -LiteralPath $exe -PathType Leaf) -and (Sha $exe) -eq ([IO.File]::ReadAllText($s, $Utf8)).Trim()
}
if (-not (Test-Path $Cache)) { New-Item -ItemType Directory -Path $Cache | Out-Null }
foreach ($u in $Cfg.conectori) {
    $baza = Join-Path $Cache ("{0}-{1}-{2}" -f $u.unealta, $u.versiune, $u.sha256.Substring(0, 16))
    $valid = @(@($baza) + @(Get-ChildItem -Path "$baza.*" -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike '*.partial.*' } | ForEach-Object { $_.FullName }) | Where-Object { (Test-Path -LiteralPath $_) -and (Cache-Valid $_) })
    if ($valid.Count) { Ok "conectorul $($u.unealta) $($u.versiune) este pregătit ($($valid[0]))"; continue }
    $zip = KitPath $u.zip
    if ((Sha $zip) -ne $u.sha256) { Atentie "arhiva $($u.zip) nu are amprenta fixată; conectorul $($u.unealta) rămâne nepregătit"; continue }
    $tinta = if (Test-Path -LiteralPath $baza) { "$baza." + (Get-Date -Format 'yyyyMMddHHmmss') } else { $baza }
    $tmp = "$tinta.partial.$PID"
    New-Item -ItemType Directory -Path $tmp | Out-Null
    $z = [System.IO.Compression.ZipFile]::OpenRead($zip)
    try {
        $e = @($z.Entries | Where-Object { $_.FullName -match ('(^|/)' + [regex]::Escape($u.bin) + '$') })[0]
        if (-not $e) { throw "Nu găsesc $($u.bin) în $($u.zip)." }
        $rel = $e.FullName -replace '/', '\'
        $dest = Join-Path $tmp $rel
        New-Item -ItemType Directory -Path (Split-Path -Parent $dest) -Force | Out-Null
        [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e, $dest)
        # Licențele din arhivă, lângă program.
        foreach ($l in $z.Entries | Where-Object { $_.Name -and $_.FullName -match '(?i)(LICENSE|NOTICE|ATTRIBUTION|README)' }) {
            $ld = Join-Path $tmp ($l.FullName -replace '/', '\')
            if (-not (Test-Path -LiteralPath $ld)) { New-Item -ItemType Directory -Path (Split-Path -Parent $ld) -Force | Out-Null; [System.IO.Compression.ZipFileExtensions]::ExtractToFile($l, $ld) }
        }
    } finally { $z.Dispose() }
    Scrie-Text (Join-Path $tmp '.binar.cale') $rel
    Scrie-Text (Join-Path $tmp '.binar.sha256') (Sha $dest)
    Move-Item -LiteralPath $tmp -Destination $tinta
    if (Cache-Valid $tinta) { Ok "conectorul $($u.unealta) $($u.versiune) verificat și pregătit ($tinta)" } else { Atentie "verificarea finală a conectorului $($u.unealta) a eșuat ($tinta)" }
}

# Lansatorul conectorilor. Pluginul hgd-artcraft pornește conectorii cu "${LOCALAPPDATA:-}/bin/bash": pe Mac asta
# e /bin/bash, pe Windows e %LOCALAPPDATA%\bin\bash(.exe), adică lansatorul de mai jos. Numele și locul sunt fixe,
# fiindcă aplicația Claude completează în comanda pluginului numai variabilele standard ale Windows.
$lz = $Cfg.lansator
$lDir = Join-Path $LocalApp 'bin'
$lExe = Join-Path $lDir 'bash.exe'
if (Test-Path -LiteralPath $lExe) {
    if ((Sha $lExe) -eq $lz.sha256) { Ok "lansatorul $($lz.versiune) există ($lExe)" } else { Atentie "$lExe există cu alt conținut; nu îl ating (conectorii Claude nu vor porni până nu e lămurit)"; $lExe = $null }
} else {
    if (-not (Test-Path $lDir)) { New-Item -ItemType Directory -Path $lDir | Out-Null }
    Copy-Item -LiteralPath (KitPath $lz.fisier) -Destination $lExe
    if ((Sha $lExe) -eq $lz.sha256) { Ok "lansatorul $($lz.versiune) copiat în $lExe" } else { Atentie 'copia lansatorului nu corespunde amprentei'; $lExe = $null }
}
function Seteaza-Var($nume, $val) {
    $vechi = [Environment]::GetEnvironmentVariable($nume, 'User')
    Set-Item -Path "Env:$nume" -Value $val
    if ($vechi -eq $val) { Ok "$nume este deja setată"; return }
    if ($Proba) { Ok "[probă] aș seta $nume=$val"; return }
    [Environment]::SetEnvironmentVariable($nume, $val, 'User')
    if ($vechi) { Ok "$nume=$val (înainte: $vechi)" } else { Ok "$nume=$val" }
}
# Folderul Claude: dacă kitul stă în Claude\_instrumente\..., acela e folderul Claude al acestui calculator.
$claude = [Environment]::GetEnvironmentVariable('HGD_CLAUDE_DIR', 'User')
$m = [regex]::Match($Kit, '^(.*\\Claude)\\_instrumente\\', 'IgnoreCase')
if ($claude) { $env:HGD_CLAUDE_DIR = $claude; Ok "HGD_CLAUDE_DIR este deja setată ($claude)" }
elseif ($m.Success) { Seteaza-Var 'HGD_CLAUDE_DIR' $m.Groups[1].Value }
else { Info 'HGD_CLAUDE_DIR nesetată: lansatorul caută singur Shared drives\NAS\Claude în Google Drive.' }
if ($Proba) { $env:HGD_ARTCRAFT_CACHE = $Cache }

if ($lExe) {
    Info ''
    Info 'Verific pornirea conectorilor (fără a-i porni efectiv)...'
    $script = KitPath 'conectori\plugin\scripts\lansator.sh'
    foreach ($u in $Cfg.conectori) {
        # În PowerShell 5.1, cu „Stop”, orice linie pe stderr a unui program extern ar opri scriptul.
        $ErrorActionPreference = 'Continue'
        $out = & $lExe --diagnostic $script $u.unealta 2>&1 | ForEach-Object { "$_" }
        $cod = $LASTEXITCODE
        $ErrorActionPreference = 'Stop'
        if ($cod -eq 0) { Ok "conectorul $($u.unealta): totul în regulă" } else { Atentie "conectorul $($u.unealta):"; $out | ForEach-Object { Write-Host "     $_" } }
    }
}

# --- Sfârșit ------------------------------------------------------------------------------------------------------
Info ''
if ($script:Probleme -eq 0) {
    Write-Host 'Gata. Totul este instalat și verificat. Nimic nu a fost șters sau suprascris.' -ForegroundColor Green
} else {
    Write-Host "Gata, cu $($script:Probleme) observații (vezi ATENȚIE mai sus). Nimic nu a fost șters sau suprascris." -ForegroundColor Yellow
}
Info ''
Info 'Pași rămași:'
Info '  1. Ieșiți complet din aplicația Claude (clic dreapta pe pictograma din bara de sistem → Quit) și porniți-o din nou;'
Info '     conectorii PdfCraft, WordCraft și GridCraft pornesc apoi singuri.'
Info "  2. Pluginul hgd-artcraft trebuie să fie cel puțin versiunea $($Cfg.plugin_minim) (ține de contul Claude, nu de calculator)."
Info '  3. Programele sunt nesemnate: la prima pornire, Windows poate afișa „Windows a protejat PC-ul”.'
Info '     Alegeți „Mai multe informații” → „Rulați oricum”.'
exit ([int]($script:Probleme -ne 0))
