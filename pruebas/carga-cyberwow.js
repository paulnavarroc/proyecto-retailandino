// Prueba de carga "Cyber Wow" de RetailAndino (k6).
// Simula clientes que miran el catálogo, agregan productos al carrito y pagan.
//
//   Normal  -> pico (Cyber Wow) -> se sostiene -> baja -> calma (para ver al HPA reducir réplicas)
//
// Variables de entorno:
//   BASE_URL  URL de la tienda (por defecto la entrada del clúster vista desde la red "kind" de Docker)
//   PICO      usuarios virtuales en el pico (por defecto 80)
//   CORTA=1   versión corta de ~3 min para ensayar
import http from 'k6/http';
import { check, group, sleep } from 'k6';
import { Counter, Trend } from 'k6/metrics';

const BASE = __ENV.BASE_URL || 'http://retailandino-control-plane';
const PICO = parseInt(__ENV.PICO || '80', 10);
const NORMAL = Math.max(5, Math.round(PICO / 8));
const CORTA = __ENV.CORTA === '1';

const pagosAprobados = new Counter('pagos_aprobados');
const pagosRechazados = new Counter('pagos_rechazados');
const tiempoCompra = new Trend('tiempo_compra_completa', true);

export const options = {
  scenarios: {
    cyberwow: {
      executor: 'ramping-vus',
      startVUs: 0,
      stages: CORTA
        ? [
            { duration: '30s', target: NORMAL },
            { duration: '30s', target: PICO },
            { duration: '1m', target: PICO },
            { duration: '30s', target: 0 },
          ]
        : [
            { duration: '1m', target: NORMAL },   // día normal
            { duration: '1m', target: PICO },     // arranca el Cyber Wow
            { duration: '3m', target: PICO },     // pico sostenido: el HPA debe escalar
            { duration: '1m', target: NORMAL },   // termina la campaña
            { duration: '2m', target: NORMAL },   // calma: el HPA debe bajar réplicas
            { duration: '20s', target: 0 },
          ],
      gracefulRampDown: '10s',
    },
  },
  thresholds: {
    // Objetivos de servicio (SLO). Si no se cumplen, k6 lo marca pero la prueba sigue: es un dato para el informe.
    http_req_failed: ['rate<0.02'],
    'http_req_duration{paso:catalogo}': ['p(95)<800'],
    'http_req_duration{paso:pago}': ['p(95)<1500'],
  },
  summaryTrendStats: ['avg', 'min', 'med', 'p(90)', 'p(95)', 'max'],
};

const PRODUCTOS = Array.from({ length: 20 }, (_, i) => `P${String(i + 1).padStart(3, '0')}`);
const JSON_HDR = { headers: { 'Content-Type': 'application/json' } };

export default function () {
  const usuario = `k6-${__VU}-${__ITER % 50}`;
  const inicio = Date.now();

  group('catalogo', () => {
    const r = http.get(`${BASE}/api/catalogo/productos`, { tags: { paso: 'catalogo' } });
    check(r, { 'catálogo 200': (x) => x.status === 200 });
  });
  sleep(Math.random() * 1.5 + 0.5);

  group('carrito', () => {
    const items = 1 + Math.floor(Math.random() * 3);
    for (let i = 0; i < items; i++) {
      const body = JSON.stringify({ producto_id: PRODUCTOS[Math.floor(Math.random() * PRODUCTOS.length)], cantidad: 1 });
      const r = http.post(`${BASE}/api/carrito/carrito/${usuario}/items`, body, { ...JSON_HDR, tags: { paso: 'carrito' } });
      check(r, { 'carrito 200': (x) => x.status === 200 });
    }
  });
  sleep(Math.random() + 0.5);

  // 30 % de los clientes termina comprando
  if (Math.random() < 0.3) {
    group('pago', () => {
      const r = http.post(`${BASE}/api/pagos/pagos`, JSON.stringify({ usuario }), { ...JSON_HDR, tags: { paso: 'pago' } });
      check(r, { 'pago 200': (x) => x.status === 200 });
      if (r.status === 200) {
        const estado = r.json('estado');
        if (estado === 'APROBADO') pagosAprobados.add(1); else pagosRechazados.add(1);
        tiempoCompra.add(Date.now() - inicio);
      }
    });
  }
  sleep(Math.random() * 2 + 1);
}

export function handleSummary(data) {
  const m = data.metrics;
  const v = (nombre, campo) => (m[nombre] && m[nombre].values[campo] !== undefined ? m[nombre].values[campo] : 0);
  const resumen = [
    'RESUMEN PRUEBA DE CARGA CYBER WOW',
    `Peticiones totales        : ${v('http_reqs', 'count')}`,
    `Peticiones por segundo    : ${v('http_reqs', 'rate').toFixed(1)}`,
    `Peticiones fallidas       : ${(v('http_req_failed', 'rate') * 100).toFixed(2)} %`,
    `Latencia p95 (todas)      : ${v('http_req_duration', 'p(95)').toFixed(0)} ms`,
    `Latencia p95 catálogo     : ${v('http_req_duration{paso:catalogo}', 'p(95)').toFixed(0)} ms`,
    `Latencia p95 pago         : ${v('http_req_duration{paso:pago}', 'p(95)').toFixed(0)} ms`,
    `Usuarios virtuales (máx.) : ${v('vus_max', 'max')}`,
    `Pagos aprobados           : ${v('pagos_aprobados', 'count')}`,
    `Pagos rechazados (banco)  : ${v('pagos_rechazados', 'count')}`,
    '',
    'Objetivos (SLO):',
    ...Object.entries(m)
      .filter(([, x]) => x.thresholds)
      .flatMap(([nombre, x]) => Object.entries(x.thresholds).map(([regla, r]) => `  ${r.ok ? 'CUMPLE   ' : 'NO CUMPLE'}  ${nombre} ${regla}`)),
    '',
  ].join('\n');
  const salida = { stdout: resumen };
  if (__ENV.SALIDA) {
    salida[`${__ENV.SALIDA}.json`] = JSON.stringify(data, null, 2);
    salida[`${__ENV.SALIDA}.txt`] = resumen;
  }
  return salida;
}
