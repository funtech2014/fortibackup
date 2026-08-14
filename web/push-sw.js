// Push-only service worker, deliberately separate from Flutter's own
// auto-generated caching service worker (flutter_service_worker.js). It's
// registered at a narrow explicit scope (/push-notifications/) by
// lib/services/push_service_web.dart so the two never contend for the same
// scope - this worker has no fetch handler and does not intercept any
// requests, it only reacts to push events.

self.addEventListener('push', (event) => {
  let payload = { title: 'FortiBackup', body: 'New alert.' };
  if (event.data) {
    try {
      payload = event.data.json();
    } catch (_) {
      payload = { title: 'FortiBackup', body: event.data.text() };
    }
  }

  event.waitUntil(
    self.registration.showNotification(payload.title || 'FortiBackup', {
      body: payload.body || '',
      icon: '/icons/Icon-192.png',
      data: { url: payload.url || '/' },
      tag: 'fortibackup-quarantine-alert',
    })
  );
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const targetUrl = (event.notification.data && event.notification.data.url) || '/';

  event.waitUntil(
    self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then((clientList) => {
      for (const client of clientList) {
        if ('focus' in client) return client.focus();
      }
      if (self.clients.openWindow) return self.clients.openWindow(targetUrl);
    })
  );
});
