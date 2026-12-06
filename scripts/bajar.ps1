<#
.SYNOPSIS
  Elimina el clúster kind de RetailAndino (borra también los datos de PostgreSQL y de objetos)
  y apaga el clúster Spark si está encendido (sus resultados en spark\salida\ se conservan).
  Las imágenes Docker se conservan, así que volver a levantar es más rápido.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\scripts\bajar.ps1
#>
$ErrorActionPreference = 'Continue'
& kind delete cluster --name retailandino
if ($LASTEXITCODE -eq 0) { Write-Host 'Clúster retailandino eliminado.' -ForegroundColor Green }

# Spark (módulo 3): se apaga solo si está encendido
$spark = docker ps --filter 'name=^spark-master$' --format '{{.Names}}' 2>$null
if ($spark) {
    & docker compose -f (Join-Path (Split-Path -Parent $PSScriptRoot) 'spark\docker-compose.yml') down
    Write-Host 'Clúster Spark apagado.' -ForegroundColor Green
}
