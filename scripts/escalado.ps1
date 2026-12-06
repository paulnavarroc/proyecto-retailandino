<#
.SYNOPSIS
  Prepara el módulo 4B: ajusta cuotas, deja la capa de datos en el control-plane y activa el
  autoescalado horizontal (HPA) de catalogo, carrito y pagos (2 a 6 réplicas).

.DESCRIPTION
  Si PostgreSQL o el almacenamiento de objetos están en un worker, se mueven al control-plane.
  Como sus volúmenes son locales al nodo, eso borra los datos de prueba (pagos y comprobantes);
  el catálogo se vuelve a cargar solo. Después de esto, cualquiera de los 2 workers se puede
  apagar en la prueba de caída sin perder la base de datos.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\scripts\escalado.ps1
#>
$ErrorActionPreference = 'Continue'
$Raiz = Split-Path -Parent $PSScriptRoot
Set-Location $Raiz
function Paso([string]$t) { Write-Host "`n==> $t" -ForegroundColor Cyan }
function K { & kubectl @args 2>&1 | ForEach-Object { "$_" } | Out-Host }
function Esperar([string]$ns, [string]$recurso) {
    & kubectl rollout status -n $ns $recurso --timeout=300s 2>&1 | ForEach-Object { "$_" } | Out-Host
    if ($LASTEXITCODE -ne 0) { Write-Host "ERROR: $recurso no llegó a Ready en 300 s." -ForegroundColor Red; K get pods -n $ns -o wide; exit 1 }
}

Paso '1/4 Verificando el clúster y metrics-server'
& kubectl config use-context kind-retailandino *> $null
& kubectl get deployment metrics-server -n kube-system *> $null
if ($LASTEXITCODE -ne 0) {
    Write-Host 'Falta metrics-server. Ejecuta primero .\scripts\monitoreo.ps1' -ForegroundColor Red; exit 1
}

Paso '2/4 Ampliando cuotas de la zona privada (espacio para 6 réplicas por API)'
K apply -f k8s\01-cuotas.yaml

Paso '3/4 Capa de datos en el control-plane'
$nodoPg = (& kubectl get pod postgres-0 -n privada -o jsonpath='{.spec.nodeName}' 2>$null)
$nodoS3 = (& kubectl get pod objetos-0 -n privada -o jsonpath='{.spec.nodeName}' 2>$null)
Write-Host "  postgres-0 está en: $nodoPg   |   objetos-0 está en: $nodoS3"
if ($nodoPg -like '*control-plane' -and $nodoS3 -like '*control-plane') {
    Write-Host '  Ya están en el control-plane. Nada que mover.'
    K apply -f k8s\11-redis.yaml
} else {
    Write-Host '  Moviendo PostgreSQL, Redis y objetos al control-plane (se reinician los datos de prueba)...' -ForegroundColor Yellow
    K delete statefulset postgres objetos -n privada --wait=true
    K delete pvc datos-postgres-0 datos-objetos-0 -n privada --wait=true
    K apply -f k8s\10-postgres.yaml -f k8s\11-redis.yaml -f k8s\12-objetos.yaml
    Esperar privada statefulset/postgres
    Esperar privada statefulset/objetos
    Esperar privada deployment/redis
    # Las APIs crean sus tablas y el bucket al arrancar: se reinician para que los creen en la base nueva
    K rollout restart deployment catalogo carrito pagos -n privada
    Esperar privada deployment/catalogo
    Esperar privada deployment/carrito
    Esperar privada deployment/pagos
}
K get pods -n privada -o wide

Paso '4/4 Activando el autoescalado horizontal (HPA)'
K apply -f pruebas\hpa.yaml
Write-Host '  Esperando a que el HPA lea la CPU de los pods (hasta 1 min)...'
for ($i = 1; $i -le 12; $i++) {
    $objetivos = (& kubectl get hpa -n privada -o jsonpath='{.items[*].status.currentMetrics[0].resource.current.averageUtilization}' 2>$null)
    if ($objetivos -and (($objetivos.Trim() -split '\s+').Count -ge 3)) { break }
    Start-Sleep -Seconds 5
}
K get hpa -n privada
Write-Host ''
Write-Host 'LISTO. El HPA escala catalogo, carrito y pagos entre 2 y 6 réplicas al superar 60 % de CPU.' -ForegroundColor Green
Write-Host 'Siguiente: .\scripts\prueba-carga.ps1  (Cyber Wow)   y   .\scripts\prueba-caida.ps1  (caída de nodo)'
Write-Host 'Nota: si vuelves a aplicar k8s\ completo, los Deployments vuelven a 2 réplicas hasta que el HPA los ajuste.'
