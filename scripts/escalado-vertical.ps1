<#
.SYNOPSIS
  Escalado VERTICAL de la base de datos sin reiniciarla: le sube CPU y RAM a postgres-0 en caliente
  (in-place pod resize, función estándar de Kubernetes 1.33+).

.DESCRIPTION
  El escalado horizontal (más réplicas) sirve para las APIs sin estado. Una base de datos con un solo
  nodo escribe en un único disco, así que se escala verticalmente: más CPU y RAM para el mismo pod.
  Aquí se hace sin reiniciar el contenedor (RESTARTS se mantiene igual) y sin cortar conexiones.
  Con -Revertir se vuelve a los valores originales.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\scripts\escalado-vertical.ps1
  powershell -ExecutionPolicy Bypass -File .\scripts\escalado-vertical.ps1 -Revertir
#>
param([switch]$Revertir)
$ErrorActionPreference = 'Continue'
$Raiz = Split-Path -Parent $PSScriptRoot
Set-Location $Raiz
New-Item -ItemType Directory -Force -Path evidencias | Out-Null
$archivo = "evidencias\escalado_vertical_$(Get-Date -Format yyyyMMdd_HHmmss).txt"
Start-Transcript -Path $archivo | Out-Null
function K { & kubectl @args 2>&1 | ForEach-Object { "$_" } | Out-Host }
function Recursos {
    $cols = 'custom-columns=POD:.metadata.name,NODO:.spec.nodeName,CPU_REQ:.spec.containers[0].resources.requests.cpu,CPU_LIM:.spec.containers[0].resources.limits.cpu,RAM_REQ:.spec.containers[0].resources.requests.memory,RAM_LIM:.spec.containers[0].resources.limits.memory,REINICIOS:.status.containerStatuses[0].restartCount,INICIO:.status.containerStatuses[0].state.running.startedAt'
    K get pod postgres-0 -n privada -o $cols
    Write-Host '  Recursos que el contenedor tiene aplicados realmente (status):'
    K get pod postgres-0 -n privada -o 'jsonpath={.status.containerStatuses[0].resources}'
    Write-Host ''
}

if ($Revertir) {
    $cpuReq = '200m'; $cpuLim = '1'; $ramReq = '256Mi'; $ramLim = '512Mi'
    Write-Host "`n==> Volviendo postgres-0 a sus recursos originales" -ForegroundColor Cyan
} else {
    $cpuReq = '500m'; $cpuLim = '2'; $ramReq = '512Mi'; $ramLim = '1Gi'
    Write-Host "`n==> Escalado vertical de postgres-0: CPU 1 -> 2 núcleos, RAM 512Mi -> 1Gi, sin reiniciar" -ForegroundColor Cyan
}

Write-Host "`n--- ANTES ---" -ForegroundColor Yellow
Recursos

# El parche va en un archivo: Windows PowerShell 5.1 rompe las comillas de un JSON pasado como argumento
$parche = Join-Path $env:TEMP 'retailandino-resize.json'
@"
{"spec":{"containers":[{"name":"postgres","resources":{"requests":{"cpu":"$cpuReq","memory":"$ramReq"},"limits":{"cpu":"$cpuLim","memory":"$ramLim"}}}]}}
"@ | Set-Content -Path $parche -Encoding ASCII
$inicio = Get-Date
# Parche "strategic merge" (el tipo por defecto): mezcla por nombre de contenedor y solo toca CPU y RAM.
# Con --type merge se reemplazaría el bloque resources completo y Kubernetes lo rechaza
# ("only cpu and memory resources are mutable"), porque parecería que se quita ephemeral-storage.
& kubectl patch pod postgres-0 -n privada --subresource resize --patch-file $parche 2>&1 | ForEach-Object { "$_" } | Out-Host
$okParche = ($LASTEXITCODE -eq 0)
if (-not $okParche) {
    Write-Host 'No se pudo redimensionar (ver el error de arriba). La base de datos no se tocó.' -ForegroundColor Red
    Write-Host 'Si el error dice "unknown flag: --subresource", actualiza kubectl: winget upgrade Kubernetes.kubectl' -ForegroundColor Yellow
} else {
    # Espera a que el kubelet aplique el cambio (desaparece la condición PodResizeInProgress)
    $aplicado = ''
    for ($i = 1; $i -le 30; $i++) {
        Start-Sleep -Seconds 2
        $aplicado = (& kubectl get pod postgres-0 -n privada -o 'jsonpath={.status.containerStatuses[0].resources.limits.cpu}' 2>$null)
        $condiciones = (& kubectl get pod postgres-0 -n privada -o 'jsonpath={.status.conditions[*].type}' 2>$null)
        if ($aplicado -eq $cpuLim -and $condiciones -notmatch 'PodResize') { break }
    }
    if ($aplicado -eq $cpuLim) {
        Write-Host ("  Cambio aplicado en {0:N1} s" -f ((Get-Date) - $inicio).TotalSeconds) -ForegroundColor Green
    } else {
        Write-Host '  El kubelet aún no aplica el cambio. Condiciones del pod:' -ForegroundColor Yellow
        K get pod postgres-0 -n privada -o 'jsonpath={.status.conditions}'
    }
}

Write-Host "`n--- DESPUÉS ---" -ForegroundColor Yellow
Recursos
if ($okParche) { Write-Host '  Si REINICIOS e INICIO no cambiaron, la base de datos nunca se detuvo.' -ForegroundColor Green }

Write-Host "`n--- La tienda sigue respondiendo ---" -ForegroundColor Yellow
try {
    $r = Invoke-RestMethod 'http://127.0.0.1:8088/api/catalogo/productos' -TimeoutSec 5 -ErrorAction Stop
    Write-Host "  Catálogo OK: $($r.productos.Count) productos" -ForegroundColor Green
} catch { Write-Host "  La tienda no respondió: $($_.Exception.Message)" -ForegroundColor Red }

Write-Host ''
Write-Host 'Nota: el cambio vive en el pod. Si el pod se recrea, vuelve a los valores del StatefulSet'
Write-Host '(k8s\10-postgres.yaml). En producción se automatiza con el Vertical Pod Autoscaler (VPA).'
Stop-Transcript | Out-Null
Write-Host "Evidencia guardada en $archivo" -ForegroundColor Green
