<#
.SYNOPSIS
  Genera las evidencias del módulo 2 (y de la segmentación de red del módulo 1) para la bitácora.
  Todo lo que se ve en pantalla queda también en evidencias\verificacion_<fecha>.txt

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\scripts\verificar.ps1
#>
$ErrorActionPreference = 'Continue'
$Raiz = Split-Path -Parent $PSScriptRoot
Set-Location $Raiz
New-Item -ItemType Directory -Force -Path evidencias | Out-Null
$archivo = "evidencias\verificacion_$(Get-Date -Format yyyyMMdd_HHmmss).txt"
Start-Transcript -Path $archivo | Out-Null

$UrlTienda = 'http://127.0.0.1:8088'   # IPv4 directo: kind publica el puerto solo en IPv4
function Titulo([string]$t) { Write-Host "`n==================== $t ====================" -ForegroundColor Cyan }
# Se pasa por Out-Host para que la salida de kubectl quede en la transcripción
# (las comas van entre comillas: sin ellas PowerShell parte la lista en argumentos sueltos)
function K { & kubectl @args 2>&1 | ForEach-Object { "$_" } | Out-Host }

Titulo '1. Nodos del clúster (1 control-plane + 2 workers)'
K get nodes -o wide

Titulo '2. Zonas de red (namespaces publica / privada)'
K get namespaces -l zona --show-labels

Titulo '3. Recursos desplegados'
K get 'deployments,statefulsets,services,ingress,pvc' -n publica
K get 'deployments,statefulsets,services,pvc' -n privada

Titulo '4. Pods y nodo donde corre cada réplica'
K get pods -n publica -o wide
K get pods -n privada -o wide

Titulo '5. Cuotas de CPU, RAM y almacenamiento por zona'
K describe resourcequota -n publica
K describe resourcequota -n privada
K describe limitrange -n privada

Titulo '6. Límites declarados en cada contenedor'
K get pods -n privada -o 'custom-columns=POD:.metadata.name,CPU_REQ:.spec.containers[0].resources.requests.cpu,CPU_LIM:.spec.containers[0].resources.limits.cpu,RAM_REQ:.spec.containers[0].resources.requests.memory,RAM_LIM:.spec.containers[0].resources.limits.memory,DISCO_LIM:.spec.containers[0].resources.limits.ephemeral-storage'

Titulo '7. Políticas de red (firewall entre subredes)'
K get networkpolicy -A

Titulo '8. Balanceo de carga: 10 peticiones al catálogo a través del Ingress'
$conteo = @{}
for ($i = 1; $i -le 10; $i++) {
    try {
        $r = Invoke-WebRequest "$UrlTienda/api/catalogo/productos" -UseBasicParsing -TimeoutSec 5 -ErrorAction Stop
        $pod = [string](@($r.Headers['X-Atendido-Por'])[0])
        $web = [string](@($r.Headers['X-Web-Pod'])[0])
        Write-Host ("  Petición {0,2}: web={1}  catalogo={2}" -f $i, $web, $pod)
        $conteo[$pod] = 1 + [int]$conteo[$pod]
    } catch { Write-Host "  Petición ${i}: ERROR $($_.Exception.Message)" -ForegroundColor Red }
}
Write-Host "  Réplicas distintas que atendieron: $($conteo.Keys.Count)"

