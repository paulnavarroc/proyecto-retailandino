<#
.SYNOPSIS
  Módulo 3 (Big Data): levanta el clúster Spark (1 Master + 2 Workers + History Server) con
  Docker Compose, genera el dataset de ventas y ejecuta el job PySpark con spark-submit.
  La salida completa queda en evidencias\spark_job_<fecha>.txt y los resultados en spark\salida\.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\scripts\spark.ps1                 # todo el flujo
  powershell -ExecutionPolicy Bypass -File .\scripts\spark.ps1 -Pausa 0        # sin esperar al final
  powershell -ExecutionPolicy Bypass -File .\scripts\spark.ps1 -Regenerar      # vuelve a crear el dataset
  powershell -ExecutionPolicy Bypass -File .\scripts\spark.ps1 -Apagar         # apaga el clúster Spark
#>
param(
    [int]$Filas = 500000,   # tamaño del dataset (transacciones)
    [int]$Pausa = 300,      # segundos que la Spark UI (:4040) queda abierta al final, para las capturas
    [switch]$Regenerar,     # borra spark\datos\*.csv y los vuelve a generar
    [switch]$Apagar         # solo apaga el clúster Spark (docker compose down) y sale
)

# 'Continue' a propósito: Spark y docker escriben sus logs en stderr.
$ErrorActionPreference = 'Continue'
$Raiz = Split-Path -Parent $PSScriptRoot
$Spark = Join-Path $Raiz 'spark'
Set-Location $Spark

function Paso([string]$Texto) { Write-Host "`n==> $Texto" -ForegroundColor Cyan }

if ($Apagar) {
    docker compose down
    Write-Host 'Clúster Spark apagado. Los resultados siguen en spark\salida\.' -ForegroundColor Green
    exit 0
}

# ---------------------------------------------------------------------------
Paso '1/5 Verificando Docker'
docker info *> $null
if ($LASTEXITCODE -ne 0) {
    Write-Host 'Docker no responde. Abre Docker Desktop, espera a que diga "Engine running" y vuelve a ejecutar.' -ForegroundColor Red
    exit 1
}
# Contenedores Spark creados desde otra carpeta: se eliminan para evitar conflictos de nombre y de puertos. Sus datos están en carpetas, no en los contenedores.
# (Se lee {{.Labels}} sin comillas: PowerShell 5.1 borra las comillas internas al llamar a docker.)
foreach ($c in 'spark-master', 'spark-worker-1', 'spark-worker-2', 'spark-history') {
    $etiquetas = docker ps -a --filter "name=^$c$" --format '{{.Labels}}' 2>$null | Select-Object -First 1
    if ($etiquetas -and $etiquetas -notmatch 'com\.docker\.compose\.project=retailandino-spark(,|$)') {
        $origen = if ($etiquetas -match 'com\.docker\.compose\.project=([^,]+)') { $Matches[1] } else { 'otro origen' }
        Write-Host "  Quitando el contenedor antiguo $c (de $origen)" -ForegroundColor Yellow
        docker rm -f $c | Out-Null
    }
}

# ---------------------------------------------------------------------------
Paso '2/5 Levantando el clúster Spark (1 Master + 2 Workers + History Server)'
New-Item -ItemType Directory -Force -Path salida, eventos | Out-Null
docker compose up -d
if ($LASTEXITCODE -ne 0) {
    Write-Host 'docker compose falló. Lee el error de arriba: si dice "Conflict ... already in use", ejecuta' -ForegroundColor Red
    Write-Host '  docker rm -f spark-master spark-worker-1 spark-worker-2 spark-history' -ForegroundColor Yellow
    Write-Host 'y vuelve a intentar. Si dice "port is already allocated", libera los puertos 8080, 7077, 4040 y 18080.' -ForegroundColor Red
    exit 1
}
# Espera a que los 2 workers se registren en el Master (máximo 90 s)
$workers = 0
for ($i = 0; $i -lt 30 -and $workers -lt 2; $i++) {
    Start-Sleep -Seconds 3
    $workers = @(docker logs spark-master 2>&1 | Select-String 'Registering worker').Count
}
docker compose ps
if ($workers -ge 2) { Write-Host "  OK: $workers workers registrados (http://localhost:8080)" -ForegroundColor Green }
else { Write-Host "  Atención: solo $workers worker(s) registrados. Revisa: docker compose logs spark-worker-1" -ForegroundColor Yellow }

# ---------------------------------------------------------------------------
Paso "3/5 Dataset de prueba ($Filas transacciones)"
if ($Regenerar) { Remove-Item datos\*.csv -ErrorAction SilentlyContinue }
if (-not (Test-Path 'datos\ventas.csv')) {
    docker exec spark-master python3 /opt/spark-data/generar_dataset.py --filas $Filas --salida /opt/spark-data
} else {
    Write-Host '  spark\datos\ventas.csv ya existe y se reutiliza (usa -Regenerar para crearlo de nuevo).'
}

# ---------------------------------------------------------------------------
Paso '4/5 Ejecutando el job con spark-submit'
Write-Host '  Abre http://localhost:8080 (Master) y http://localhost:4040 (Spark UI) para las capturas.' -ForegroundColor Yellow
New-Item -ItemType Directory -Force -Path (Join-Path $Raiz 'evidencias') | Out-Null
$log = Join-Path $Raiz "evidencias\spark_job_$(Get-Date -Format yyyyMMdd_HHmmss).txt"
$comando = @(
    '/opt/spark/bin/spark-submit',
    '--master', 'spark://spark-master:7077',
    '--deploy-mode', 'client',
    '--name', 'RetailAndino-ProcesamientoVentas',
    '--executor-memory', '768m',
    '--total-executor-cores', '4',
    '--conf', 'spark.eventLog.enabled=true',
    '--conf', 'spark.eventLog.dir=/opt/spark-events',
    '/opt/spark-jobs/procesar_ventas.py',
    '--entrada', '/opt/spark-data',
    '--salida', '/opt/spark-salida',
    '--pausa', "$Pausa"
)
$linea = "docker exec spark-master $($comando -join ' ')"
"COMANDO: $linea`n" | Out-File -Encoding utf8 $log
# Vía cmd para que PowerShell no marque como error los logs que Spark escribe en stderr.
# Se escribe línea a línea en UTF-8 (Tee-Object de PowerShell 5.1 guarda en UTF-16).
cmd /c "$linea 2>&1" | ForEach-Object { Write-Host $_; Add-Content -Path $log -Value $_ -Encoding UTF8 }

# ---------------------------------------------------------------------------
Paso '5/5 Listo'
$tiempo = Select-String -Path $log -Pattern 'Tiempo total del job' | Select-Object -Last 1
if ($tiempo) { Write-Host "  $($tiempo.Line.Trim())" -ForegroundColor Green }
Write-Host "  Salida del job : $log"
Write-Host '  Resultados     : spark\salida\ (5 carpetas)'
Write-Host '  DAG histórico  : http://localhost:18080'
Write-Host '  Para apagar    : .\scripts\spark.ps1 -Apagar'
