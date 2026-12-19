export async function fetchStatus({ refresh = false } = {}) {
  const query = refresh ? '?refresh=1' : '';
  const response = await fetch(`/api/status${query}`, { cache: 'no-store' });
  if (!response.ok) {
    throw new Error(`HTTP ${response.status}`);
  }
  return response.json();
}
