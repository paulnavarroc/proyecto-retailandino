<#
.SYNOPSIS
  Prueba controlada de fallo: (A) se borra una réplica y (B) se apaga un nodo worker completo.
  Mide cuánto tarda Kubernetes en recuperarse SOLO y cuántas peticiones de clientes fallaron.

.DESCRIPTION
  Durante toda la prueba una "sonda" hace una compra-consulta cada 0,25 s contra la tienda y anota
  el resultado. Al final calcula la disponibilidad y el corte más largo.
  Nadie toca nada a mano: el script solo provoca la falla y mira.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\scripts\prueba-caida.ps1                 # A y B
  powershell -ExecutionPolicy Bypass -File .\scripts\prueba-caida.ps1 -Fase pod        # solo A
  powershell -ExecutionPolicy Bypass -File .\scripts\prueba-caida.ps1 -Fase nodo -Nodo retailandino-worker
#>
param(
    [ValidateSet('ambas', 'pod', 'nodo')] [string]$Fase = 'ambas',
    [string]$Nodo = ''       # worker a apagar; por defecto el que tiene más pods de la tienda
)
$ErrorActionPreference = 'Continue'
$Raiz = Split-Path -Parent $PSScriptRoot
Set-Location $Raiz
New-Item -ItemType Directory -Force -Path evidencias | Out-Null
$fecha = Get-Date -Format yyyyMMdd_HHmmss
$archivo = "evidencias\caida_$fecha.txt"
$csv = Join-Path $Raiz "evidencias\caida_sonda_$fecha.csv"
Start-Transcript -Path $archivo | Out-Null
function K { & kubectl @args 2>&1 | ForEach-Object { "$_" } | Out-Host }
function Paso([string]$t) { Write-Host "`n==> $t" -ForegroundColor Cyan }
function Seg($desde) { [math]::Round(((Get-Date) - $desde).TotalSeconds, 1) }

# Réplicas listas por app FUERA del nodo indicado, comparadas con las deseadas de su Deployment
function Estado([string]$nodoCaido) {
    $pods = @()
    foreach ($ns in 'privada', 'publica') {
        try { $pods += (& kubectl get pods -n $ns -o json 2>$null | Out-String | ConvertFrom-Json).items } catch { }
    }
    $deps = @()
    foreach ($ns in 'privada', 'publica') {
        try { $deps += (& kubectl get deployments -n $ns -o json 2>$null | Out-String | ConvertFrom-Json).items } catch { }
    }
    $resultado = @()
    foreach ($d in $deps) {
        $app = $d.metadata.labels.app
        $listos = @($pods | Where-Object {
            $_.metadata.labels.app -eq $app -and $_.spec.nodeName -ne $nodoCaido -and -not $_.metadata.deletionTimestamp -and
            ($_.status.conditions | Where-Object { $_.type -eq 'Ready' -and $_.status -eq 'True' })
        }).Count
        $resultado += [pscustomobject]@{ App = $app; Listos = $listos; Deseados = [int]$d.spec.replicas }
    }
    return $resultado
}

# ---------------------------------------------------------------------------
Paso 'Iniciando la sonda de clientes (1 petición cada 0,25 s)'
'hora_ms,fase,ok,codigo,latencia_ms' | Set-Content -Path $csv -Encoding UTF8
$faseArchivo = Join-Path $env:TEMP "retailandino-fase-$fecha.txt"
'base' | Set-Content $faseArchivo
$sonda = Start-Job -ArgumentList $csv, $faseArchivo -ScriptBlock {
    param($csv, $faseArchivo)
    $productos = 1..20 | ForEach-Object { 'P{0:D3}' -f $_ }
    while ($true) {
        $fase = Get-Content $faseArchivo -ErrorAction SilentlyContinue
        if ($fase -eq 'fin') { break }
        $t0 = Get-Date
        $ok = 1; $codigo = 200
        try {
            # Consulta el catálogo y agrega al carrito: pasa por web, catalogo, carrito, Redis y PostgreSQL
            Invoke-WebRequest 'http://127.0.0.1:8088/api/catalogo/productos' -UseBasicParsing -TimeoutSec 3 -ErrorAction Stop | Out-Null
            $cuerpo = '{"producto_id":"' + ($productos | Get-Random) + '","cantidad":1}'
            Invoke-WebRequest "http://127.0.0.1:8088/api/carrito/carrito/sonda$(Get-Random -Maximum 20)/items" -Method Post -ContentType 'application/json' -Body $cuerpo -UseBasicParsing -TimeoutSec 3 -ErrorAction Stop | Out-Null
        } catch {
            $ok = 0
            $codigo = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }
        }
        $lat = [int]((Get-Date) - $t0).TotalMilliseconds
        $ms = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
        "$ms,$fase,$ok,$codigo,$lat" | Add-Content -Path $csv -Encoding UTF8
        Start-Sleep -Milliseconds 250
    }
}
Start-Sleep -Seconds 5
K get pods -n privada -o wide
K get pods -n publica -o wide

