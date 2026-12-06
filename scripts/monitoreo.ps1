<#
.SYNOPSIS
  Instala el monitoreo de RetailAndino (módulo 4A) sobre el clúster ya levantado:
  metrics-server, kube-state-metrics, Prometheus, blackbox-exporter y Grafana con su dashboard.
  Deja la evidencia en evidencias\monitoreo_<fecha>.txt

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\scripts\monitoreo.ps1
#>
$ErrorActionPreference = 'Continue'
$Raiz = Split-Path -Parent $PSScriptRoot
Set-Location $Raiz
New-Item -ItemType Directory -Force -Path evidencias | Out-Null
$archivo = "evidencias\monitoreo_$(Get-Date -Format yyyyMMdd_HHmmss).txt"
Start-Transcript -Path $archivo | Out-Null

$Base = 'http://127.0.0.1:8088'   # IPv4 directo: kind publica el puerto solo en IPv4
function Paso([string]$t) { Write-Host "`n==> $t" -ForegroundColor Cyan }
function K { & kubectl @args 2>&1 | ForEach-Object { "$_" } | Out-Host }
function Fallar([string]$mensaje) {
    Write-Host $mensaje -ForegroundColor Red
    Stop-Transcript | Out-Null
    exit 1
}

# ---------------------------------------------------------------------------
Paso '1/5 Verificando que el clúster retailandino esté arriba'
& kubectl config use-context kind-retailandino *> $null
& kubectl get deployment web -n publica *> $null
if ($LASTEXITCODE -ne 0) { Fallar 'No encuentro la tienda. Ejecuta primero .\scripts\levantar.ps1' }

# ---------------------------------------------------------------------------
Paso '2/5 Instalando el monitoreo (kubectl apply -k monitoreo)'
$intento = 0
while ($true) {
    $intento++
    & kubectl apply -k monitoreo 2>&1 | ForEach-Object { "$_" } | Out-Host
    if ($LASTEXITCODE -eq 0) { break }
    if ($intento -ge 5) { Fallar 'No se pudieron aplicar los manifiestos de monitoreo\' }
    Write-Host "  Reintentando en 10 s ($intento/5)..." -ForegroundColor Yellow
    Start-Sleep -Seconds 10
}

# ---------------------------------------------------------------------------
Paso '3/5 Esperando a que los componentes estén listos (la primera vez descarga imágenes: 2-5 min)'
$componentes = @(
    @('kube-system', 'deployment/metrics-server'), @('kube-system', 'deployment/kube-state-metrics'),
    @('monitoreo', 'deployment/blackbox-exporter'), @('monitoreo', 'deployment/prometheus'),
    @('monitoreo', 'deployment/grafana')
)
foreach ($c in $componentes) {
    & kubectl rollout status -n $c[0] $c[1] --timeout=300s 2>&1 | ForEach-Object { "$_" } | Out-Host
    if ($LASTEXITCODE -ne 0) {
        $app = $c[1].Split('/')[1]
        Write-Host "`nERROR: $app no llegó a Ready en 300 s. Diagnóstico:" -ForegroundColor Red
        K get pods -n $c[0] -o wide
        & kubectl describe pods -n $c[0] | Select-String -Pattern 'Name:|Image:|Reason:|Warning|Failed|Back-off|Unhealthy' | ForEach-Object { $_.Line }
        Fallar "Revisa los eventos y el estado de los pods mostrados arriba."
    }
}
K get pods -n monitoreo -o wide

# ---------------------------------------------------------------------------
Paso '4/5 Comprobando que Prometheus recolecta métricas de todos los objetivos'
$listo = $false
for ($i = 1; $i -le 20 -and -not $listo; $i++) {
    try {
        $t = Invoke-RestMethod "$Base/prometheus/api/v1/targets?state=active" -TimeoutSec 5 -ErrorAction Stop
        $resumen = $t.data.activeTargets | Group-Object { $_.labels.job } | ForEach-Object {
            $arriba = @($_.Group | Where-Object { $_.health -eq 'up' }).Count
            [pscustomobject]@{ Job = $_.Name; Arriba = $arriba; Total = $_.Count }
        }
        $listo = ($resumen.Count -ge 5) -and -not ($resumen | Where-Object { $_.Arriba -lt $_.Total })
        if (-not $listo) { Start-Sleep -Seconds 6 }
    } catch { Start-Sleep -Seconds 6 }
}
if ($resumen) { $resumen | Sort-Object Job | Format-Table -AutoSize | Out-Host }
if ($listo) {
    Write-Host '  Todos los objetivos de Prometheus están UP.' -ForegroundColor Green
} else {
    Write-Host "  Algunos objetivos aún no están UP. Revisa $Base/prometheus/targets" -ForegroundColor Yellow
}

# kubectl top usa metrics-server (lo mismo que usará el HPA). Tarda ~1 min en tener datos.
for ($i = 1; $i -le 12; $i++) {
    $top = & kubectl top nodes 2>$null
    if ($LASTEXITCODE -eq 0) { break }
    Start-Sleep -Seconds 5
}
Write-Host "`n  kubectl top nodes / pods (datos de metrics-server):"
$top | Out-Host
K top pods -n privada

# ---------------------------------------------------------------------------
Paso '5/5 Comprobando Grafana'
try {
    $salud = Invoke-RestMethod "$Base/grafana/api/health" -TimeoutSec 10 -ErrorAction Stop
    Write-Host "  Grafana $($salud.version): base de datos $($salud.database)" -ForegroundColor Green
} catch { Write-Host "  Grafana aún no responde: $($_.Exception.Message)" -ForegroundColor Yellow }

Write-Host ''
Write-Host 'LISTO. Monitoreo instalado:' -ForegroundColor Green
Write-Host "  Grafana    : $Base/grafana/   (dashboard 'RetailAndino · Tienda online'; para editar: admin / RetailAndino2026)"
Write-Host "  Prometheus : $Base/prometheus/  (Status > Targets, y Alerts para las alertas)"
Write-Host '  Para que los gráficos se muevan: .\scripts\trafico.ps1'
Stop-Transcript | Out-Null
Write-Host "Evidencia guardada en $archivo" -ForegroundColor Green
Start-Process "$Base/grafana/d/retailandino"
