@echo off
rem Abre el ayudante de la Navaja suiza (descargas de YouTube y Facebook). Ver navaja-ayudante.ps1.
powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Minimized -File "%~dp0navaja-ayudante.ps1" %*
