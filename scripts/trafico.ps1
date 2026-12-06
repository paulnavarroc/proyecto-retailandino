<#
.SYNOPSIS
  Genera tráfico de compras en la tienda para que los dashboards de Grafana muestren actividad.
  No es la prueba de carga del Cyber Wow (esa la hace el módulo 4B con k6); solo simula clientes.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\scripts\trafico.ps1                  # 2 minutos, 4 clientes
  powershell -ExecutionPolicy Bypass -File .\scripts\trafico.ps1 -Segundos 300 -Clientes 8
#>
param(
    [int]$Segundos = 120,
    [int]$Clientes = 4
)
$Base = 'http://127.0.0.1:8088'

$cliente = {
    param($Base, $Segundos, $Numero)
    $fin = (Get-Date).AddSeconds($Segundos)
    $productos = 1..20 | ForEach-Object { 'P{0:D3}' -f $_ }
    $ok = 0; $error_ = 0
    while ((Get-Date) -lt $fin) {
        $usuario = "cliente$Numero-$(Get-Random -Maximum 30)"
        try {
            Invoke-RestMethod "$Base/api/catalogo/productos" -TimeoutSec 5 -ErrorAction Stop | Out-Null
            $cuerpo = @{ producto_id = ($productos | Get-Random); cantidad = 1 } | ConvertTo-Json
            Invoke-RestMethod "$Base/api/carrito/carrito/$usuario/items" -Method Post -ContentType 'application/json' -Body $cuerpo -TimeoutSec 5 -ErrorAction Stop | Out-Null
            if ((Get-Random -Maximum 10) -lt 3) {
                Invoke-RestMethod "$Base/api/pagos/pagos" -Method Post -ContentType 'application/json' -Body (@{ usuario = $usuario } | ConvertTo-Json) -TimeoutSec 5 -ErrorAction Stop | Out-Null
            }
            $ok++
        } catch { $error_++ }
    }
    [pscustomobject]@{ Cliente = $Numero; CiclosOk = $ok; Errores = $error_ }
}

Write-Host "Simulando $Clientes clientes durante $Segundos s contra $Base ..." -ForegroundColor Cyan
Write-Host "Míralo en vivo en $Base/grafana/d/retailandino"
$trabajos = 1..$Clientes | ForEach-Object { Start-Job -ScriptBlock $cliente -ArgumentList $Base, $Segundos, $_ }
$trabajos | Wait-Job | Out-Null
$resultados = $trabajos | Receive-Job
$trabajos | Remove-Job
$resultados | Select-Object Cliente, CiclosOk, Errores | Format-Table -AutoSize | Out-Host
$total = ($resultados | Measure-Object CiclosOk -Sum).Sum
$errores = ($resultados | Measure-Object Errores -Sum).Sum
Write-Host "Total: $total ciclos de compra correctos, $errores con error." -ForegroundColor Green
