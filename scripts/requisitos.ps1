<#
.SYNOPSIS
  Revisa que la PC tenga todo lo necesario para correr el proyecto (Docker Desktop, kind, kubectl,
  memoria de Docker y puertos libres). No instala nada: si falta algo, dice el comando exacto.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\scripts\requisitos.ps1
#>
$ErrorActionPreference = 'Continue'
$problemas = 0
function Bien([string]$t)  { Write-Host "  [OK]    $t" -ForegroundColor Green }
function Falta([string]$t, [string]$arreglo) {
    Write-Host "  [FALTA] $t" -ForegroundColor Red
    if ($arreglo) { Write-Host "          Solución: $arreglo" -ForegroundColor Yellow }
    $script:problemas++
}
function Aviso([string]$t) { Write-Host "  [AVISO] $t" -ForegroundColor Yellow }

Write-Host "`nRequisitos del proyecto RetailAndino`n" -ForegroundColor Cyan

# 1. Docker Desktop instalado y encendido
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Falta 'Docker Desktop no está instalado' 'wsl --install   y luego   winget install Docker.DockerDesktop   (reinicia la PC)'
} else {
    docker info *> $null
    if ($LASTEXITCODE -ne 0) {
        Falta 'Docker está instalado pero no está encendido' 'abre Docker Desktop y espera a que diga "Engine running"'
    } else {
        Bien "Docker $(docker version --format '{{.Server.Version}}' 2>$null) encendido"
        $gb = [math]::Round([double](docker info --format '{{.MemTotal}}' 2>$null) / 1GB, 1)
        if ($gb -ge 7.5) { Bien "Docker tiene $gb GB de RAM (alcanza para Kubernetes y Spark a la vez)" }
        elseif ($gb -ge 6) { Aviso "Docker tiene $gb GB de RAM: alcanza para Kubernetes o Spark, pero mejor no ambos a la vez (ideal 8 GB o más)" }
        else { Falta "Docker tiene solo $gb GB de RAM (mínimo 6 GB)" 'Docker Desktop > Settings > Resources (o el archivo .wslconfig con memory=8GB si usa WSL 2)' }
    }
}

# 2. kind (versión 0.24 o superior, para que se apliquen las NetworkPolicies)
if (-not (Get-Command kind -ErrorAction SilentlyContinue)) {
    Falta 'kind no está instalado' 'winget install Kubernetes.kind   (luego cierra y abre PowerShell)'
} else {
    $v = (kind version) -replace '^kind v?([0-9]+\.[0-9]+).*', '$1'
    if ([version]$v -ge [version]'0.24') { Bien "kind $(kind version)" }
    else { Falta "kind $v es muy antiguo (se necesita 0.24 o más)" 'winget upgrade Kubernetes.kind' }
}

# 3. kubectl
if (-not (Get-Command kubectl -ErrorAction SilentlyContinue)) {
    Falta 'kubectl no está instalado' 'winget install Kubernetes.kubectl   (luego cierra y abre PowerShell)'
} else { Bien "kubectl $((kubectl version --client -o json | ConvertFrom-Json).clientVersion.gitVersion)" }

# 4. Puertos libres (solo avisa: si el clúster ya está arriba, es normal que estén ocupados)
$puertos = @(
    @(8088, 'tienda, Grafana y Prometheus'), @(8080, 'Spark Master'), @(7077, 'Spark cluster'),
    @(4040, 'Spark UI'), @(18080, 'Spark History'))
foreach ($par in $puertos) {
    $p = $par[0]; $para = $par[1]
    $uso = Get-NetTCPConnection -LocalPort $p -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $uso) { Bien "Puerto $p libre ($para)"; continue }
    $proc = (Get-Process -Id $uso.OwningProcess -ErrorAction SilentlyContinue).ProcessName
    if ($proc -match '^(wslrelay|com\.docker\.backend|vpnkit|docker-proxy)') {
        Bien "Puerto $p en uso por Docker ($para): normal si ese clúster ya está encendido"
    } else {
        Aviso "Puerto $p en uso por '$proc' ($para). Ciérralo antes de levantar el proyecto."
    }
}

# 5. k6 no hace falta: la prueba de carga lo ejecuta dentro de un contenedor (grafana/k6).
Bien 'k6 no se instala: corre en Docker (imagen grafana/k6)'

if ($problemas -eq 0) { Write-Host "`nTodo listo. Siguiente paso: .\scripts\levantar.ps1`n" -ForegroundColor Green }
else { Write-Host "`nFaltan $problemas cosa(s). Arréglalas y vuelve a ejecutar este script.`n" -ForegroundColor Red; exit 1 }
