# Módulo 3 · Procesamiento Distribuido (Big Data)

> Forma recomendada: desde la **raíz del proyecto** ejecuta `.\scripts\spark.ps1` (ver el README principal, paso 8). Este documento explica qué hay dentro de la carpeta y cómo correrlo a mano.

Clúster Apache Spark (1 Master + 2 Workers) en Docker Compose que procesa el lote anual de ventas de las 40 tiendas y la tienda online de RetailAndino. Reemplaza la "conciliación nocturna" que hoy tarda horas en el data center de Lima.

## Estructura

```
proyecto-retailandino/
├── scripts/spark.ps1           Todo el flujo en Windows en un solo comando
├── evidencias/spark_job_*.txt  Salida de spark-submit (se crea al ejecutar)
└── spark/
    ├── docker-compose.yml      Clúster: spark-master, spark-worker-1, spark-worker-2, spark-history
    ├── datos/
    │   └── generar_dataset.py  Genera tiendas.csv, productos.csv y ventas.csv (semilla fija)
    ├── jobs/
    │   └── procesar_ventas.py  Script PySpark del job
    ├── salida/                 Resultados del job (se crea al ejecutar)
    └── eventos/                Event logs para el History Server (se crea al ejecutar)
```

## Requisitos

- Docker Desktop encendido, con al menos 6 GB de RAM asignados (Settings > Resources).
- Puertos libres: 8080, 7077, 4040 y 18080. Las UIs de los workers no se publican, porque en Windows algunos puertos (como el 8082) están reservados por Hyper-V. Para ver los rangos reservados: `netsh int ipv4 show excludedportrange protocol=tcp`.
- La imagen usada es `apache/spark:3.5.3` (incluye Python 3).

## Ejecución rápida (Windows)

Desde la carpeta raíz `proyecto-retailandino` en PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\spark.ps1
```

El script levanta el clúster, espera a que los 2 workers se registren, genera el dataset (si no existe), ejecuta el job con `spark-submit` y guarda toda la salida en `evidencias\spark_job_<fecha>.txt`. Al terminar, la Spark UI se queda abierta 5 minutos en http://localhost:4040 para las capturas. Opciones: `-Pausa 0` (no esperar), `-Filas 1000000` con `-Regenerar` (otro tamaño de dataset), `-Apagar` (apaga el clúster).

## Ejecución paso a paso (comandos para la bitácora)

Desde la carpeta `spark` (`cd spark`):

```powershell
# 1. Levantar el clúster y verificar los contenedores
docker compose up -d
docker compose ps

# 2. Generar el dataset de prueba (~500 mil transacciones, ~46 MB)
docker exec spark-master python3 /opt/spark-data/generar_dataset.py --filas 500000 --salida /opt/spark-data

# 3. Ejecutar el job en el clúster
docker exec spark-master /opt/spark/bin/spark-submit `
  --master spark://spark-master:7077 --deploy-mode client `
  --executor-memory 768m --total-executor-cores 4 `
  --conf spark.eventLog.enabled=true --conf spark.eventLog.dir=/opt/spark-events `
  /opt/spark-jobs/procesar_ventas.py --entrada /opt/spark-data --salida /opt/spark-salida --pausa 300

# 4. Apagar el clúster
docker compose down
```

## Qué hace el job

| Resultado (`salida/`) | Qué responde para RetailAndino |
|---|---|
| `ventas_por_tienda_dia` | Conciliación diaria: transacciones, unidades y soles por tienda y por día |
| `ranking_tiendas` | Ranking anual de tiendas, con ticket promedio |
| `top_productos` | Top 10 de productos más vendidos y top 3 por categoría |
| `ventas_por_campania` | Cuántas veces más se vende en Cyber Wow, Black Friday y Navidad frente a un día normal |
| `pagos_sospechosos` | Pagos con monto atípico, ráfagas de rechazos con la misma tarjeta y "viaje imposible" (misma tarjeta en dos ciudades en menos de 30 min) |

Operaciones de Spark que se ven en el DAG: lectura de CSV con esquema, `cache()`, `join` con tablas de tiendas y productos (BroadcastHashJoin), `groupBy` con shuffle (Exchange), funciones de ventana (`dense_rank`, `lag`, rango de 10 minutos) y `union`.

Resultados de una prueba con 501 586 transacciones: Black Friday vende 3,6 veces lo de un día normal y los Cyber Wow entre 2,7 y 3,1 veces. El job detectó los 206 montos atípicos, las 211 ráfagas de rechazos y los 179 viajes imposibles que el generador inyectó (más 3 coincidencias naturales). En `local[4]` tardó unos 21 s.

## Evidencias para la bitácora

- `docker compose ps` con los 4 contenedores en estado *running*.
- http://localhost:8080 con **2 Workers ALIVE** y la aplicación en *Running Applications*.
- Comando `spark-submit` y su salida (archivo `evidencias\spark_job_*.txt`).
- Spark UI (http://localhost:4040), pestaña **Jobs**: los jobs con su descripción ("02 Ventas por tienda y día", etc.).
- Pestaña **Stages** > un stage > **DAG Visualization** (auditoría del DAG).
- Pestaña **SQL / DataFrame** > una consulta: plan físico con Exchange y BroadcastHashJoin.
- Pestaña **Executors**: 2 executors, uno en cada worker.
- Plan físico en texto (`explain`), al final de la salida del job.
- Carpeta `spark\salida\` con los 5 resultados.
- (Opcional) History Server en http://localhost:18080 si la UI de :4040 ya se cerró.

## Prueba opcional de rendimiento (1 vs. 2 workers)

Sirve para medir cuánto mejora el tiempo al agregar un worker:

```powershell
cd spark
docker compose stop spark-worker-2      # dejar solo 1 worker
cd ..; .\scripts\spark.ps1 -Pausa 0      # anotar "Tiempo total del job"
cd spark; docker compose start spark-worker-2; cd ..
.\scripts\spark.ps1 -Pausa 0             # con 2 workers, comparar
```
