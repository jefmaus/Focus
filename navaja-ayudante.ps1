# Ayudante de la Navaja suiza
#
# La Navaja es una página web y el navegador no le deja ejecutar programas. Este ayudante escucha
# solo en 127.0.0.1 y hace por ella lo que una página no puede: descargar videos de YouTube con
# yt-dlp y FFmpeg, que instala con winget la primera vez que hacen falta.
#
#   navaja-ayudante.cmd               lo abre (déjalo minimizado mientras uses la Navaja)
#   navaja-ayudante.cmd -Instalar     además hace que se abra solo, oculto, al iniciar Windows
#   navaja-ayudante.cmd -Desinstalar  quita ese inicio automático
#
# Este archivo debe guardarse en UTF-8 con BOM: Windows PowerShell 5.1 lee los .ps1 sin BOM como ANSI.

param([switch]$Instalar, [switch]$Desinstalar)

$ErrorActionPreference = 'Stop'
$Version = '1.0'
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
  $lnk.Description = 'Ayudante de la Navaja suiza (descargas de YouTube)'
  $lnk.Save()
  Write-Host 'Listo: el ayudante se abrirá solo al iniciar Windows.'
}

# ---------- Carpetas ----------

New-Item -ItemType Directory -Force -Path $Datos | Out-Null

