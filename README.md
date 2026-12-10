# k8s-crud-lab — CRUD con 5 microservicios en Kubernetes (arquitectura modular)

Laboratorio para el clúster `k8s-oaxaca` (kubeadm v1.37.3, containerd 2.4.2, Calico, Argo CD):

| Nodo | IP | Rol |
|---|---|---|
| k8s-master-oaxaca | 192.168.56.10 | Control Plane |
| k8s-worker1-oaxaca | 192.168.56.11 | Worker (aquí vive el volumen de PostgreSQL) |
| k8s-worker2-oaxaca | 192.168.56.12 | Worker |

## Arquitectura

```
 Navegador (tu PC)
     │  http://192.168.56.11:30080   (NodePort del frontend)
     ▼
 ┌──────────────┐  /api/*   ┌──────────────┐
 │  frontend    │──────────▶│ api-gateway  │  ClusterIP :8080
 │ nginx :8080  │           └──────┬───────┘
 └──────────────┘                  │  /users  /products  /orders  /notifications  (DNS interno)
          ┌──────────────┬─────────┴─────┬───────────────────┐
          ▼              ▼               ▼                   ▼
   users-service  products-service  orders-service  notifications-service   ClusterIP :3000 c/u
          │              │               │                   ▲
          │              │               └── valida usuario/producto por HTTP
          └──────────────┴───────────────┴── registran cada operacion ─┘
                                 ▼
                    postgres :5432 (ClusterIP, nunca expuesto)
                                 │
                    PVC postgres-data ──▶ PV local en worker1 (/mnt/data/postgres)
```

| # | Microservicio | Tecnología | Puerto | Responsabilidad |
|---|---|---|---|---|
| 1 | api-gateway | Node.js 24 + Express 5 | 8080 | Punto de entrada REST, enruta a los servicios |
| 2 | users-service | Node.js 24 + Express 5 + pg | 3000 | CRUD de usuarios |
| 3 | products-service | Node.js 24 + Express 5 + pg | 3000 | CRUD de productos |
| 4 | orders-service | Node.js 24 + Express 5 + pg | 3000 | CRUD de pedidos |
| 5 | notifications-service | Node.js 24 + Express 5 + pg | 3000 | Registra las notificaciones de cada operación CRUD |
| — | frontend | nginx (no root) + `index.html` | 8080 | Dashboard y módulos CRUD; reenvía `/api/` al gateway |
| — | postgres | PostgreSQL 18 | 5432 | Base de datos `crud_db` |

## Estructura

Cada componente tiene **su propio código, Dockerfile y manifiestos**. Lo compartido vive en
`infrastructure/`, separado por tipo: los **Secrets** nunca se mezclan con los **ConfigMaps**.

```
k8s-crud-lab/
├── frontend/
│   ├── src/index.html            interfaz (dashboard + módulos CRUD)
│   ├── nginx/nginx.conf          sirve la página y reenvía /api/ al gateway
│   ├── kubernetes/               deployment.yaml, service.yaml (NodePort 30080), kustomization.yaml
│   └── Dockerfile
├── microservices/
│   ├── api-gateway/              src/, kubernetes/, Dockerfile
│   ├── users-service/            src/, kubernetes/, Dockerfile
│   ├── products-service/         src/, kubernetes/, Dockerfile
│   ├── orders-service/           src/, kubernetes/, Dockerfile
│   └── notifications-service/    src/, kubernetes/, Dockerfile
│       └── kubernetes/           deployment.yaml, service.yaml, configmap.yaml, hpa.yaml, kustomization.yaml
├── infrastructure/
│   ├── namespace/                namespace.yaml (Pod Security restricted)
│   ├── storage/                  storage-class.yaml, persistent-volume.yaml, persistent-volume-claim.yaml
│   ├── database/                 deployment.yaml, service.yaml, configmap.yaml, init.sql, app-user.sh, migrations/
│   ├── secrets/                  postgres-secret.example.yaml (el real NO se sube a Git)
│   ├── configmaps/               global-configmap.yaml (solo lo compartido: entorno y datos de la BD)
│   ├── metrics-server/           v0.9.1 oficial + parche del laboratorio (necesario para los HPA)
│   ├── ingress/                  ingress.yaml (opcional; el laboratorio usa NodePort)
│   └── kustomization.yaml        kubectl apply -k infrastructure
├── argocd/                       root-app.yaml + apps/ (una Application por componente)
├── scripts/                      deploy, status, delete, build-images, load-images, test-api, generate-*
├── docker-compose.yaml           todo el sistema en la PC para desarrollo
└── README.md
```

