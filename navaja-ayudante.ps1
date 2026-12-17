# Ayudante de la Navaja suiza
#
# La Navaja es una página web y el navegador no le deja ejecutar programas. Este ayudante escucha
# solo en 127.0.0.1 y hace por ella lo que una página no puede: descargar videos de YouTube y Facebook (varios a la vez)
# con yt-dlp y FFmpeg, que instala con winget la primera vez que hacen falta.
#
#   navaja-ayudante.cmd               lo abre (déjalo minimizado mientras uses la Navaja)
#   navaja-ayudante.cmd -Instalar     además hace que se abra solo, oculto, al iniciar Windows
#   navaja-ayudante.cmd -Desinstalar  quita ese inicio automático
#
# Este archivo debe guardarse en UTF-8 con BOM: Windows PowerShell 5.1 lee los .ps1 sin BOM como ANSI.

param([switch]$Instalar, [switch]$Desinstalar)

$ErrorActionPreference = 'Stop'
$Version = '1.5'
$Puerto = 47823
$Datos = Join-Path $env:LOCALAPPDATA 'NavajaAyudante'
$Atajo = Join-Path ([Environment]::GetFolderPath('Startup')) 'Ayudante de la Navaja.lnk'

# ---------- Inicio con Windows ----------

if ($Desinstalar) {
  if (Test-Path -LiteralPath $Atajo) { Remove-Item -LiteralPath $Atajo -Force }
  Write-Host 'Listo: el ayudante ya no se abrirá al iniciar Windows.'
  return
}
if ($Instalar) {
  $shell = New-Object -ComObject WScript.Shell
  $lnk = $shell.CreateShortcut($Atajo)
  $lnk.TargetPath = Join-Path $PSHOME 'powershell.exe'
  $lnk.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`""
  $lnk.WorkingDirectory = $PSScriptRoot
  $lnk.WindowStyle = 7
  $lnk.Description = 'Ayudante de la Navaja suiza (descargas de YouTube y Facebook)'
  $lnk.Save()
  Write-Host 'Listo: el ayudante se abrirá solo al iniciar Windows.'
}

# ---------- Carpetas ----------

New-Item -ItemType Directory -Force -Path $Datos | Out-Null
# Restos de una sesión anterior del ayudante (archivos de trabajo y temporales de descargas cortadas).
Get-ChildItem -LiteralPath $Datos -Filter '*.txt' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
if (Test-Path -LiteralPath (Join-Path $Datos 'tmp')) { Remove-Item -LiteralPath (Join-Path $Datos 'tmp') -Recurse -Force -ErrorAction SilentlyContinue }

function Get-CarpetaDescargas {
  try {
    $p = (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path
    if ($p -and (Test-Path -LiteralPath $p)) { return $p }
  } catch { }
  return Join-Path $env:USERPROFILE 'Downloads'
}
$Descargas = Get-CarpetaDescargas

# Cada sitio tiene su regla de direcciones y su carpeta dentro de Descargas. Las reglas son las mismas que
# usa la Navaja: direcciones de un video, sin espacios ni comillas.
$Sitios = [ordered]@{
  youtube = @{
    nombre = 'YouTube'; carpeta = (Join-Path $Descargas 'YouTube')
    re = '^https?://((www|m|music)\.)?youtube\.com/(watch\?[^\s"''<>`]*v=[\w-]{6,}|shorts/[\w-]{6,}|live/[\w-]{6,}|embed/[\w-]{6,})[^\s"''<>`]*$|^https?://youtu\.be/[\w-]{6,}[^\s"''<>`]*$'
  }
  facebook = @{
    nombre = 'Facebook'; carpeta = (Join-Path $Descargas 'Facebook')
    re = '^https?://((www|m|web|mbasic)\.)?facebook\.com/(watch/?(live/?)?\?[^\s"''<>`]*v=\d+|reel/\d+|share/[vr]/[\w-]+|[\w.-]+/videos/([\w.-]+/)?\d+|video\.php\?[^\s"''<>`]*v=\d+|[\w.-]+/posts/[\w-]+|groups/[\w.-]+/(permalink|posts)/\d+|story\.php\?[^\s"''<>`]*story_fbid=)[^\s"''<>`]*$|^https?://fb\.watch/[\w-]+/?[^\s"''<>`]*$'
  }
}
$Carpeta = $Sitios.youtube.carpeta
function Get-Sitio($s) { if ($s -is [string] -and $Sitios.Contains($s)) { return $s } return $null }

# ---------- Procesos con salida capturada ----------

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Text;

public class NavajaProceso {
  private readonly object cerrojo = new object();
  private readonly List<string> ultimas = new List<string>();
  private readonly List<string> destinos = new List<string>();
  private readonly List<string> salida = new List<string>();
  private string progreso = "";
  private string error = "";
  private bool uniendo = false;
  private bool convirtiendo = false;
  public Process Proceso;

  public NavajaProceso(string exe, string args) {
    ProcessStartInfo psi = new ProcessStartInfo(exe, args);
    psi.UseShellExecute = false;
    psi.CreateNoWindow = true;
    psi.RedirectStandardOutput = true;
    psi.RedirectStandardError = true;
    psi.RedirectStandardInput = true;
    psi.StandardOutputEncoding = Encoding.UTF8;
    psi.StandardErrorEncoding = Encoding.UTF8;
    psi.EnvironmentVariables["PYTHONIOENCODING"] = "utf-8";
    psi.EnvironmentVariables["PYTHONUTF8"] = "1";
    Proceso = new Process();
    Proceso.StartInfo = psi;
    Proceso.OutputDataReceived += RecibirSalida;
    Proceso.ErrorDataReceived += Recibir;
    Proceso.Start();
    Proceso.StandardInput.Close();
    Proceso.BeginOutputReadLine();
    Proceso.BeginErrorReadLine();
  }