function Get-CarpetaDescargas {
  try {
    $p = (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path
    if ($p -and (Test-Path -LiteralPath $p)) { return $p }
  } catch { }
  return Join-Path $env:USERPROFILE 'Downloads'
}
$Carpeta = Join-Path (Get-CarpetaDescargas) 'YouTube'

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
  private string progreso = "";
  private string error = "";
  private bool uniendo = false;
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
    Proceso.OutputDataReceived += Recibir;
    Proceso.ErrorDataReceived += Recibir;
    Proceso.Start();
    Proceso.StandardInput.Close();
    Proceso.BeginOutputReadLine();
    Proceso.BeginErrorReadLine();
  }

  private void Recibir(object sender, DataReceivedEventArgs e) {
    if (e.Data == null) return;
    string l = e.Data.Trim();
    if (l.Length == 0) return;
    lock (cerrojo) {
      if (l.StartsWith("NAVAJA|")) { progreso = l; return; }
      if (l.StartsWith("[download] Destination: ")) destinos.Add(l.Substring(24));
      else if (l.StartsWith("[Merger]")) uniendo = true;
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

# ---------- El trabajo en curso (uno a la vez) ----------

$script:Job = $null

function Test-Ocupado { return $script:Job -and @('instalando', 'video', 'audio', 'uniendo') -contains $script:Job.fase }

function Set-JobError([string]$mensaje) {
  $script:Job.fase = 'error'
  $script:Job.error = $mensaje
  $script:Job.proc = $null
  Write-Host "  Error: $mensaje"
}

function Start-Siguiente {
  $j = $script:Job
  if ($j.cola.Count -gt 0) {
    $id = $j.cola[0]
    $j.cola = @($j.cola | Select-Object -Skip 1)
    $winget = Find-WinGet
    if (-not $winget) { Set-JobError 'Falta winget («Instalador de aplicación» de Microsoft Store), que hace falta para instalar yt-dlp y FFmpeg.'; return }
    $j.fase = 'instalando'
    $j.paquete = $Paquetes[$id]
    $j.instalandoId = $id
    Write-Host "  Instalando $($Paquetes[$id]) con winget..."
    $j.proc = New-Object NavajaProceso($winget, "install --id $id -e --silent --accept-source-agreements --accept-package-agreements")
    return
  }
  $yt = Find-YtDlp
  $ff = Find-FFmpeg
  if (-not $yt) { Set-JobError 'No se encontró yt-dlp después de instalarlo.'; return }
  if (-not $ff) { Set-JobError 'No se encontró FFmpeg después de instalarlo.'; return }
  New-Item -ItemType Directory -Force -Path $Carpeta | Out-Null
  foreach ($f in @($j.archivoTxt, $j.tituloTxt)) { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force } }
  $argv = @(
    '--ffmpeg-location', $ff,
    '-f', 'bestvideo+bestaudio/best',
    '--merge-output-format', 'mkv',
    '--no-playlist', '--newline', '--no-mtime', '--no-simulate', '--encoding', 'utf-8',
    '-P', $Carpeta,
    '-o', '%(title)s [%(id)s].%(ext)s',
    '--progress-template', 'download:NAVAJA|%(progress._percent_str)s|%(progress._speed_str)s|%(progress._eta_str)s',
    '--print-to-file', 'before_dl:%(title)s', $j.tituloTxt,
    '--print-to-file', 'after_move:filepath', $j.archivoTxt,
    '--', $j.url)
  $j.fase = 'video'
  $j.paquete = $null
  Write-Host "  Descargando $($j.url)"
  $j.proc = New-Object NavajaProceso($yt, (($argv | ForEach-Object { ConvertTo-Arg $_ }) -join ' '))
}

function Read-Primera([string]$path) {
  if (-not (Test-Path -LiteralPath $path)) { return $null }
  $l = [IO.File]::ReadAllLines($path, [Text.Encoding]::UTF8) | Where-Object { $_.Trim() } | Select-Object -Last 1
  if ($l) { return $l.Trim() }
  return $null
}

function Update-Job {
  $j = $script:Job
  if (-not $j -or -not $j.proc) { return }
  $p = $j.proc
  if ($j.fase -ne 'instalando') {
    if (-not $j.titulo) { $j.titulo = Read-Primera $j.tituloTxt }
    if ($p.Uniendo) { $j.fase = 'uniendo' }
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
    $ok = if ($j.instalandoId -eq 'yt-dlp.yt-dlp') { Find-YtDlp } else { Find-FFmpeg }
    if (-not $ok) {
      $detalle = ($p.Ultimas() | Select-Object -Last 1)
      Set-JobError "No se pudo instalar $($j.paquete) (winget terminó con el código $codigo). $detalle"
      return
    }
    $j.proc = $null
    Start-Siguiente
    return
  }
  $archivo = Read-Primera $j.archivoTxt
  if ($codigo -eq 0 -and $archivo -and (Test-Path -LiteralPath $archivo)) {
    $j.fase = 'listo'
    $j.archivo = $archivo
    $j.porcentaje = 100
    $j.proc = $null
    Write-Host "  Listo: $archivo"
    return
  }
  $msg = $p.Error
  if (-not $msg) { $msg = ($p.Ultimas() | Select-Object -Last 1) }
  if (-not $msg) { $msg = "yt-dlp terminó con el código $codigo." }
  $msg = $msg -replace '^ERROR:\s*', '' -replace '^\[[^\]]+\]\s*[\w-]+:\s*', ''
  # Los errores más comunes, en español. El resto se muestra como lo da yt-dlp.
  if ($msg -match 'not a bot') { $msg = 'YouTube está pidiendo confirmar que no eres un robot y bloquea las descargas desde esta conexión. Suele pasar con VPN, redes de empresa o tras muchas descargas seguidas: prueba más tarde o desde otra red.' }
  elseif ($msg -match 'Private video') { $msg = 'El video es privado.' }
  elseif ($msg -match 'Video unavailable|This video is unavailable') { $msg = 'El video no está disponible (puede haberse borrado o estar bloqueado en tu país).' }
  elseif ($msg -match 'confirm your age|age-restricted') { $msg = 'El video tiene restricción de edad y YouTube exige iniciar sesión para verlo.' }
  elseif ($msg -match 'members-only|Join this channel') { $msg = 'El video es solo para miembros del canal.' }
  elseif ($msg -match 'Unable to download|getaddrinfo|timed out|Connection') { $msg = "No se pudo conectar con YouTube. Revisa tu conexión a internet. ($msg)" }
  Set-JobError $msg
}

function Stop-Descarga {
  $j = $script:Job
  if (-not (Test-Ocupado)) { return $false }
  if ($j.proc -and -not $j.proc.Termino) {
    & taskkill.exe /T /F /PID $j.proc.Proceso.Id 2>&1 | Out-Null
    try { $j.proc.Proceso.WaitForExit(5000) | Out-Null } catch { }
  }
  # Borra lo que quedó a medias de esta descarga (solo dentro de la carpeta de descargas).
  if ($j.fase -ne 'instalando' -and $j.proc) {
    foreach ($d in $j.proc.Destinos()) {
      $full = if ([IO.Path]::IsPathRooted($d)) { $d } else { Join-Path $Carpeta $d }
      if (-not $full.StartsWith($Carpeta + '\', [StringComparison]::OrdinalIgnoreCase)) { continue }
      foreach ($f in @($full, "$full.part", "$full.ytdl")) {
        if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
      }
    }
  }
  $j.fase = 'cancelado'
  $j.proc = $null
  Write-Host '  Cancelado.'
  return $true
}

function Get-JobInfo {
  $j = $script:Job
  if (-not $j) { return @{ fase = 'ninguno' } }
  return @{
    id = $j.id; url = $j.url; fase = $j.fase; paquete = $j.paquete
    porcentaje = $j.porcentaje; velocidad = $j.velocidad; eta = $j.eta
    titulo = $j.titulo; archivo = $j.archivo; error = $j.error
  }
}

# Misma regla que la Navaja: un video de youtube.com o youtu.be, sin espacios ni comillas.
$UrlYouTube = '^https?://((www|m|music)\.)?youtube\.com/(watch\?[^\s"''<>`]*v=[\w-]{6,}|shorts/[\w-]{6,}|live/[\w-]{6,}|embed/[\w-]{6,})[^\s"''<>`]*$|^https?://youtu\.be/[\w-]{6,}[^\s"''<>`]*$'

function Start-Descarga([string]$url) {
  $url = $url.Trim()
  if ($url -notmatch '^https?://') { $url = "https://$url" }
  if ($url -notmatch $UrlYouTube) { return @(400, @{ error = 'Esa dirección no es de un video de YouTube.' }) }
  if (Test-Ocupado) { return @(409, @{ error = 'Ya hay una descarga en curso.'; trabajo = (Get-JobInfo) }) }
  $id = [guid]::NewGuid().ToString('N').Substring(0, 12)
  $cola = @()
  if (-not (Find-YtDlp)) { $cola += 'yt-dlp.yt-dlp' }
  if (-not (Find-FFmpeg)) { $cola += 'Gyan.FFmpeg' }
  $script:Job = @{
    id = $id; url = $url; fase = 'video'; cola = $cola; proc = $null; paquete = $null; instalandoId = $null
    porcentaje = 0; velocidad = ''; eta = ''; titulo = $null; archivo = $null; error = $null
    archivoTxt = (Join-Path $Datos "$id-archivo.txt"); tituloTxt = (Join-Path $Datos "$id-titulo.txt")
  }
  Get-ChildItem -LiteralPath $Datos -Filter '*.txt' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
  Start-Siguiente
  return @(200, (Get-JobInfo))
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
      '/estado' { return @(200, @{ app = 'navaja-ayudante'; version = $Version; ytdlp = (Find-YtDlp); ffmpeg = (Find-FFmpeg); winget = [bool](Find-WinGet); carpeta = $Carpeta }) }
      '/trabajo' { return @(200, (Get-JobInfo)) }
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
      return Start-Descarga $json.url
    }
    '/cancelar' { return @(200, @{ cancelado = (Stop-Descarga); trabajo = (Get-JobInfo) }) }
    '/abrir' {
      New-Item -ItemType Directory -Force -Path $Carpeta | Out-Null
      $a = if ($json -and $json.archivo -is [string]) { $json.archivo } else { $null }
      if ($a -and $a.StartsWith($Carpeta + '\', [StringComparison]::OrdinalIgnoreCase) -and $a -notmatch '\.\.' -and (Test-Path -LiteralPath $a -PathType Leaf)) {
        Start-Process explorer.exe -ArgumentList "/select,`"$a`""
      } else {
        Start-Process explorer.exe -ArgumentList "`"$Carpeta`""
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
Write-Host "Los videos se guardan en $Carpeta"
Write-Host 'Deja esta ventana abierta (puede estar minimizada) mientras uses la Navaja. Ctrl+C la cierra.'

try {
  while ($true) {
    try { Update-Job } catch { if ($script:Job) { Set-JobError $_.Exception.Message } }
    if ($listener.Pending()) {
      $client = $listener.AcceptTcpClient()
      try { Invoke-Cliente $client } catch { } finally { $client.Close() }
    } else {
      Start-Sleep -Milliseconds 40
    }
  }
} finally {
  if (Test-Ocupado) { Stop-Descarga | Out-Null }
  $listener.Stop()
}
