"""
RetailAndino S.A.C. - Job PySpark de procesamiento distribuido (Modulo 3: Big Data)

Procesa el lote anual de ventas de las 40 tiendas + la tienda online y genera:
  1. ventas_por_tienda_dia : conciliacion diaria por tienda (reemplaza la
                             conciliacion nocturna que hoy tarda horas)
  2. ranking_tiendas       : ventas totales por tienda, ciudad y region
  3. top_productos         : productos mas vendidos (global y por categoria)
  4. ventas_por_campania   : venta promedio por dia en campanias vs. dias normales
  5. pagos_sospechosos     : montos atipicos, rafagas de rechazos y "viaje imposible"

Ejecucion en el cluster (desde el contenedor spark-master):
  /opt/spark/bin/spark-submit --master spark://spark-master:7077 \
      /opt/spark-jobs/procesar_ventas.py \
      --entrada /opt/spark-data --salida /opt/spark-salida
"""

import argparse
import time

from pyspark.sql import SparkSession, Window
from pyspark.sql import functions as F
from pyspark.sql.types import (DoubleType, IntegerType, StringType, StructField,
                               StructType)

ESQUEMA_VENTAS = StructType([
    StructField("id_transaccion", StringType()),
    StructField("fecha_hora", StringType()),
    StructField("id_tienda", StringType()),
    StructField("id_producto", StringType()),
    StructField("cantidad", IntegerType()),
    StructField("precio_unitario", DoubleType()),
    StructField("descuento", DoubleType()),
    StructField("total", DoubleType()),
    StructField("metodo_pago", StringType()),
    StructField("id_tarjeta", StringType()),
    StructField("estado", StringType()),
])

# Mismas fechas que el generador del dataset (anio 2025).
CAMPANIAS = [
    ("Cyber Wow Abril", "2025-04-07", "2025-04-09"),
    ("Cyber Wow Julio", "2025-07-14", "2025-07-16"),
    ("Fiestas Patrias", "2025-07-25", "2025-07-29"),
    ("Cyber Wow Noviembre", "2025-11-03", "2025-11-05"),
    ("Black Friday", "2025-11-28", "2025-11-30"),
    ("Navidad", "2025-12-15", "2025-12-24"),
]


# Los rankings se calculan por anio (partitionBy("anio")): asi la ventana tiene una
# particion definida y se evita el WARN "No Partition Defined for Window operation".
RANKING_ANUAL = "anio"


def titulo(texto):
    print("\n" + "=" * 70 + "\n" + texto + "\n" + "=" * 70)


