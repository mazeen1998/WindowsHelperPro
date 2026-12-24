@echo off
rem Starts WindowsHelperPro without leaving a console window open.
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0WindowsHelperPro.ps1"