  // La salida estándar se guarda entera (para leer lo que imprime --print) y además se analiza.
  private void RecibirSalida(object sender, DataReceivedEventArgs e) {
    if (e.Data != null && e.Data.Trim().Length > 0 && !e.Data.StartsWith("NAVAJA|")) {
      lock (cerrojo) { if (salida.Count < 200) salida.Add(e.Data.Trim()); }
    }
    Recibir(sender, e);
  }

  private void Recibir(object sender, DataReceivedEventArgs e) {
    if (e.Data == null) return;
    string l = e.Data.Trim();
    if (l.Length == 0) return;
    lock (cerrojo) {
      if (l.StartsWith("NAVAJA|")) { progreso = l; return; }
      if (l.StartsWith("[download] Destination: ")) destinos.Add(l.Substring(24));
      else if (l.StartsWith("[ExtractAudio] Destination: ")) { convirtiendo = true; destinos.Add(l.Substring(28)); }
      else if (l.StartsWith("[Merger]")) {
        uniendo = true;
        int a = l.IndexOf('"'), b = l.LastIndexOf('"');
        if (a >= 0 && b > a) destinos.Add(l.Substring(a + 1, b - a - 1));
      }
      else if (l.StartsWith("ERROR:")) error = l;
      ultimas.Add(l);
      if (ultimas.Count > 40) ultimas.RemoveAt(0);
    }
  }

  public bool Termino { get { return Proceso.HasExited; } }
  public int Codigo() { Proceso.WaitForExit(); return Proceso.ExitCode; }
  public string Progreso { get { lock (cerrojo) return progreso; } }
  public string Error { get { lock (cerrojo) return error; } }
  public bool Uniendo { get { lock (cerrojo) return uniendo; } }
  public bool Convirtiendo { get { lock (cerrojo) return convirtiendo; } }
  public string[] Salida() { lock (cerrojo) return salida.ToArray(); }
  public string[] Destinos() { lock (cerrojo) return destinos.ToArray(); }
  public string[] Ultimas() { lock (cerrojo) return ultimas.ToArray(); }
}
'@

# Comillas de línea de órdenes de Windows (reglas de CommandLineToArgvW).
function ConvertTo-Arg([string]$s) {
  if ($s -and $s -notmatch '[\s"]') { return $s }
  $s = $s -replace '(\\*)"', '$1$1\"'
  $s = $s -replace '(\\+)$', '$1$1'
  return '"' + $s + '"'
}

# ---------- yt-dlp, FFmpeg y winget ----------

$WinGetPkgs = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'

function Find-YtDlp {
  foreach ($p in @(
      (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\yt-dlp.exe'),
      (Join-Path $env:ProgramFiles 'WinGet\Links\yt-dlp.exe'))) {
    if (Test-Path -LiteralPath $p) { return $p }
  }
  if (Test-Path -LiteralPath $WinGetPkgs) {
    $f = Get-ChildItem -LiteralPath $WinGetPkgs -Directory -Filter 'yt-dlp.yt-dlp*' -ErrorAction SilentlyContinue |
      ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -Recurse -Filter 'yt-dlp.exe' -ErrorAction SilentlyContinue } |
      Select-Object -First 1
    if ($f) { return $f.FullName }
  }
  $c = Get-Command 'yt-dlp.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($c) { return $c.Source }
  return $null
}

# Devuelve la carpeta bin de FFmpeg, que es lo que pide --ffmpeg-location.
function Find-FFmpeg {
  if (Test-Path -LiteralPath $WinGetPkgs) {
    $f = Get-ChildItem -LiteralPath $WinGetPkgs -Directory -Filter 'Gyan.FFmpeg*' -ErrorAction SilentlyContinue |
      ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -Recurse -Filter 'ffmpeg.exe' -ErrorAction SilentlyContinue } |
      Select-Object -First 1
    if ($f) { return $f.DirectoryName }
  }
  $pf = Join-Path $env:ProgramFiles 'ffmpeg\bin'
  if (Test-Path -LiteralPath (Join-Path $pf 'ffmpeg.exe')) { return $pf }
  $c = Get-Command 'ffmpeg.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($c) { return Split-Path -Parent $c.Source }
  return $null
}

function Find-WinGet {
  $c = Get-Command 'winget.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($c) { return $c.Source }
  $p = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe'
  if (Test-Path -LiteralPath $p) { return $p }
  return $null
}

$Paquetes = @{ 'yt-dlp.yt-dlp' = 'yt-dlp'; 'Gyan.FFmpeg' = 'FFmpeg' }

# ---------- Piezas comunes de la consulta y la descarga ----------

$SinWinget = 'Falta winget («Instalador de aplicación» de Microsoft Store), que hace falta para instalar yt-dlp y FFmpeg.'

# La dirección lista para yt-dlp, o $null si no es de un video del sitio.
function ConvertTo-UrlVideo($url, [string]$sitio) {
  if (-not ($url -is [string])) { return $null }
  $url = $url.Trim()
  if ($url -notmatch '^https?://') { $url = "https://$url" }
  if ($url -notmatch $Sitios[$sitio].re) { return $null }
  return $url
}

function Join-Args($argv) { return (($argv | ForEach-Object { ConvertTo-Arg $_ }) -join ' ') }

function Get-Faltan {
  $cola = @()
  if (-not (Find-YtDlp)) { $cola += 'yt-dlp.yt-dlp' }
  if (-not (Find-FFmpeg)) { $cola += 'Gyan.FFmpeg' }
  return $cola
}

function New-Id { return [guid]::NewGuid().ToString('N').Substring(0, 12) }