$resumen = @()

# ---------------------------------------------------------------------------
if ($Fase -in 'ambas', 'pod') {
    Paso 'FASE A: se borra una réplica de carrito'
    'pod' | Set-Content $faseArchivo
    $victima = (& kubectl get pods -n privada -l app=carrito -o 'jsonpath={.items[0].metadata.name}')
    $t0 = Get-Date
    Write-Host "  [$(Get-Date -Format HH:mm:ss)] kubectl delete pod $victima"
    & kubectl delete pod $victima -n privada --wait=false 2>&1 | Out-Host
    while ($true) {
        Start-Sleep -Seconds 1
        $carrito = Estado '' | Where-Object { $_.App -eq 'carrito' }
        $existe = (& kubectl get pod $victima -n privada --ignore-not-found -o name 2>$null)
        if (-not $existe -and $carrito.Listos -ge $carrito.Deseados) { break }
        if ((Seg $t0) -gt 120) { Write-Host '  No se recuperó en 120 s' -ForegroundColor Red; break }
    }
    $tA = Seg $t0
    Write-Host "  Réplica de carrito reemplazada y lista en $tA s" -ForegroundColor Green
    K get pods -n privada -l app=carrito -o wide
    $resumen += "FASE A (borrar réplica de carrito): recuperada sola en $tA s"
    Start-Sleep -Seconds 10
}