## Fases (arquitectura modular)

| Fase | Contenido | Estado |
|---|---|---|
| 1 | Estructura de carpetas modular | ✅ |
| 2 | Cinco microservicios independientes (nuevo: notifications-service) | ✅ |
| 3 | PostgreSQL y almacenamiento persistente (tabla notifications) | ✅ |
| 4 | ConfigMaps (global y por servicio) y Secrets separados | ✅ |
| 5 | Deployments, Services y HPA individuales (+ metrics-server) | ✅ |
| 6 | Frontend: dashboard, menú lateral, módulo de notificaciones | ✅ |
| 7 | Scripts de despliegue (deploy/status/delete por componente) + docker compose | ✅ |
| 8 | Desplegar y probar el CRUD (Argo CD por componente, 30/30 pruebas) | ✅ |
| 9 | Persistencia, escalamiento y recuperación ante fallos (ver resultados abajo) | ✅ |

## Argo CD: una aplicación por componente

`argocd/root-app.yaml` es una Application raíz (patrón *app of apps*) que crea una Application por
componente desde `argocd/apps/`. En la interfaz de Argo CD (https://192.168.56.10:30443) cada una es su
propia tarjeta, con su estado de sincronización y salud:

| Application | Carpeta | Ola |
|---|---|---|
| crud-metrics-server | infrastructure/metrics-server | -1 |
| crud-infrastructure | infrastructure | 0 |
| crud-notifications | microservices/notifications-service/kubernetes | 1 |
| crud-users / crud-products | microservices/{users,products}-service/kubernetes | 2 |
| crud-orders | microservices/orders-service/kubernetes | 3 |
| crud-gateway | microservices/api-gateway/kubernetes | 4 |
| crud-frontend | frontend/kubernetes | 5 |

Todas con sincronización automática, `prune` y `selfHeal`: el flujo normal es **cambiar Git y hacer push**.
El namespace, el PV y el PVC llevan `Prune=false,Delete=false`: Argo CD nunca los borra.
El Secret `postgres-credentials` no está en Git y se aplica a mano.

## Pruebas de resiliencia (Fase 9, 5 dic 2026)

| Prueba | Resultado |
|---|---|
| Borrar el Pod de PostgreSQL | Nuevo Pod en worker1 (lo exige el PV local) en ~7 s; ~6 s de respuestas 503 "base de datos no disponible"; **el registro testigo sobrevivió** |
| Carga: 40 clientes durante 200 s | HPA escaló gateway 1→3, notifications 1→3, users/products/orders 1→2 (de uno en uno); al terminar, regresó a 1 en ~3 min |
| Borrar el Pod de users-service (1 réplica) | ~10 s de 502 hasta que el Pod nuevo estuvo listo |
| Borrar un Pod del frontend (2 réplicas) | **0 errores**: la otra réplica siguió atendiendo |
| Borrar todos los Pods de la app a la vez | Recuperación completa en ~55 s, sin intervención |
| Cambiar a mano un ConfigMap (DB_POOL_MAX 5→50) | Argo CD lo regresó a 5 en **2 s** |
| Borrar a mano el Service de notifications | Argo CD lo recreó en **3 s** |
| notifications-service apagado | El CRUD siguió respondiendo (30–80 ms); los avisos se pierden (best effort) con un `warn` en el log; `/api/health` = degraded |
| La PC se suspendió 14 h con las VMs pausadas | Al despertar, el clúster siguió sano; se sincronizó la hora (`systemd-timesyncd`) |

**Lecciones:**
- Con `minReplicas: 1`, borrar el único Pod de un servicio deja ~10 s sin servicio. Para alta disponibilidad,
  `minReplicas: 2` (como el frontend, que no tuvo cortes).
- PostgreSQL es un punto único de falla (1 réplica, PV local en worker1): si worker1 cae, la base no puede
  moverse a otro nodo. En producción: almacenamiento en red o replicación (por ejemplo, un operador de PostgreSQL).
- Escalar un Deployment a 0 desactiva su HPA y Argo CD no administra réplicas: se recupera con `kubectl scale --replicas=1`.

## Panel web de Kubernetes (Headlamp, solo lectura)

El Kubernetes Dashboard clásico fue retirado y archivado en enero de 2026; su sucesor es
[Headlamp](https://github.com/kubernetes-sigs/headlamp) (kubernetes-sigs). Se instala en su
propio namespace `headlamp` (manifiestos en `platform/headlamp/`, Application `platform-headlamp`).

- **Acceso:** http://192.168.56.11:30090 (también `.10` o `.12`).
- **Entrar:** genera un token y pégalo en *Use A Token*:
  ```bash
  scripts/headlamp-token.sh        # 8 h por defecto; ej. scripts/headlamp-token.sh 24h (mínimo 10m)
  ```
  El token caduca solo y no se guarda en ningún archivo.
- **Usuario `visor` (ServiceAccount):** ClusterRole `view` + `headlamp-visor-cluster`.
  Puede ver Pods, Deployments, Services, ConfigMaps, HPA, eventos, logs, nodos, volúmenes y
  métricas de todos los namespaces. **No** puede ver Secrets ni crear, editar, escalar, borrar
  o entrar a contenedores (verificado con `kubectl auth can-i` y peticiones reales: 403).
- La cuenta del propio Pod (`headlamp`) no tiene permisos: Headlamp reenvía cada petición
  con el token de quien inicia sesión; sin token responde 403.

## Uso

### En el clúster (desde la PC, por SSH al master)
```bash
bash scripts/generate-secret.sh            # una sola vez: contraseñas aleatorias (archivo fuera de Git)
bash scripts/build-images.sh 2.0.0         # construye las 6 imágenes
bash scripts/load-images.sh 2.0.0          # las importa en containerd de los workers
bash scripts/deploy.sh infrastructure      # namespace, Secret, PostgreSQL, migraciones, metrics-server
bash scripts/deploy.sh notifications       # y luego users, products, orders, gateway, frontend
bash scripts/deploy.sh all                 # o todo en orden
bash scripts/status.sh [componente]        # estado, HPA, consumo y salud
bash scripts/test-api.sh                   # 30 pruebas de punta a punta por http://192.168.56.11:30080
bash scripts/delete.sh <componente>        # pide confirmación; los datos de PostgreSQL se conservan
bash scripts/rebalance.sh                  # tras encender las VMs: reparte los Pods entre worker1 y worker2 sin corte
```
`deploy.sh` valida dependencias antes de aplicar (por ejemplo, `orders` exige `users` y `products` listos y la
imagen cargada en los workers). `DRY_RUN=1` valida contra el clúster sin cambiar nada. Si Argo CD administra el
namespace con selfHeal, los scripts se detienen: el camino normal es `git push` y dejar que Argo sincronice.


**Después de encender el laboratorio:** Kubernetes no re-equilibra solo y todo suele caer en el worker que
queda listo primero. `rebalance.sh` mueve Pods de uno en uno (rollout restart si hay 1 réplica, borra una
réplica si hay 2+) hasta que la diferencia sea de 1 como máximo; PostgreSQL no se mueve (volumen en worker1).
Es compatible con Argo CD porque no cambia nada de Git.
### En la PC con Docker (sin clúster)
```bash
cp .env.example .env                       # y reemplaza cada CAMBIAR
docker compose up -d --build               # http://127.0.0.1:8088
bash scripts/test-api.sh http://127.0.0.1:8088
docker compose down                        # "down -v" también borra la base local
```

## Imágenes Docker

| Imagen | Base | Usuario | Puerto |
|---|---|---|---|
| `lab.local/crud-lab/frontend` | nginxinc/nginx-unprivileged:1.30.6-alpine | 101 | 8080 |
| `lab.local/crud-lab/api-gateway` | node:24.22.1-alpine (2 etapas) | 1000 | 8080 |
| `lab.local/crud-lab/<x>-service` | node:24.22.1-alpine (2 etapas) | 1000 | 3000 |

El prefijo `lab.local/` no existe en Internet: si una imagen faltara en un nodo, Kubernetes no puede
descargar por error una imagen ajena de Docker Hub. Las imágenes no usan la etiqueta `latest`.

Kubernetes usa **containerd**, no Docker: tiene su propio almacén de imágenes y las de Kubernetes
viven en el namespace `k8s.io`. Por eso se importan con `ctr -n k8s.io` y se ven con `crictl`.
En los Deployments se usa `imagePullPolicy: Never` (la imagen debe existir en el nodo).

> Nota del entorno: VirtualBox corre sobre Hyper-V en este equipo y las VMs sufren congelamientos
> ocasionales (`dmesg | grep "soft lockup"`). Si un Pod reinicia sin motivo aparente, revisa eso primero.