function Set-Fallo($t, [string]$mensaje) {
  $t.fase = 'error'
  $t.error = $mensaje
  $t.proc = $null
  Write-Host "  Error: $mensaje"
}

# Instala con winget el siguiente paquete de la cola de $t (la consulta o la descarga).
function Start-Instalacion($t) {
  $id = $t.cola[0]
  $t.cola = @($t.cola | Select-Object -Skip 1)
  $winget = Find-WinGet
  if (-not $winget) { Set-Fallo $t $SinWinget; return }
  $t.fase = 'instalando'
  $t.paquete = $Paquetes[$id]
  $t.instalandoId = $id
  Write-Host "  Instalando $($Paquetes[$id]) con winget..."
  $t.proc = New-Object NavajaProceso($winget, "install --id $id -e --silent --accept-source-agreements --accept-package-agreements")
}

# Al terminar winget: $null si el paquete quedó instalado, o el mensaje de error.
function Test-Instalado($t, [int]$codigo) {
  $ok = if ($t.instalandoId -eq 'yt-dlp.yt-dlp') { Find-YtDlp } else { Find-FFmpeg }
  if ($ok) { return $null }
  $detalle = ($t.proc.Ultimas() | Select-Object -Last 1)
  return "No se pudo instalar $($t.paquete) (winget terminó con el código $codigo). $detalle"
}

function Stop-Proceso($proc) {
  if ($proc -and -not $proc.Termino) {
    & taskkill.exe /T /F /PID $proc.Proceso.Id 2>&1 | Out-Null
    try { $proc.Proceso.WaitForExit(5000) | Out-Null } catch { }
  }
}

# El error de yt-dlp, en español cuando es de los más comunes.
function Get-ErrorYtDlp($p, [int]$codigo, [string]$sitio = 'youtube') {
  $nombre = $Sitios[$sitio].nombre
  $msg = $p.Error
  if (-not $msg) { $msg = ($p.Ultimas() | Select-Object -Last 1) }
  if (-not $msg) { $msg = "yt-dlp terminó con el código $codigo." }
  $msg = $msg -replace '^ERROR:\s*', '' -replace '^\[[^\]]+\]\s*[\w-]+:\s*', ''
  if ($sitio -eq 'facebook') {
    if ($msg -match 'log ?in|logged|cookies|Cannot parse data|No video formats found|login_required') { return 'Facebook no deja ver este video sin iniciar sesión: solo se pueden bajar videos públicos.' }
    if ($msg -match 'Unsupported URL') { return 'Esa publicación de Facebook no tiene un video que se pueda bajar.' }
    if ($msg -match 'not available|isn.t available|content.*unavailable') { return 'El video no está disponible (puede haberse borrado o ser privado).' }
  }
  if ($msg -match 'not a bot') { return 'YouTube está pidiendo confirmar que no eres un robot y bloquea las descargas desde esta conexión. Suele pasar con VPN, redes de empresa o tras muchas descargas seguidas: prueba más tarde o desde otra red.' }
  if ($msg -match 'Private video') { return 'El video es privado.' }
  if ($msg -match 'Video unavailable|This video is unavailable') { return 'El video no está disponible (puede haberse borrado o estar bloqueado en tu país).' }
  if ($msg -match 'confirm your age|age-restricted') { return 'El video tiene restricción de edad y YouTube exige iniciar sesión para verlo.' }
  if ($msg -match 'members-only|Join this channel') { return 'El video es solo para miembros del canal.' }
  if ($msg -match 'Requested format is not available') { return 'Esa calidad ya no está disponible para este video. Busca el video otra vez y elige otra.' }
  if ($msg -match 'Unable to download|getaddrinfo|timed out|Connection') { return "No se pudo conectar con $nombre. Revisa tu conexión a internet. ($msg)" }
  return $msg
}

# ---------- Consulta: título, duración y calidades de un video ----------

$script:Info = $null

function Get-InfoData {
  $i = $script:Info
  if (-not $i) { return @{ fase = 'ninguno' } }
  return @{
    id = $i.id; url = $i.url; sitio = $i.sitio; fase = $i.fase; paquete = $i.paquete; error = $i.error
    titulo = $i.titulo; canal = $i.canal; duracion = $i.duracion; miniatura = $i.miniatura
    calidades = @($i.calidades); audioBytes = $i.audioBytes; audioCodec = $i.audioCodec; audioKbps = $i.audioKbps
  }
}

function Stop-Info {
  if ($script:Info) { Stop-Proceso $script:Info.proc; $script:Info.proc = $null }
}

function Start-Info($url, [string]$sitio) {
  $u = ConvertTo-UrlVideo $url $sitio
  if (-not $u) { return @(400, @{ error = "Esa dirección no es de un video de $($Sitios[$sitio].nombre)." }) }
  Stop-Info
  $script:Info = @{
    id = (New-Id); url = $u; sitio = $sitio; fase = 'buscando'; cola = @(Get-Faltan); proc = $null; paquete = $null; instalandoId = $null; error = $null
    titulo = $null; canal = $null; duracion = 0; miniatura = $null; calidades = @(); audioBytes = 0
  }
  Step-Info
  return @(200, (Get-InfoData))
}

function Step-Info {
  $i = $script:Info
  if ($i.cola.Count -gt 0) { Start-Instalacion $i; return }
  $yt = Find-YtDlp
  if (-not $yt) { Set-Fallo $i 'No se encontró yt-dlp.'; return }
  $i.fase = 'buscando'
  $i.paquete = $null
  $argv = @(
    '--no-playlist', '--skip-download', '--encoding', 'utf-8',
    '--print', '%(.{title,channel,uploader,duration,thumbnail})j',
    '--print', '%(formats.:.{format_id,height,fps,vcodec,acodec,abr,filesize,filesize_approx,tbr})j',
    '--', $i.url)
  $i.proc = New-Object NavajaProceso($yt, (Join-Args $argv))
}

