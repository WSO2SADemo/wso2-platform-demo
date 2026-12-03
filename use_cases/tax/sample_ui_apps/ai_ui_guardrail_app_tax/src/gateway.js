// Which API gateway this lab's relay/guardrail calls go through (2026-11-30, same as the portals' gateway.js). Same backends and paths on both:
//   platform — WSO2 API Platform Gateway (default; Platform* APIs, jwt-auth policy, listed in the API Portal)
//   classic  — WSO2 API Manager 4.7 classic gateway (Dev Portal applications/subscriptions, throttling, analytics)
// The choice is per browser (localStorage); changing it reloads the page so every base URL is re-read.
const KEY = 'apiGateway';

export const GATEWAYS = {
  platform: { label: 'API Platform Gateway', short: 'Platform', host: 'platform.gw.demo.choreolabs.com:8443' },
  classic: { label: 'API Manager classic gateway', short: 'Classic', host: 'aio.demo.choreolabs.com' },
};

export function getGateway() {
  try {
    return localStorage.getItem(KEY) === 'classic' ? 'classic' : 'platform';
  } catch {
    return 'platform';
  }
}

export function setGateway(gateway) {
  try {
    localStorage.setItem(KEY, gateway === 'classic' ? 'classic' : 'platform');
  } catch {
    // storage blocked: stays on the default
  }
  window.location.reload();
}
