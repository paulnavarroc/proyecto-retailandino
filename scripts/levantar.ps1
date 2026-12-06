<#
.SYNOPSIS
  Levanta todo el prototipo de RetailAndino en local: clúster kind (1 control-plane + 2 workers),
  Ingress NGINX, bases de datos, almacenamiento de objetos y los microservicios.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\scripts\levantar.ps1
  powershell -ExecutionPolicy Bypass -File .\scripts\levantar.ps1 -Reconstruir   # tras cambiar código
#>
param(
    [switch]$Reconstruir   # vuelve a construir las imágenes y reinicia los pods
)

# 'Continue' a propósito: en Windows PowerShell 5.1, 'Stop' convierte en error cualquier texto que
# kind o docker escriban en stderr. Los fallos reales se detectan con $LASTEXITCODE en Ejecutar.
$ErrorActionPreference = 'Continue'
$Raiz = Split-Path -Parent $PSScriptRoot
Set-Location $Raiz

$Cluster  = 'retailandino'
$Version  = '1.0'
$Servicios = @('catalogo', 'carrito', 'pagos', 'web')
$UrlTienda = 'http://localhost:8088'
$UrlPrueba = 'http://127.0.0.1:8088'   # IPv4 directo: kind publica el puerto solo en IPv4

function Paso([string]$Texto) { Write-Host "`n==> $Texto" -ForegroundColor Cyan }

function Ejecutar {
    # Ejecuta un comando externo y se detiene si falla
    param([string]$Comando, [string[]]$Argumentos)
    Write-Host "  > $Comando $($Argumentos -join ' ')" -ForegroundColor DarkGray
    & $Comando @Argumentos
    if ($LASTEXITCODE -ne 0) { throw "Falló: $Comando $($Argumentos -join ' ')" }
}

# ---------------------------------------------------------------------------
Paso '1/7 Verificando requisitos (Docker, kind, kubectl)'
$faltan = @()
foreach ($herramienta in 'docker', 'kind', 'kubectl') {
    if (-not (Get-Command $herramienta -ErrorAction SilentlyContinue)) { $faltan += $herramienta }
}
if ($faltan.Count -gt 0) {
    Write-Host "Faltan: $($faltan -join ', ')" -ForegroundColor Red
    Write-Host 'Instálalos con:  winget install Kubernetes.kind   y   winget install Kubernetes.kubectl'
    Write-Host 'Luego cierra y vuelve a abrir PowerShell.'
    exit 1
}
docker info *> $null
if ($LASTEXITCODE -ne 0) { Write-Host 'Docker Desktop no está encendido. Ábrelo y espera a que diga "Engine running".' -ForegroundColor Red; exit 1 }

# ---------------------------------------------------------------------------
Paso '2/7 Clúster kind (1 control-plane + 2 workers)'
$clusters = (& kind get clusters 2>$null)
if ($clusters -contains $Cluster) {
    Write-Host "  El clúster '$Cluster' ya existe, se reutiliza."
} else {
    Ejecutar kind @('create', 'cluster', '--config', 'kind\cluster.yaml', '--wait', '120s')
}
Ejecutar kubectl @('config', 'use-context', "kind-$Cluster")
Ejecutar kubectl @('get', 'nodes', '-o', 'wide')

# ---------------------------------------------------------------------------
Paso '3/7 Construyendo las imágenes Docker de los microservicios'
foreach ($s in $Servicios) {
    $imagen = "retailandino/${s}:$Version"
    $existe = (& docker images -q $imagen)
    if ($existe -and -not $Reconstruir) { Write-Host "  $imagen ya existe (usa -Reconstruir para rehacerla)"; continue }
    if ($s -eq 'web') {
        Ejecutar docker @('build', '-t', $imagen, 'servicios\web')
    } else {
        Ejecutar docker @('build', '-t', $imagen, '-f', "servicios\$s\Dockerfile", 'servicios')
    }
}

# ---------------------------------------------------------------------------
Paso '4/7 Cargando las imágenes en los nodos de kind'
foreach ($s in $Servicios) {
    $imagen = "retailandino/${s}:$Version"
    & kind load docker-image $imagen --name $Cluster
    if ($LASTEXITCODE -ne 0) {
        # Alternativa para Docker Desktop con "containerd image store": exportar a .tar y cargar el archivo
        Write-Host "  Reintentando $imagen con docker save..." -ForegroundColor Yellow
        $tar = Join-Path $env:TEMP "retailandino-$s.tar"
        Ejecutar docker @('save', '-o', $tar, $imagen)
        Ejecutar kind @('load', 'image-archive', $tar, '--name', $Cluster)
        Remove-Item $tar -ErrorAction SilentlyContinue
    }
}

# ---------------------------------------------------------------------------
Paso '5/7 Instalando el balanceador de entrada (Ingress NGINX)'
Ejecutar kubectl @('apply', '-f', 'plataforma\ingress-nginx-kind-v1.13.3.yaml')
Ejecutar kubectl @('wait', '--namespace', 'ingress-nginx', '--for=condition=ready', 'pod',
                   '--selector=app.kubernetes.io/component=controller', '--timeout=300s')

