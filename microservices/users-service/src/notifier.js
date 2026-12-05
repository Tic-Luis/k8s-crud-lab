// Cliente de notifications-service. Envia un aviso despues de cada alta, edicion o borrado.
// Es "best effort": si notifications-service esta caido o lento, el CRUD sigue funcionando
// (la operacion ya se guardo en PostgreSQL); solo queda un warning en el log.
const NOTIFICATIONS_URL = process.env.NOTIFICATIONS_SERVICE_URL ?? 'http://notifications-service:3000';
const TIMEOUT_MS = Number(process.env.NOTIFICATIONS_TIMEOUT_MS ?? 2000);

export function createNotifier(source) {
  return function notify({ entity, entityId, action, message, requestId }) {
    // Sin await en quien llama: la respuesta al cliente no espera a la notificacion.
    fetch(`${NOTIFICATIONS_URL}/notifications`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', ...(requestId ? { 'x-request-id': requestId } : {}) },
      body: JSON.stringify({ source, entity, entity_id: entityId, action, message: message.slice(0, 255) }),
      signal: AbortSignal.timeout(TIMEOUT_MS),
    })
      .then((r) => {
        if (!r.ok) throw new Error(`respondio ${r.status}`);
      })
      .catch((err) => {
        console.warn(JSON.stringify({
          level: 'warn', service: source, requestId, msg: 'no se pudo registrar la notificacion',
          entity, entityId, action, error: `${err.name}: ${err.message}`,
        }));
      });
  };
}