function Update-Info {
  $i = $script:Info
  if (-not $i -or -not $i.proc -or -not $i.proc.Termino) { return }
  $p = $i.proc
  $codigo = $p.Codigo()
  if ($i.fase -eq 'instalando') {
    $e = Test-Instalado $i $codigo
    if ($e) { Set-Fallo $i $e } else { $i.proc = $null; Step-Info }
    return
  }
  $salida = @($p.Salida())
  $lineaMeta = $salida | Where-Object { $_.StartsWith('{') } | Select-Object -First 1
  $lineaFormatos = $salida | Where-Object { $_.StartsWith('[{') } | Select-Object -First 1
  if ($codigo -ne 0 -or -not $lineaMeta -or -not $lineaFormatos) { Set-Fallo $i (Get-ErrorYtDlp $p $codigo $i.sitio); return }
  try {
    $meta = $lineaMeta | ConvertFrom-Json
    # En PowerShell 5.1, ConvertFrom-Json entrega la lista entera como un solo objeto: hay que desenvolverla.
    $formatos = @(($lineaFormatos | ConvertFrom-Json) | ForEach-Object { $_ })
  } catch { Set-Fallo $i 'No se pudo leer la información del video.'; return }

  $dur = 0.0
  if ($meta.duration) { $dur = [double]$meta.duration }
  $peso = {
    param($f)
    if ($f.filesize) { return [double]$f.filesize }
    if ($f.filesize_approx) { return [double]$f.filesize_approx }
    if ($f.tbr -and $dur) { return [double]$f.tbr * 1000 / 8 * $dur }
    return 0.0
  }
  # yt-dlp entrega los formatos ordenados de peor a mejor según su propio criterio: el último de cada
  # altura es el que bajaría «bv*[height<=ALTURA]», y el último de solo audio es el que bajaría «ba».
  # La ficha muestra justo esos, para que el tamaño anunciado sea el del archivo que se descarga.
  $codec = {
    param($c)
    if ($c -match '^av01') { return 'AV1' }
    if ($c -match '^vp0?9') { return 'VP9' }
    if ($c -match '^(avc1|h264)') { return 'H.264' }
    if ($c -match '^(hev1|hvc1|h265)') { return 'H.265' }
    if ($c -match '^opus') { return 'Opus' }
    if ($c -match '^mp4a') { return 'AAC' }
    return ($c -split '\.')[0]
  }
  $mejorAudio = $formatos | Where-Object { $_.vcodec -eq 'none' -and $_.acodec -and $_.acodec -ne 'none' -and ((& $peso $_) -gt 0) } | Select-Object -Last 1
  $audio = if ($mejorAudio) { & $peso $mejorAudio } else { 0 }
  $porAltura = [ordered]@{}
  foreach ($f in $formatos) {
    if ($f.vcodec -and $f.vcodec -ne 'none' -and $f.height -gt 0) { $porAltura[[string][int]$f.height] = $f }
  }
  $calidades = @($porAltura.Values | ForEach-Object {
      $v = & $peso $_
      $conAudio = $_.acodec -and $_.acodec -ne 'none'
      [pscustomobject]@{
        altura = [int]$_.height
        fps = $(if ($_.fps) { [int][math]::Round([double]$_.fps) } else { 0 })
        formato = [string]$_.format_id
        codec = (& $codec $_.vcodec)
        kbps = $(if ($_.tbr) { [int][math]::Round([double]$_.tbr) } else { 0 })
        bytes = $(if ($v) { [int64]($v + $(if ($conAudio) { 0 } else { $audio })) } else { 0 })
      }
    } | Sort-Object altura -Descending)
  # Sin formatos con altura (Facebook a veces solo da «hd» y «sd», ya unidos): se ofrecen esos dos.
  if (-not $calidades.Count) {
    $calidades = @($formatos | Where-Object { $_.format_id -match '^(hd|sd)$' } | Sort-Object { $_.format_id -ne 'hd' } | ForEach-Object {
        $v = & $peso $_
        [pscustomobject]@{ altura = 0; fps = 0; formato = [string]$_.format_id; nombre = ([string]$_.format_id).ToUpperInvariant(); codec = ''; kbps = 0; bytes = [int64]$v }
      })
  }

  $i.titulo = $meta.title
  $i.canal = $(if ($meta.channel) { $meta.channel } else { $meta.uploader })
  $i.duracion = $dur
  $i.miniatura = $meta.thumbnail
  $i.calidades = $calidades
  $i.audioBytes = [int64]$audio
  $i.audioCodec = $(if ($mejorAudio) { & $codec $mejorAudio.acodec } else { $null })
  $i.audioKbps = $(if ($mejorAudio -and $mejorAudio.abr) { [int][math]::Round([double]$mejorAudio.abr) } else { 0 })
  $i.fase = 'listo'
  $i.proc = $null
  Write-Host "  Calidades de «$($meta.title)»: $(($calidades | ForEach-Object { "$($_.altura)p" }) -join ', ')"
}

# ---------- Las descargas (varias a la vez) ----------

# Se bajan hasta $MaxSimultaneas a la vez; las demás esperan su turno en la cola, en orden.
$script:Jobs = New-Object System.Collections.ArrayList
$MaxSimultaneas = 3
$FasesEnMarcha = @('instalando', 'video', 'audio', 'uniendo', 'convirtiendo')
$FasesActivas = @('esperando') + $FasesEnMarcha
$Temporales = Join-Path $Datos 'tmp'