# ---------------------------------------------------------------------------
Paso '6/7 Desplegando namespaces, cuotas, red, datos y microservicios (k8s\)'
$intento = 0
while ($true) {
    $intento++
    & kubectl apply -f k8s\
    if ($LASTEXITCODE -eq 0) { break }
    # El webhook del Ingress puede tardar unos segundos más que el controlador
    if ($intento -ge 6) { throw 'No se pudieron aplicar los manifiestos de k8s\' }
    Write-Host "  Reintentando en 10 s ($intento/6)..." -ForegroundColor Yellow
    Start-Sleep -Seconds 10
}
if ($Reconstruir) {
    Ejecutar kubectl @('rollout', 'restart', 'deployment', '-n', 'privada', 'catalogo', 'carrito', 'pagos')
    Ejecutar kubectl @('rollout', 'restart', 'deployment', '-n', 'publica', 'web')
}

# ---------------------------------------------------------------------------
Paso '7/7 Esperando a que todo esté listo'
$recursos = @(
    @('privada', 'statefulset/postgres'), @('privada', 'statefulset/objetos'), @('privada', 'deployment/redis'),
    @('privada', 'deployment/catalogo'), @('privada', 'deployment/carrito'), @('privada', 'deployment/pagos'),
    @('publica', 'deployment/web')
)
foreach ($r in $recursos) {
    Write-Host "  > kubectl rollout status -n $($r[0]) $($r[1])" -ForegroundColor DarkGray
    & kubectl rollout status -n $r[0] $r[1] --timeout=300s
    if ($LASTEXITCODE -ne 0) {
        # Diagnóstico automático: estado de los pods, eventos y logs del componente que no arrancó
        $app = $r[1].Split('/')[1]
        Write-Host "`nERROR: $app no llegó a Ready en 300 s. Diagnóstico:" -ForegroundColor Red
        Write-Host "`n--- Pods de $($r[0]) ---" -ForegroundColor Yellow
        & kubectl get pods -n $r[0] -o wide
        Write-Host "`n--- Eventos de los pods de $app ---" -ForegroundColor Yellow
        & kubectl describe pods -n $r[0] -l "app=$app" | Select-String -Pattern 'Image:|State:|Reason:|Ready:|Warning|Failed|Back-off|Unhealthy|Error' | ForEach-Object { $_.Line }
        Write-Host "`n--- Logs de $app (últimas 30 líneas) ---" -ForegroundColor Yellow
        & kubectl logs -n $r[0] -l "app=$app" --tail=30 --all-containers --prefix
        Write-Host "`n--- Últimos eventos de $($r[0]) ---" -ForegroundColor Yellow
        & kubectl get events -n $r[0] --sort-by=.lastTimestamp | Select-Object -Last 15
        Write-Host "`n--- Cuota de $($r[0]) ---" -ForegroundColor Yellow
        & kubectl describe resourcequota -n $r[0]
        exit 1
    }
}

$ok = $false
$ultimoError = ''
for ($i = 1; $i -le 30 -and -not $ok; $i++) {
    try {
        $resp = Invoke-RestMethod "$UrlPrueba/api/catalogo/productos" -TimeoutSec 5 -ErrorAction Stop
        $ok = $resp.productos.Count -gt 0
    } catch { $ultimoError = $_.Exception.Message; Start-Sleep -Seconds 3 }
}

Write-Host ''
Ejecutar kubectl @('get', 'pods', '-n', 'privada', '-o', 'wide')
Ejecutar kubectl @('get', 'pods', '-n', 'publica', '-o', 'wide')
Write-Host ''
if ($ok) {
    Write-Host "LISTO. Tienda online en $UrlTienda ($($resp.productos.Count) productos en el catálogo)." -ForegroundColor Green
    Write-Host 'Siguiente paso: .\scripts\verificar.ps1 para generar las evidencias.'
    Start-Process $UrlTienda
} else {
    Write-Host "Los pods están arriba pero $UrlPrueba no responde. Último error: $ultimoError" -ForegroundColor Yellow
    Write-Host "`n--- Puertos publicados por el nodo control-plane ---" -ForegroundColor Yellow
    & docker port retailandino-control-plane
    Write-Host "`n--- Ingress ---" -ForegroundColor Yellow
    & kubectl get ingress -n publica -o wide
    & kubectl get pods -n ingress-nginx -o wide
    Write-Host "`n--- Logs del Ingress NGINX (últimas 15) ---" -ForegroundColor Yellow
    & kubectl logs -n ingress-nginx deploy/ingress-nginx-controller --tail=15
    Write-Host "`n--- Logs del front web (últimas 15) ---" -ForegroundColor Yellow
    & kubectl logs -n publica -l app=web --tail=15 --prefix
}