def guardar(df, salida, nombre, formato):
    """Escribe cada resultado en un solo archivo para que sea facil de revisar."""
    ruta = "%s/%s" % (salida, nombre)
    escritor = df.coalesce(1).write.mode("overwrite")
    if formato == "csv":
        escritor.option("header", True).csv(ruta)
    else:
        escritor.parquet(ruta)
    print("  -> guardado en %s" % ruta)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--entrada", default="/opt/spark-data")
    parser.add_argument("--salida", default="/opt/spark-salida")
    parser.add_argument("--formato", choices=["csv", "parquet"], default="csv")
    parser.add_argument("--pausa", type=int, default=0,
                        help="segundos de espera al final para capturar la Spark UI en :4040")
    args = parser.parse_args()

    inicio = time.time()
    spark = (SparkSession.builder
             .appName("RetailAndino-ProcesamientoVentas")
             .config("spark.sql.shuffle.partitions", "8")
             .getOrCreate())
    spark.sparkContext.setLogLevel("WARN")
    sc = spark.sparkContext
    print("Spark %s | master=%s | app_id=%s" % (spark.version, sc.master, sc.applicationId))

    # ------------------------------------------------------------------
    # Lectura y limpieza
    # ------------------------------------------------------------------
    sc.setJobDescription("01 Lectura del lote de ventas")
    ventas = (spark.read.option("header", True).schema(ESQUEMA_VENTAS)
              .csv("%s/ventas.csv" % args.entrada)
              .withColumn("fecha_hora", F.to_timestamp("fecha_hora", "yyyy-MM-dd HH:mm:ss"))
              .withColumn("fecha", F.to_date("fecha_hora"))
              .withColumn("id_tarjeta", F.when(F.col("id_tarjeta") == "", None).otherwise(F.col("id_tarjeta"))))
    tiendas = spark.read.option("header", True).option("inferSchema", True).csv("%s/tiendas.csv" % args.entrada)
    productos = spark.read.option("header", True).option("inferSchema", True).csv("%s/productos.csv" % args.entrada)

    ventas = ventas.dropna(subset=["id_transaccion", "fecha_hora", "id_tienda", "id_producto", "total"])
    ventas.cache()
    total_filas = ventas.count()
    print("Transacciones leidas: %d | particiones: %d" % (total_filas, ventas.rdd.getNumPartitions()))

    aprobadas = ventas.filter(F.col("estado") == "APROBADO")
    enriquecidas = (aprobadas
                    .join(tiendas, "id_tienda", "left")
                    .join(productos, "id_producto", "left"))

    # ------------------------------------------------------------------
    # 1. Conciliacion diaria por tienda
    # ------------------------------------------------------------------
    titulo("1. Ventas por tienda y por dia (conciliacion)")
    sc.setJobDescription("02 Ventas por tienda y dia")
    por_tienda_dia = (enriquecidas
                      .groupBy("fecha", "id_tienda", "nombre_tienda", "ciudad", "canal")
                      .agg(F.count("*").alias("transacciones"),
                           F.sum("cantidad").alias("unidades"),
                           F.round(F.sum("total"), 2).alias("venta_soles"))
                      .orderBy("fecha", "id_tienda"))
    por_tienda_dia.show(10, truncate=False)
    guardar(por_tienda_dia, args.salida, "ventas_por_tienda_dia", args.formato)

    # ------------------------------------------------------------------
    # 2. Ranking de tiendas
    # ------------------------------------------------------------------
    titulo("2. Ranking de tiendas por venta anual")
    sc.setJobDescription("03 Ranking de tiendas")
    ranking = (enriquecidas
               .groupBy(F.year("fecha").alias("anio"), "id_tienda", "nombre_tienda", "ciudad", "region", "canal")
               .agg(F.count("*").alias("transacciones"),
                    F.round(F.sum("total"), 2).alias("venta_soles"),
                    F.round(F.avg("total"), 2).alias("ticket_promedio"))
               .withColumn("puesto", F.dense_rank().over(Window.partitionBy(RANKING_ANUAL).orderBy(F.desc("venta_soles"))))
               .orderBy("anio", "puesto"))
    ranking.show(10, truncate=False)
    guardar(ranking, args.salida, "ranking_tiendas", args.formato)

    # ------------------------------------------------------------------
    # 3. Productos mas vendidos
    # ------------------------------------------------------------------
    titulo("3. Top 10 productos mas vendidos (unidades)")
    sc.setJobDescription("04 Top productos")
    por_producto = (enriquecidas
                    .groupBy(F.year("fecha").alias("anio"), "id_producto", "nombre_producto", "categoria")
                    .agg(F.sum("cantidad").alias("unidades"),
                         F.round(F.sum("total"), 2).alias("venta_soles")))
    ventana_cat = Window.partitionBy("anio", "categoria").orderBy(F.desc("unidades"))
    top_productos = (por_producto
                     .withColumn("puesto_global", F.dense_rank().over(Window.partitionBy(RANKING_ANUAL).orderBy(F.desc("unidades"))))
                     .withColumn("puesto_en_categoria", F.dense_rank().over(ventana_cat))
                     .filter((F.col("puesto_global") <= 10) | (F.col("puesto_en_categoria") <= 3))
                     .orderBy("anio", "puesto_global"))
    top_productos.filter(F.col("puesto_global") <= 10).show(10, truncate=False)
    guardar(top_productos, args.salida, "top_productos", args.formato)

    # ------------------------------------------------------------------
    # 4. Campanias vs. dias normales
    # ------------------------------------------------------------------
    titulo("4. Venta promedio por dia: campanias vs. dias normales")
    sc.setJobDescription("05 Ventas por campania")
    campania = F.lit("Dia normal")
    for nombre, desde, hasta in reversed(CAMPANIAS):
        campania = F.when(F.col("fecha").between(F.lit(desde).cast("date"), F.lit(hasta).cast("date")),
                          F.lit(nombre)).otherwise(campania)
    por_campania = (aprobadas
                    .withColumn("campania", campania)
                    .groupBy("campania")
                    .agg(F.countDistinct("fecha").alias("dias"),
                         F.count("*").alias("transacciones"),
                         F.round(F.sum("total"), 2).alias("venta_soles"))
                    .withColumn("transacciones_por_dia", F.round(F.col("transacciones") / F.col("dias"), 0))
                    .withColumn("venta_por_dia", F.round(F.col("venta_soles") / F.col("dias"), 2)))
    normal = por_campania.filter(F.col("campania") == "Dia normal").select(
        F.col("transacciones_por_dia").alias("_base")).first()["_base"]
    por_campania = (por_campania
                    .withColumn("veces_un_dia_normal", F.round(F.col("transacciones_por_dia") / F.lit(normal), 2))
                    .orderBy(F.desc("veces_un_dia_normal")))
    por_campania.show(truncate=False)
    guardar(por_campania, args.salida, "ventas_por_campania", args.formato)

    # ------------------------------------------------------------------
    # 5. Pagos sospechosos
    # ------------------------------------------------------------------
    titulo("5. Pagos sospechosos")
    sc.setJobDescription("06 Deteccion de pagos sospechosos")
    con_tarjeta = ventas.filter(F.col("id_tarjeta").isNotNull()).join(tiendas.select("id_tienda", "ciudad"), "id_tienda")
    segundos = F.col("fecha_hora").cast("long")

    # 5a. Monto atipico: total mayor a 3 veces el percentil 99 de su categoria.
    con_categoria = con_tarjeta.join(productos.select("id_producto", "categoria"), "id_producto")
    umbrales = (con_categoria.groupBy("categoria")
                .agg((F.percentile_approx("total", 0.99) * 3).alias("umbral")))
    atipicos = (con_categoria.join(umbrales, "categoria")
                .filter(F.col("total") > F.col("umbral"))
                .select("id_transaccion", "fecha_hora", "id_tienda", "id_tarjeta", "total",
                        F.lit("MONTO_ATIPICO").alias("motivo"),
                        F.concat(F.lit("total > 3 x p99 de "), F.col("categoria"),
                                 F.lit(" (S/ "), F.round("umbral", 0).cast("string"), F.lit(")")).alias("detalle")))

    # 5b. Rafaga de rechazos: 3 o mas rechazos de la misma tarjeta en 10 minutos.
    ventana_10min = Window.partitionBy("id_tarjeta").orderBy(segundos).rangeBetween(-600, 0)
    rafagas = (con_tarjeta
               .withColumn("rechazos_10min",
                           F.sum(F.when(F.col("estado") == "RECHAZADO", 1).otherwise(0)).over(ventana_10min))
               .filter(F.col("rechazos_10min") >= 3)
               .select("id_transaccion", "fecha_hora", "id_tienda", "id_tarjeta", "total",
                       F.lit("RAFAGA_RECHAZOS").alias("motivo"),
                       F.concat(F.col("rechazos_10min").cast("string"), F.lit(" rechazos en 10 min")).alias("detalle")))

    # 5c. Viaje imposible: misma tarjeta en dos ciudades distintas con menos de 30 min de diferencia.
    ventana_tarjeta = Window.partitionBy("id_tarjeta").orderBy(segundos)
    viajes = (con_tarjeta
              .withColumn("ciudad_anterior", F.lag("ciudad").over(ventana_tarjeta))
              .withColumn("seg_anterior", F.lag(segundos).over(ventana_tarjeta))
              .filter(F.col("ciudad_anterior").isNotNull()
                      & (F.col("ciudad") != F.col("ciudad_anterior"))
                      & (segundos - F.col("seg_anterior") < 1800))
              .select("id_transaccion", "fecha_hora", "id_tienda", "id_tarjeta", "total",
                      F.lit("VIAJE_IMPOSIBLE").alias("motivo"),
                      F.concat(F.col("ciudad_anterior"), F.lit(" -> "), F.col("ciudad"),
                               F.lit(" en "), F.round((segundos - F.col("seg_anterior")) / 60, 0).cast("int").cast("string"),
                               F.lit(" min")).alias("detalle")))

    sospechosos = atipicos.unionByName(rafagas).unionByName(viajes).orderBy("fecha_hora")
    sospechosos.cache()
    sospechosos.groupBy("motivo").agg(F.count("*").alias("casos"),
                                      F.countDistinct("id_tarjeta").alias("tarjetas")).show(truncate=False)
    sospechosos.show(10, truncate=False)
    guardar(sospechosos, args.salida, "pagos_sospechosos", args.formato)

    # ------------------------------------------------------------------
    # Plan fisico (evidencia para la bitacora)
    # ------------------------------------------------------------------
    titulo("Plan fisico del calculo de ventas por tienda y dia")
    por_tienda_dia.explain(mode="formatted")

    duracion = time.time() - inicio
    titulo("Resumen")
    print("Transacciones procesadas : %d" % total_filas)
    print("Executors activos        : %d" % max(0, len(sc._jsc.sc().statusTracker().getExecutorInfos()) - 1))
    print("Tiempo total del job     : %.1f s" % duracion)

    if args.pausa > 0:
        print("\nJob terminado. La Spark UI sigue en http://localhost:4040 por %d s para las capturas..." % args.pausa)
        time.sleep(args.pausa)
    spark.stop()


if __name__ == "__main__":
    main()