function Test-Activo($j) { return $FasesActivas -contains $j.fase }
function Test-Ocupado { return @($script:Jobs | Where-Object { Test-Activo $_ }).Count -gt 0 }
function Find-Job([string]$id) { return $script:Jobs | Where-Object { $_.id -eq $id } | Select-Object -First 1 }

function Step-Descarga($j) {
  if ($j.cola.Count -gt 0) { Start-Instalacion $j; return }
  $yt = Find-YtDlp
  $ff = Find-FFmpeg
  if (-not $yt) { Set-Fallo $j 'No se encontró yt-dlp después de instalarlo.'; return }
  if (-not $ff) { Set-Fallo $j 'No se encontró FFmpeg después de instalarlo.'; return }
  New-Item -ItemType Directory -Force -Path $j.carpeta | Out-Null
  New-Item -ItemType Directory -Force -Path $j.temp | Out-Null
  # En Facebook el título suele ser el texto entero de la publicación: se acorta para que el nombre quepa.
  $titulo = if ($j.sitio -eq 'facebook') { '%(title).90B' } else { '%(title)s' }
  foreach ($f in @($j.archivoTxt, $j.tituloTxt)) { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force } }
  if ($j.tipo -eq 'audio') {
    $formato = @(
      '-f', 'ba/b', '-x', '--audio-format', 'mp3', '--audio-quality', "$($j.kbps)K",
      '--embed-metadata', '--embed-thumbnail', '--convert-thumbnails', 'jpg',
      '-o', "$titulo [%(id)s] $($j.kbps)kbps.%(ext)s")
  } else {
    $f = if ($j.altura) { "bv*[height<=$($j.altura)]+ba/b[height<=$($j.altura)]/bv*+ba/b" } else { 'bv*+ba/b' }
    if ($j.formato) { $f = "$($j.formato)+ba/$f" }
    # «hd» o «sd» de Facebook: ya traen el sonido y no tienen altura, así que el nombre lleva la etiqueta.
    $nombre = '%(height)sp'
    if ($j.formato -and -not $j.altura) { $f = "$($j.formato)/$f"; $nombre = $j.calidad }
    $formato = @('-f', $f, '--merge-output-format', 'mkv', '-o', "$titulo [%(id)s] $nombre.%(ext)s")
  }
  # Cada descarga trabaja en su propia carpeta temporal: dos descargas del mismo video en calidades
  # distintas comparten el archivo de sonido intermedio y, sin esto, se pisarían.
  $argv = @('--ffmpeg-location', $ff) + $formato + @(
    '--no-playlist', '--newline', '--no-mtime', '--no-simulate', '--encoding', 'utf-8',
    '-P', $j.carpeta, '-P', "temp:$($j.temp)",
    '--progress-template', 'download:NAVAJA|%(progress._percent_str)s|%(progress._speed_str)s|%(progress._eta_str)s',
    '--print-to-file', 'before_dl:%(title)s', $j.tituloTxt,
    '--print-to-file', 'after_move:filepath', $j.archivoTxt,
    '--', $j.url)
  $j.fase = if ($j.tipo -eq 'audio') { 'audio' } else { 'video' }
  $j.paquete = $null
  Write-Host "  Descargando $($j.url) ($($j.calidad))"
  $j.proc = New-Object NavajaProceso($yt, (Join-Args $argv))
}

function Read-Primera([string]$path) {
  if (-not (Test-Path -LiteralPath $path)) { return $null }
  $l = [IO.File]::ReadAllLines($path, [Text.Encoding]::UTF8) | Where-Object { $_.Trim() } | Select-Object -Last 1
  if ($l) { return $l.Trim() }
  return $null
}

# Borra los archivos de trabajo de una descarga que ya terminó (bien, mal o cancelada).
function Clear-Job($j) {
  foreach ($f in @($j.archivoTxt, $j.tituloTxt)) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
  if (Test-Path -LiteralPath $j.temp) { Remove-Item -LiteralPath $j.temp -Recurse -Force -ErrorAction SilentlyContinue }
}

# Arranca las descargas en cola mientras haya sitio. Mientras winget instala algo no arranca ninguna
# más: así nunca hay dos instalaciones a la vez, y las siguientes ya encuentran yt-dlp y FFmpeg.
function Start-Pendientes {
  $enMarcha = @($script:Jobs | Where-Object { $FasesEnMarcha -contains $_.fase }).Count
  foreach ($j in @($script:Jobs | Where-Object { $_.fase -eq 'esperando' })) {
    if ($enMarcha -ge $MaxSimultaneas) { return }
    if (@($script:Jobs | Where-Object { $_.fase -eq 'instalando' }).Count) { return }
    if ($script:Info -and $script:Info.fase -eq 'instalando') { return }
    $j.cola = @(Get-Faltan)
    Step-Descarga $j
    $enMarcha++
  }
}

function Update-Job($j) {
  if (-not $j.proc) { return }
  $p = $j.proc
  if ($j.fase -ne 'instalando') {
    if (-not $j.titulo) { $j.titulo = Read-Primera $j.tituloTxt }
    if ($j.tipo -eq 'audio') { if ($p.Convirtiendo) { $j.fase = 'convirtiendo' } }
    elseif ($p.Uniendo) { $j.fase = 'uniendo' }
    elseif ($p.Destinos().Count -ge 2) { $j.fase = 'audio' }
    $partes = $p.Progreso -split '\|'
    if ($partes.Count -ge 4) {
      $pct = ($partes[1] -replace '[^\d.,]', '') -replace ',', '.'
      $n = 0.0
      if ([double]::TryParse($pct, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$n)) { $j.porcentaje = [math]::Round($n, 1) }
      $j.velocidad = $partes[2].Trim()
      $j.eta = $partes[3].Trim()
    }
  }
  if (-not $p.Termino) { return }
  $codigo = $p.Codigo()
  if ($j.fase -eq 'instalando') {
    $e = Test-Instalado $j $codigo
    if ($e) { Set-Fallo $j $e } else { $j.proc = $null; Step-Descarga $j }
    return
  }
  if (-not $j.titulo) { $j.titulo = Read-Primera $j.tituloTxt }
  $archivo = Read-Primera $j.archivoTxt
  if ($codigo -eq 0 -and $archivo -and (Test-Path -LiteralPath $archivo)) {
    $j.fase = 'listo'
    $j.archivo = $archivo
    $j.porcentaje = 100
    $j.proc = $null
    Write-Host "  Listo: $archivo"
  } else {
    Set-Fallo $j (Get-ErrorYtDlp $p $codigo $j.sitio)
  }
  Clear-Job $j
}