# ---------------------------------------------------------------------------
if ($Fase -in 'ambas', 'nodo') {
    if (-not $Nodo) {
        $pods = (& kubectl get pods -n privada -l capa=api -o json 2>$null | Out-String | ConvertFrom-Json).items
        $Nodo = $pods | Group-Object { $_.spec.nodeName } | Where-Object { $_.Name -notlike '*control-plane' } |
                Sort-Object Count -Descending | Select-Object -First 1 -ExpandProperty Name
    }
    if ($Nodo -like '*control-plane') { Write-Host 'No se apaga el control-plane: ahí viven los datos y el monitoreo.' -ForegroundColor Red; $Nodo = '' }

    if ($Nodo) {
        Paso "FASE B: se apaga el nodo $Nodo (docker stop = se desenchufa el servidor)"
        Write-Host '  Pods que estaban en ese nodo:'
        K get pods -A -o wide --field-selector "spec.nodeName=$Nodo"
        'nodo' | Set-Content $faseArchivo
        $t0 = Get-Date
        Write-Host "  [$(Get-Date -Format HH:mm:ss)] docker stop $Nodo"
        & docker stop $Nodo | Out-Null
        $tNoListo = $null; $tRecuperado = $null
        while ($true) {
            Start-Sleep -Seconds 3
            $listo = 'Unknown'
            try {
                $n = & kubectl get node $Nodo -o json 2>$null | Out-String | ConvertFrom-Json
                $listo = ($n.status.conditions | Where-Object { $_.type -eq 'Ready' }).status
            } catch { }
            if (-not $tNoListo -and $listo -ne 'True') { $tNoListo = Seg $t0; Write-Host "  [+$tNoListo s] Kubernetes detecta el nodo como caído (Ready=$listo)" -ForegroundColor Yellow }
            $estado = Estado $Nodo
            $faltan = @($estado | Where-Object { $_.Listos -lt $_.Deseados })
            $texto = ($estado | ForEach-Object { '{0} {1}/{2}' -f $_.App, $_.Listos, $_.Deseados }) -join '  '
            Write-Host ("  [+{0,5} s] réplicas sanas fuera de {1}: {2}" -f (Seg $t0), $Nodo, $texto)
            if ($faltan.Count -eq 0) { $tRecuperado = Seg $t0; break }
            if ((Seg $t0) -gt 300) { Write-Host '  No se recuperó en 5 min' -ForegroundColor Red; break }
        }
        if ($tRecuperado) { Write-Host "  [+$tRecuperado s] Todas las réplicas corren de nuevo en los nodos sanos" -ForegroundColor Green }
        K get pods -n privada -o wide
        K get nodes
        $resumen += "FASE B (apagar $Nodo): detectado en $tNoListo s; todas las réplicas recuperadas en $tRecuperado s sin intervención manual"

        Paso "Volviendo a encender $Nodo"
        'reparado' | Set-Content $faseArchivo
        & docker start $Nodo | Out-Null
        $t1 = Get-Date
        & kubectl wait --for=condition=Ready "node/$Nodo" --timeout=180s 2>&1 | Out-Host
        Write-Host "  Nodo de vuelta en $(Seg $t1) s"
        # Kubernetes no mueve pods que ya funcionan; se redistribuyen para dejar el clúster como al inicio
        Write-Host '  Redistribuyendo réplicas entre los 2 workers...'
        & kubectl rollout restart deployment -n privada catalogo carrito pagos 2>&1 | Out-Null
        & kubectl rollout restart deployment -n publica web 2>&1 | Out-Null
        foreach ($d in 'catalogo', 'carrito', 'pagos') { & kubectl rollout status deployment/$d -n privada --timeout=180s 2>&1 | Out-Null }
        & kubectl rollout status deployment/web -n publica --timeout=180s 2>&1 | Out-Null
        K get pods -n privada -o wide
    }
}

# ---------------------------------------------------------------------------
'fin' | Set-Content $faseArchivo
Start-Sleep -Seconds 2
Stop-Job $sonda -ErrorAction SilentlyContinue; Remove-Job $sonda -Force
Remove-Item $faseArchivo -ErrorAction SilentlyContinue

Paso 'Lo que vieron los clientes (sonda)'
$datos = Import-Csv $csv
foreach ($f in ($datos | Group-Object fase)) {
    $total = $f.Count
    $fallas = @($f.Group | Where-Object { $_.ok -eq '0' }).Count
    # Corte más largo: tiempo entre la primera y la última falla de una racha seguida
    $maxCorte = 0; $inicioRacha = $null; $previo = $null
    foreach ($r in $f.Group) {
        if ($r.ok -eq '0') { if (-not $inicioRacha) { $inicioRacha = [int64]$r.hora_ms }; $previo = [int64]$r.hora_ms }
        else { if ($inicioRacha) { $maxCorte = [math]::Max($maxCorte, ($previo - $inicioRacha) / 1000 + 0.25); $inicioRacha = $null } }
    }
    if ($inicioRacha) { $maxCorte = [math]::Max($maxCorte, ($previo - $inicioRacha) / 1000 + 0.25) }
    $disp = if ($total) { [math]::Round(100 * ($total - $fallas) / $total, 2) } else { 0 }
    $linea = ('  {0,-9} {1,5} peticiones, {2,4} fallidas  ->  disponibilidad {3,6} %   corte más largo {4,5:N1} s' -f $f.Name, $total, $fallas, $disp, $maxCorte)
    Write-Host $linea
    $resumen += "Sonda fase '$($f.Name)': $total peticiones, $fallas fallidas, disponibilidad $disp %, corte más largo $([math]::Round($maxCorte,1)) s"
}

Paso 'RESUMEN PARA LA BITÁCORA'
$resumen | ForEach-Object { Write-Host "  - $_" }
Write-Host "`nEvidencias: $archivo y $csv" -ForegroundColor Green
Write-Host 'Captura también Grafana (paneles de disponibilidad, réplicas y pods por nodo) y Prometheus > Alerts.'
Stop-Transcript | Out-Null
