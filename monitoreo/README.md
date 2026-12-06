# Módulo 4A · Monitoreo y Observabilidad

Monitoreo del clúster de RetailAndino con una base de datos de **series temporales (Prometheus)** y **dashboards (Grafana)**. Todo se instala con un comando y se publica por el mismo balanceador que la tienda, sin abrir puertos nuevos.

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\monitoreo.ps1   # instala y verifica (deja evidencia en evidencias\)
powershell -ExecutionPolicy Bypass -File .\scripts\trafico.ps1     # simula clientes para que los gráficos se muevan
```

| Qué | Dónde |
|---|---|
| Grafana (dashboard "RetailAndino · Tienda online") | http://127.0.0.1:8088/grafana/ · para ver no hace falta usuario; para editar: `admin` / `RetailAndino2026` |
| Prometheus (consultas, objetivos y alertas) | http://127.0.0.1:8088/prometheus/ |

## Componentes

| Componente | Namespace | Para qué |
|---|---|---|
| **Prometheus** v3.5 | `monitoreo` | Base de datos de series temporales. Recolecta cada 10 s y guarda 7 días en un volumen persistente |
| **Grafana** 12.1 | `monitoreo` | Dashboard con CPU, RAM, latencia, disponibilidad, réplicas, HPA y reinicios |
| **blackbox-exporter** | `monitoreo` | Sondea por HTTP la tienda y cada servicio: disponibilidad y latencia vistas desde fuera |
| **kube-state-metrics** | `kube-system` | Estado de Kubernetes como métricas: réplicas, HPA, reinicios, nodos listos |
| **metrics-server** | `kube-system` | CPU/RAM en vivo para `kubectl top` y para el **autoescalado (HPA)** del módulo 4B |
| cAdvisor (viene en cada nodo) | — | CPU y RAM real de cada contenedor |
| Métricas propias de cada API | `privada` | `http_requests_total` y `http_request_duration_seconds` en `/metrics` |

**Decisión de diseño:** Prometheus, Grafana, blackbox-exporter, kube-state-metrics y metrics-server corren en el nodo **control-plane**. Así, cuando en la prueba de caída se apaga un worker, el monitoreo sigue vivo y registra la caída y la recuperación.

Se usaron manifiestos propios en lugar del chart kube-prometheus-stack porque no requieren instalar Helm y consumen mucha menos RAM (no traen operator, Alertmanager ni node-exporter), lo que importa al correr todo en una sola laptop.

## Dashboard

1. **Disponibilidad:** % de sondeos exitosos en 5 min por servicio, réplicas disponibles, nodos listos, estado 1/0 de cada servicio en el tiempo y latencia del sondeo.
2. **Tráfico y latencia:** peticiones por segundo, latencia p95 y p50, % de errores 5xx, y peticiones por réplica (muestra el balanceo).
3. **Recursos:** CPU y RAM por pod, en valor absoluto y en % del límite declarado, CPU por nodo, y pods por nodo (muestra cómo se mudan en la caída).
4. **Escalado y resiliencia:** réplicas por Deployment, HPA (réplicas actuales y deseadas) y reinicios de contenedores.

## Alertas (`config/reglas.yml`, se ven en Prometheus > Alerts)

`ServicioNoDisponible`, `ReplicasIncompletas`, `NodoCaido`, `LatenciaAlta` (p95 > 500 ms) y `PodReiniciandose`.

## Archivos

```
monitoreo/
├── kustomization.yaml        Une todo; "kubectl apply -k monitoreo"
├── 00-namespace.yaml
├── plataforma/               metrics-server v0.8.0 y kube-state-metrics v2.16.0 (manifiestos oficiales)
├── 10-prometheus.yaml        RBAC, volumen, Deployment y Service
├── 11-blackbox.yaml
├── 20-grafana.yaml
├── 30-ingress.yaml           /grafana y /prometheus en el balanceador
├── 40-networkpolicies.yaml   Firewall de la zona de monitoreo
├── config/                   prometheus.yml, reglas.yml, blackbox.yml, provisioning de Grafana
└── dashboards/retailandino.json
```

Si se edita el dashboard en Grafana y se quiere guardar en el repositorio: en el dashboard, **Export > Export as JSON**, reemplazar `dashboards/retailandino.json` y volver a ejecutar `scripts\monitoreo.ps1`.

## Evidencias para la bitácora

- `evidencias\monitoreo_<fecha>.txt` (pods de monitoreo, objetivos UP, `kubectl top`)
- Captura de Prometheus > Status > Targets con todos los objetivos UP
- Captura del dashboard completo mientras corre `trafico.ps1`
- Captura de Prometheus > Alerts durante la prueba de caída (alertas en *Firing*)
- Captura del dashboard durante la prueba de caída: disponibilidad, réplicas y pods por nodo