function Stop-Descarga($j) {
  if (-not (Test-Activo $j)) { return $false }
  Stop-Proceso $j.proc
  # Borra lo que quedó a medias de esta descarga (solo dentro de la carpeta de descargas).
  if ($j.fase -ne 'instalando' -and $j.proc) {
    foreach ($d in $j.proc.Destinos()) {
      $full = if ([IO.Path]::IsPathRooted($d)) { $d } else { Join-Path $j.carpeta $d }
      if (-not $full.StartsWith($j.carpeta + '\', [StringComparison]::OrdinalIgnoreCase)) { continue }
      $temp = Join-Path ([IO.Path]::GetDirectoryName($full)) ([IO.Path]::GetFileNameWithoutExtension($full) + '.temp' + [IO.Path]::GetExtension($full))
      # Para el MP3, yt-dlp guarda la miniatura junto al archivo antes de meterla como carátula.
      $base = Join-Path ([IO.Path]::GetDirectoryName($full)) ([IO.Path]::GetFileNameWithoutExtension($full))
      foreach ($f in @($full, "$full.part", "$full.ytdl", $temp, "$base.jpg", "$base.webp", "$base.png")) {
        if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
      }
    }
  }
  $j.fase = 'cancelado'
  $j.proc = $null
  Clear-Job $j
  Write-Host "  Cancelado: $($j.url) ($($j.calidad))"
  return $true
}

function Get-JobInfo($j) {
  if (-not $j) { return @{ fase = 'ninguno' } }
  $puesto = 0
  if ($j.fase -eq 'esperando') {
    $espera = @($script:Jobs | Where-Object { $_.fase -eq 'esperando' })
    $puesto = [array]::IndexOf($espera, $j) + 1
  }
  return @{
    id = $j.id; url = $j.url; sitio = $j.sitio; fase = $j.fase; paquete = $j.paquete; tipo = $j.tipo; calidad = $j.calidad
    porcentaje = $j.porcentaje; velocidad = $j.velocidad; eta = $j.eta; puesto = $puesto
    titulo = $j.titulo; archivo = $j.archivo; error = $j.error
  }
}

# Todas las descargas, de la más reciente a la más antigua.
function Get-JobsInfo {
  $lista = @()
  for ($k = $script:Jobs.Count - 1; $k -ge 0; $k--) { $lista += , (Get-JobInfo $script:Jobs[$k]) }
  return @{ trabajos = $lista; maximo = $MaxSimultaneas }
}

# Olvida las descargas terminadas (todas, o solo las de un sitio); con $Mantener deja las más recientes.
function Remove-Terminadas([int]$Mantener = 0, [string]$Sitio = '') {
  $fin = @($script:Jobs | Where-Object { -not (Test-Activo $_) -and (-not $Sitio -or $_.sitio -eq $Sitio) })
  $sobran = $fin.Count - $Mantener
  for ($k = 0; $k -lt $sobran; $k++) { $script:Jobs.Remove($fin[$k]) }
}

function Start-Descarga($json) {
  # Sin «sitio», YouTube: así sigue funcionando una Navaja anterior.
  $sitio = if ($null -eq $json.sitio) { 'youtube' } else { Get-Sitio $json.sitio }
  if (-not $sitio) { return @(400, @{ error = 'Sitio no admitido.' }) }
  $url = ConvertTo-UrlVideo $json.url $sitio
  if (-not $url) { return @(400, @{ error = "Esa dirección no es de un video de $($Sitios[$sitio].nombre)." }) }
  $tipo = if ($json.tipo) { $json.tipo } else { 'video' }
  if (@('video', 'audio') -notcontains $tipo) { return @(400, @{ error = 'El tipo debe ser video o audio.' }) }
  $altura = $null
  $kbps = $null
  if ($tipo -eq 'video' -and $null -ne $json.altura) {
    if (-not ($json.altura -is [int] -or $json.altura -is [long]) -or $json.altura -lt 144 -or $json.altura -gt 4320) { return @(400, @{ error = 'Calidad de video no válida.' }) }
    $altura = [int]$json.altura
  }
  # El formato exacto que mostró la ficha (opcional): así se baja justo lo que se anunció.
  $formato = $null
  if ($tipo -eq 'video' -and $null -ne $json.formato) {
    if (-not ($json.formato -is [string]) -or $json.formato -notmatch '^[\w-]{1,24}$') { return @(400, @{ error = 'Formato de video no válido.' }) }
    $formato = $json.formato
  }
  if ($tipo -eq 'audio') {
    $kbps = if ($null -ne $json.kbps) { $json.kbps } else { 192 }
    if (@(128, 192, 320) -notcontains $kbps) { return @(400, @{ error = 'La calidad del MP3 debe ser 128, 192 o 320 kbps.' }) }
    $kbps = [int]$kbps
  }
  $calidad = if ($tipo -eq 'audio') { "MP3 $kbps kbps" } elseif ($altura) { "${altura}p" } elseif ($formato -match '^(hd|sd)$') { $formato.ToUpperInvariant() } else { 'Mejor calidad' }
  # El mismo video en la misma calidad daría el mismo archivo: no se baja dos veces a la vez.
  $igual = $script:Jobs | Where-Object { (Test-Activo $_) -and $_.url -eq $url -and $_.calidad -eq $calidad } | Select-Object -First 1
  if ($igual) { return @(409, @{ error = 'Ese video ya se está descargando en esa calidad.'; trabajo = (Get-JobInfo $igual) }) }
  if (@($script:Jobs | Where-Object { Test-Activo $_ }).Count -ge 20) { return @(409, @{ error = 'Ya hay 20 descargas pendientes: espera a que terminen algunas.' }) }
  $id = New-Id
  $j = @{
    id = $id; url = $url; sitio = $sitio; carpeta = $Sitios[$sitio].carpeta; tipo = $tipo; altura = $altura; formato = $formato; kbps = $kbps; calidad = $calidad
    fase = 'esperando'; cola = @(); proc = $null; paquete = $null; instalandoId = $null
    porcentaje = 0; velocidad = ''; eta = ''; titulo = $null; archivo = $null; error = $null
    archivoTxt = (Join-Path $Datos "$id-archivo.txt"); tituloTxt = (Join-Path $Datos "$id-titulo.txt"); temp = (Join-Path $Temporales $id)
  }
  [void]$script:Jobs.Add($j)
  Remove-Terminadas 20
  Start-Pendientes
  return @(200, (Get-JobInfo $j))
}

# ---------- HTTP mínimo ----------

$Estados = @{ 200 = 'OK'; 204 = 'No Content'; 400 = 'Bad Request'; 403 = 'Forbidden'; 404 = 'Not Found'; 405 = 'Method Not Allowed'; 409 = 'Conflict'; 413 = 'Payload Too Large'; 415 = 'Unsupported Media Type'; 500 = 'Internal Server Error' }

function Test-Origen([string]$o) { return $o -eq 'null' -or $o -match '^http://(127\.0\.0\.1|localhost)(:\d{1,5})?$' }

function Read-Request($stream) {
  $buf = New-Object byte[] 32768
  $total = 0
  $fin = -1
  $texto = ''
  while ($fin -lt 0) {
    if ($total -ge $buf.Length) { return $null }
    $n = $stream.Read($buf, $total, $buf.Length - $total)
    if ($n -le 0) { return $null }
    $total += $n
    $texto = [Text.Encoding]::ASCII.GetString($buf, 0, $total)
    $fin = $texto.IndexOf("`r`n`r`n")
  }
  $lineas = $texto.Substring(0, $fin) -split "`r`n"
  $primera = $lineas[0] -split ' '
  if ($primera.Count -lt 3) { return $null }
  $cab = @{}
  foreach ($l in ($lineas | Select-Object -Skip 1)) {
    $i = $l.IndexOf(':')
    if ($i -gt 0) { $cab[$l.Substring(0, $i).Trim().ToLowerInvariant()] = $l.Substring($i + 1).Trim() }
  }
  $largo = 0
  if ($cab['content-length']) { $largo = [int]$cab['content-length'] }
  if ($largo -gt 16384) { return @{ metodo = $primera[0]; ruta = $primera[1]; cab = $cab; cuerpo = $null; grande = $true } }
  $inicio = $fin + 4
  while ($total - $inicio -lt $largo) {
    $n = $stream.Read($buf, $total, $buf.Length - $total)
    if ($n -le 0) { break }
    $total += $n
  }
  $cuerpo = [Text.Encoding]::UTF8.GetString($buf, $inicio, [math]::Min($largo, $total - $inicio))
  return @{ metodo = $primera[0].ToUpperInvariant(); ruta = ($primera[1] -split '\?')[0]; cab = $cab; cuerpo = $cuerpo; grande = $false }
}

function Send-Response($stream, [int]$codigo, $obj, [string]$origen) {
  $json = if ($null -ne $obj) { ConvertTo-Json $obj -Depth 5 -Compress } else { '' }
  $bytes = [Text.Encoding]::UTF8.GetBytes($json)
  $h = "HTTP/1.1 $codigo $($Estados[$codigo])`r`n" +
    "Content-Type: application/json; charset=utf-8`r`n" +
    "Content-Length: $($bytes.Length)`r`n" +
    "Cache-Control: no-store`r`nConnection: close`r`n"
  if ($origen -and (Test-Origen $origen)) {
    $h += "Access-Control-Allow-Origin: $origen`r`nVary: Origin`r`n" +
      "Access-Control-Allow-Methods: GET, POST, OPTIONS`r`nAccess-Control-Allow-Headers: Content-Type`r`n" +
      "Access-Control-Allow-Private-Network: true`r`nAccess-Control-Max-Age: 600`r`n"
  }
  $hb = [Text.Encoding]::ASCII.GetBytes("$h`r`n")
  $stream.Write($hb, 0, $hb.Length)
  if ($bytes.Length) { $stream.Write($bytes, 0, $bytes.Length) }
  $stream.Flush()
}

function Invoke-Ruta($req) {
  $origen = $req.cab['origin']
  # Solo la Navaja: desde un archivo local (Origin: null) o servida en este mismo equipo.
  if ($origen -and -not (Test-Origen $origen)) { return @(403, @{ error = 'Origen no permitido.' }) }
  if ($req.cab['host'] -notmatch "^(127\.0\.0\.1|localhost):$Puerto$") { return @(403, @{ error = 'Host no permitido.' }) }
  if ($req.metodo -eq 'OPTIONS') { return @(204, $null) }
  if ($req.metodo -eq 'GET') {
    switch ($req.ruta) {
      '/estado' { return @(200, @{ app = 'navaja-ayudante'; version = $Version; ytdlp = (Find-YtDlp); ffmpeg = (Find-FFmpeg); winget = [bool](Find-WinGet); carpeta = $Carpeta; carpetas = @{ youtube = $Sitios.youtube.carpeta; facebook = $Sitios.facebook.carpeta } }) }
      '/trabajos' { return @(200, (Get-JobsInfo)) }
      '/info' { return @(200, (Get-InfoData)) }
      default { return @(404, @{ error = 'No existe.' }) }
    }
  }
  if ($req.metodo -ne 'POST') { return @(405, @{ error = 'Método no permitido.' }) }
  # Un POST tiene que venir de la Navaja y en JSON, lo que obliga al navegador a preguntar antes (CORS).
  if (-not $origen) { return @(403, @{ error = 'Falta el origen.' }) }
  if ($req.grande) { return @(413, @{ error = 'Petición demasiado grande.' }) }
  if ($req.cab['content-type'] -notmatch '^application/json') { return @(415, @{ error = 'Se esperaba JSON.' }) }
  $json = $null
  try { if ($req.cuerpo) { $json = $req.cuerpo | ConvertFrom-Json } } catch { return @(400, @{ error = 'JSON no válido.' }) }
  switch ($req.ruta) {
    '/descargar' {
      if (-not $json -or -not ($json.url -is [string])) { return @(400, @{ error = 'Falta la dirección del video.' }) }
      return Start-Descarga $json
    }
    '/info' {
      if (-not $json -or -not ($json.url -is [string])) { return @(400, @{ error = 'Falta la dirección del video.' }) }
      $sitio = if ($null -eq $json.sitio) { 'youtube' } else { Get-Sitio $json.sitio }
      if (-not $sitio) { return @(400, @{ error = 'Sitio no admitido.' }) }
      return Start-Info $json.url $sitio
    }
    '/cancelar' {
      $j = if ($json -and $json.id -is [string]) { Find-Job $json.id } else { $null }
      if (-not $j) { return @(404, @{ error = 'Esa descarga ya no existe.' }) }
      $c = Stop-Descarga $j
      Start-Pendientes
      return @(200, @{ cancelado = $c; trabajo = (Get-JobInfo $j) })
    }
    '/quitar' {
      # Quita de la lista las descargas que ya terminaron (las de un sitio, si se indica).
      Remove-Terminadas 0 ([string](Get-Sitio $json.sitio))
      return @(200, (Get-JobsInfo))
    }
    '/olvidar' {
      # «Limpiar todo» de la Navaja: olvida las descargas terminadas y la última consulta, salvo lo que esté en marcha.
      $sitio = [string](Get-Sitio $json.sitio)
      Remove-Terminadas 0 $sitio
      if ($script:Info -and $script:Info.fase -ne 'instalando' -and (-not $sitio -or $script:Info.sitio -eq $sitio)) { Stop-Info; $script:Info = $null }
      return @(200, @{ ok = $true })
    }
    '/abrir' {
      $sitio = Get-Sitio $json.sitio
      $dir = if ($sitio) { $Sitios[$sitio].carpeta } else { $Carpeta }
      New-Item -ItemType Directory -Force -Path $dir | Out-Null
      $a = if ($json -and $json.archivo -is [string]) { $json.archivo } else { $null }
      $dentro = $a -and @($Sitios.Values | Where-Object { $a.StartsWith($_.carpeta + '\', [StringComparison]::OrdinalIgnoreCase) }).Count
      if ($dentro -and $a -notmatch '\.\.' -and (Test-Path -LiteralPath $a -PathType Leaf)) {
        Start-Process explorer.exe -ArgumentList "/select,`"$a`""
      } else {
        Start-Process explorer.exe -ArgumentList "`"$dir`""
      }
      return @(200, @{ ok = $true })
    }
    default { return @(404, @{ error = 'No existe.' }) }
  }
}

function Invoke-Cliente($client) {
  $client.ReceiveTimeout = 3000
  $client.SendTimeout = 3000
  $stream = $client.GetStream()
  $req = Read-Request $stream
  if (-not $req) { return }
  $origen = $req.cab['origin']
  try { $r = Invoke-Ruta $req } catch { $r = @(500, @{ error = $_.Exception.Message }) }
  Send-Response $stream $r[0] $r[1] $origen
}

# ---------- Arranque ----------

$listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $Puerto)
try { $listener.Start() } catch {
  Write-Host "El puerto $Puerto ya está en uso: probablemente el ayudante ya está abierto."
  Start-Sleep -Seconds 3
  return
}
$Host.UI.RawUI.WindowTitle = 'Ayudante de la Navaja'
Write-Host "Ayudante de la Navaja $Version listo en http://127.0.0.1:$Puerto"
Write-Host "Los videos se guardan en $Carpeta y $($Sitios.facebook.carpeta)"
Write-Host 'Deja esta ventana abierta (puede estar minimizada) mientras uses la Navaja. Ctrl+C la cierra.'

try {
  while ($true) {
    foreach ($j in @($script:Jobs)) {
      try { Update-Job $j } catch { Set-Fallo $j $_.Exception.Message; Clear-Job $j }
    }
    try { Start-Pendientes } catch { }
    try { Update-Info } catch { if ($script:Info) { Set-Fallo $script:Info $_.Exception.Message } }
    if ($listener.Pending()) {
      $client = $listener.AcceptTcpClient()
      try { Invoke-Cliente $client } catch { } finally { $client.Close() }
    } else {
      Start-Sleep -Milliseconds 40
    }
  }
} finally {
  foreach ($j in @($script:Jobs)) { Stop-Descarga $j | Out-Null }
  Stop-Info
  $listener.Stop()
}
