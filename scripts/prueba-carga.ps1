<#
.SYNOPSIS
  Prueba de carga "Cyber Wow" con k6 para demostrar el autoescalado (HPA).
  Muestra en vivo la CPU y las réplicas de cada API y guarda todo en evidencias\.

.DESCRIPTION
  k6 corre en un contenedor de Docker conectado a la red "kind", así que no hay que instalar nada.
  Duración: ~9 min (normal -> pico -> calma). Con -Corta dura ~3 min (para ensayar).
  Mientras corre, abre Grafana: http://127.0.0.1:8088/grafana/d/retailandino

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\scripts\prueba-carga.ps1
  powershell -ExecutionPolicy Bypass -File .\scripts\prueba-carga.ps1 -Pico 120
  powershell -ExecutionPolicy Bypass -File .\scripts\prueba-carga.ps1 -Corta
#>
param(
    [int]$Pico = 80,       # usuarios virtuales simultáneos en el pico
    [switch]$Corta
)
$ErrorActionPreference = 'Continue'
$Raiz = Split-Path -Parent $PSScriptRoot
Set-Location $Raiz
New-Item -ItemType Directory -Force -Path evidencias | Out-Null
$fecha = Get-Date -Format yyyyMMdd_HHmmss
$archivo = "evidencias\carga_$fecha.txt"
$csv = Join-Path $Raiz "evidencias\carga_hpa_$fecha.csv"
Start-Transcript -Path $archivo | Out-Null
function K { & kubectl @args 2>&1 | ForEach-Object { "$_" } | Out-Host }
function Paso([string]$t) { Write-Host "`n==> $t" -ForegroundColor Cyan }

& kubectl get hpa catalogo -n privada *> $null
if ($LASTEXITCODE -ne 0) { Write-Host 'No hay HPA. Ejecuta primero .\scripts\escalado.ps1' -ForegroundColor Red; Stop-Transcript | Out-Null; exit 1 }

Paso 'ANTES de la carga'
K get hpa -n privada
K get deployments -n privada
K top pods -n privada

Paso "Lanzando k6: hasta $Pico clientes simultáneos$(if ($Corta) { ' (versión corta)' })"
Write-Host '  Mira Grafana mientras tanto: http://127.0.0.1:8088/grafana/d/retailandino'
$argumentos = @('run', '--rm', '--network', 'kind',
    '-v', "$Raiz\pruebas:/pruebas:ro", '-v', "$Raiz\evidencias:/out",
    '-e', "PICO=$Pico", '-e', "SALIDA=/out/k6_$fecha", '-e', "CORTA=$(if ($Corta) { '1' } else { '0' })",
    'grafana/k6:1.3.0', 'run', '--quiet', '/pruebas/carga-cyberwow.js')
$k6 = Start-Job -ScriptBlock { param($a) & docker @a 2>&1 | ForEach-Object { "$_" } } -ArgumentList (, $argumentos)

# Mientras k6 corre: cada 10 s se registra la CPU y las réplicas de cada HPA
'hora,hpa,cpu_porcentaje,replicas_actuales,replicas_deseadas' | Set-Content -Path $csv -Encoding UTF8
$inicio = Get-Date
$maximos = @{}
while ($k6.State -eq 'Running') {
    $hpas = $null
    try { $hpas = (& kubectl get hpa -n privada -o json 2>$null | Out-String | ConvertFrom-Json).items } catch { }
    $hora = Get-Date -Format HH:mm:ss
    $linea = @()
    foreach ($h in $hpas) {
        $cpu = $h.status.currentMetrics | Select-Object -First 1 | ForEach-Object { $_.resource.current.averageUtilization }
        if ($null -eq $cpu) { $cpu = '--' }
        $act = $h.status.currentReplicas; $des = $h.status.desiredReplicas; $n = $h.metadata.name
        "$hora,$n,$cpu,$act,$des" | Add-Content -Path $csv -Encoding UTF8
        $linea += ('{0,-9} CPU {1,4}%  réplicas {2}->{3}' -f $n, $cpu, $act, $des)
        if (-not $maximos.ContainsKey($n) -or $act -gt $maximos[$n]) { $maximos[$n] = $act }
    }
    $t = [int]((Get-Date) - $inicio).TotalSeconds
    Write-Host ("  [{0} | {1,3}s] {2}" -f $hora, $t, ($linea -join '  |  '))
    Start-Sleep -Seconds 10
}

Paso 'Resultado de k6'
Receive-Job $k6 | Out-Host
Remove-Job $k6

Paso 'DESPUÉS de la carga'
K get hpa -n privada
K get deployments -n privada
K get pods -n privada -o wide
K describe hpa catalogo -n privada | Select-String -Pattern 'SuccessfulRescale|New size' | ForEach-Object { $_.Line }

Paso 'Resumen del autoescalado'
foreach ($n in ($maximos.Keys | Sort-Object)) {
    Write-Host ("  {0,-9} llegó a {1} réplicas (mínimo 2, máximo 6)" -f $n, $maximos[$n])
}
Write-Host ''
Write-Host 'Si alguna réplica sigue arriba, el HPA la bajará solo tras ~1 min de calma (1 réplica cada 30 s).'
Write-Host "Evidencias: $archivo, $csv y evidencias\k6_$fecha.txt/.json" -ForegroundColor Green
Stop-Transcript | Out-Null