Titulo '9. Prueba de segmentación de red'
function Probar([string]$descripcion, [string]$esperado, [string]$namespace, [string[]]$comando, [switch]$DesdeWeb) {
    if ($DesdeWeb) {
        & kubectl exec -n publica deploy/web -- @comando *> $null
    } else {
        $nombre = "prueba-red-$(Get-Random -Maximum 99999)"
        & kubectl run $nombre -n $namespace --rm -i --restart=Never --image=busybox:1.36 --command -- @comando *> $null
    }
    $resultado = if ($LASTEXITCODE -eq 0) { 'PERMITIDO' } else { 'BLOQUEADO' }
    $color = if ($resultado -eq $esperado) { 'Green' } else { 'Red' }
    $marca = if ($resultado -eq $esperado) { 'OK ' } else { 'XX ' }
    Write-Host ("  {0} {1,-62} -> {2} (esperado: {3})" -f $marca, $descripcion, $resultado, $esperado) -ForegroundColor $color
}
$catalogo = 'catalogo.privada.svc.cluster.local'
$postgres = 'postgres.privada.svc.cluster.local'
Probar 'web (publica) -> catalogo (privada) :8000'            'PERMITIDO' 'publica' @('wget', '-q', '-T', '3', '-O', '/dev/null', "http://${catalogo}:8000/") -DesdeWeb
Probar 'web (publica) -> postgres (privada) :5432'            'BLOQUEADO' 'publica' @('nc', '-z', '-w', '3', $postgres, '5432') -DesdeWeb
Probar 'pod ajeno en publica -> catalogo (privada) :8000'     'BLOQUEADO' 'publica' @('wget', '-q', '-T', '3', '-O', '/dev/null', "http://${catalogo}:8000/")
Probar 'pod fuera de las zonas (default) -> postgres :5432'   'BLOQUEADO' 'default' @('nc', '-z', '-w', '3', $postgres, '5432')
Write-Host '  (Si algo sale XX, revisa la sección "Si las NetworkPolicies no bloquean" del README.)'

Titulo '10. Flujo completo de compra (catálogo -> carrito -> pagos -> comprobante S3)'
try {
    $u = "evidencia$(Get-Random -Maximum 9999)"
    $json = @{ producto_id = 'P006'; cantidad = 1 } | ConvertTo-Json
    Invoke-RestMethod "$UrlTienda/api/carrito/carrito/$u/items" -Method Post -ContentType 'application/json' -Body $json -ErrorAction Stop | Out-Null
    $json = @{ producto_id = 'P011'; cantidad = 2 } | ConvertTo-Json
    $carrito = Invoke-RestMethod "$UrlTienda/api/carrito/carrito/$u/items" -Method Post -ContentType 'application/json' -Body $json -ErrorAction Stop
    Write-Host "  Carrito de ${u}: $($carrito.items.Count) productos, total S/ $($carrito.total) (pod $($carrito.pod))"
    $pago = Invoke-RestMethod "$UrlTienda/api/pagos/pagos" -Method Post -ContentType 'application/json' -Body (@{ usuario = $u } | ConvertTo-Json) -ErrorAction Stop
    Write-Host "  Pago $($pago.pago_id): $($pago.estado), S/ $($pago.total), atendido por $($pago.atendido_por)"
    if ($pago.comprobante) { Write-Host "  Comprobante guardado en $($pago.comprobante)" }
} catch { Write-Host "  ERROR en el flujo de compra: $($_.Exception.Message)" -ForegroundColor Red }

Titulo '11. Alta disponibilidad: borrar una réplica de catálogo y ver cómo se recrea'
$victima = (& kubectl get pods -n privada -l app=catalogo -o jsonpath='{.items[0].metadata.name}')
Write-Host "  Borrando $victima ..."
$inicio = Get-Date
K delete pod -n privada $victima --wait=false
$caidas = 0
for ($i = 1; $i -le 10; $i++) {
    try { Invoke-RestMethod "$UrlTienda/api/catalogo/productos" -TimeoutSec 3 -ErrorAction Stop | Out-Null } catch { $caidas++ }
    Start-Sleep -Milliseconds 300
}
Write-Host "  Peticiones fallidas mientras se recreaba el pod: $caidas de 10"
K rollout status deployment/catalogo -n privada --timeout=120s
Write-Host ("  Réplica recreada en {0:N1} s" -f ((Get-Date) - $inicio).TotalSeconds)
K get pods -n privada -l app=catalogo -o wide

Stop-Transcript | Out-Null
Write-Host "`nEvidencias guardadas en $archivo" -ForegroundColor Green
