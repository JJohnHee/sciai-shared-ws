#!/usr/bin/env bun
export {};
// INLINED from fetchRetry.ts. This CLI is deployed to the box as RAW source (baked as
// text by start.ts), so it CANNOT import sibling modules -- they are not shipped to the
// box, and the import crashes bun with "Cannot find module '../fetchRetry'". Keep in sync.
const TRANSIENT_STATUS = new Set([502, 503, 504, 429]);
async function fetchWithRetry(url: string, init?: RequestInit, opts: { retries?: number; baseDelayMs?: number; maxDelayMs?: number; label?: string } = {}): Promise<Response> {
  const retries = opts.retries ?? 7;
  const baseDelayMs = opts.baseDelayMs ?? 1000;
  const maxDelayMs = opts.maxDelayMs ?? 15000;
  const label = opts.label ?? url;
  for (let attempt = 0; ; attempt++) {
    let res: Response | null = null;
    let err: unknown = null;
    try { res = await fetch(url, init); } catch (e) { err = e; }
    const transient = err !== null || (res !== null && TRANSIENT_STATUS.has(res.status));
    if (!transient || attempt >= retries) {
      if (err !== null) throw err;
      return res as Response;
    }
    const delay = Math.min(maxDelayMs, baseDelayMs * 2 ** attempt);
    const why = err !== null ? (err instanceof Error ? err.message : String(err)) : `HTTP ${res!.status}`;
    console.warn(`[FETCH-RETRY] ${label} transient (${why}) -- attempt ${attempt + 1}/${retries + 1}, retrying in ${delay}ms`);
    await new Promise((r) => setTimeout(r, delay));
  }
}
/**
 * Host CLI - Expose a local port from Alfred's machine on a public HTTPS URL.
 *
 * Alfred-only counterpart to the task-agent `deliver host` flow. Reuses the same
 * backend port-domain machinery, but emits an inline chat card
 * instead of a task notification (Alfred is the chat; there's no task to attach to).
 *
 * Usage:
 *   host <port> [--title "..."] [--private|--public] [--localhost]
 *   host hide <port>
 *   host list
 *   host url <port> [--timeout 30] [--private|--public] [--localhost]
 */

const API_BASE = process.env.ASCII_API_URL;
const PREVIEW_GATEWAY_SOURCE = process.env.PREVIEW_GATEWAY_SOURCE || '10.77.0.1';

if (!API_BASE) {
    console.error('Error: ASCII_API_URL environment variable is not set');
    process.exit(1);
}

async function apiCall(endpoint: string, body: unknown): Promise<any> {
    const tokenPath = `${process.env.HOME || '/home/user'}/.ascii/host-token`;
    const token = (await Bun.file(tokenPath).text().catch(() => '')).trim() || process.env.ASCII_TOKEN;
    if (!token) throw new Error('ASCII_TOKEN is not set');
    const response = await fetchWithRetry(`${API_BASE}${endpoint}`, {
        method: 'POST',
        headers: {
            'Authorization': `Bearer ${token}`,
            'Content-Type': 'application/json',
        },
        body: JSON.stringify(body ?? {}),
    });
    if (!response.ok) {
        const error = await response.json().catch(() => ({ error: response.statusText }));
        // A refusal says what to do instead (a closed sandbox, a public URL under an outbound policy): show it.
        throw new Error(`API error (${response.status}): ${error.error || JSON.stringify(error)}${typeof error.message === 'string' ? `\n${error.message}` : ''}`);
    }
    return response.json();
}

function parseFlags(args: string[]): { flags: Record<string, string | boolean>; positional: string[] } {
    const flags: Record<string, string | boolean> = {};
    const positional: string[] = [];
    for (let i = 0; i < args.length; i++) {
        const a = args[i];
        if (a.startsWith('--')) {
            const key = a.slice(2);
            const next = args[i + 1];
            if (next !== undefined && !next.startsWith('--')) {
                flags[key] = next;
                i++;
            } else {
                flags[key] = true;
            }
        } else {
            positional.push(a);
        }
    }
    return { flags, positional };
}

async function runUfw(args: string[]): Promise<boolean> {
    try {
        const proc = Bun.spawn(['sudo', 'ufw', ...args], { stdout: 'pipe', stderr: 'pipe' });
        return (await proc.exited) === 0;
    } catch {
        // non-fatal: backend will still register/unregister the public route
        return false;
    }
}

async function syncDockerFirewall(): Promise<void> {
    try {
        const proc = Bun.spawn(['sudo', '/usr/local/bin/sync-docker-firewall'], { stdout: 'pipe', stderr: 'pipe' });
        await proc.exited;
    } catch {
        // Non-Docker boxes or older images may not have the sync helper yet.
    }
}

/**
 * Open the box to the preview gateway ONCE, for every port, instead of per port.
 *
 * The gateway only proxies subdomains that exist in its own registry, so the port
 * number in the old rule never gated anything the registry didn't already gate --
 * it just cost three serial `sudo ufw` invocations (~600ms of python startup) on
 * EVERY `host`. Dropping the port from the rule leaves the trust boundary exactly
 * where it was: only PREVIEW_GATEWAY_SOURCE gets in. The rule lives in
 * /etc/ufw/user.rules, and the marker file sits next to it so every later call is
 * free. Snapshots skip /etc/ufw, so a fork or restore gets neither the rule nor the
 * marker. A marker under $HOME travelled without the rule and left forks closed.
 *
 * Docker-published ports need nothing extra: DOCKER-USER only drops NEW traffic
 * arriving `-i eth0`, so gateway traffic already falls through to the container.
 */
const GATEWAY_FIREWALL_MARKER = '/etc/ufw/.ascii-gateway-open';

async function ensureGatewayFirewall(): Promise<void> {
    if (await Bun.file(GATEWAY_FIREWALL_MARKER).exists()) return;
    // The marker only after the rule is in (agents-server utils/gatewayFirewall.ts says why).
    if (!(await runUfw(['allow', 'from', PREVIEW_GATEWAY_SOURCE]))) return;
    try { await Bun.spawn(['sudo', '-n', 'touch', GATEWAY_FIREWALL_MARKER], { stdout: 'pipe', stderr: 'pipe' }).exited; } catch {}
}

async function openRawPortFirewall(port: number): Promise<void> {
    await runUfw(['allow', `${port}/tcp`]);
    await syncDockerFirewall();
}

async function closePortFirewall(port: number): Promise<void> {
    await runUfw(['delete', 'allow', String(port)]);
    await runUfw(['delete', 'allow', `${port}/tcp`]);
    await runUfw(['delete', 'allow', 'from', PREVIEW_GATEWAY_SOURCE, 'to', 'any', 'port', String(port), 'proto', 'tcp']);
    await syncDockerFirewall();
}

async function captureAndUploadScreenshot(port: number, generation: string): Promise<void> {
    const screenshotPath = `/tmp/host-screenshot-${port}.jpg`;
    const browsers = ['google-chrome', 'chromium-browser', 'chromium'];

    let captured = false;
    for (const browser of browsers) {
        try {
            const proc = Bun.spawn([
                browser,
                '--headless',
                '--no-sandbox',
                '--disable-gpu',
                '--disable-dev-shm-usage',
                `--screenshot=${screenshotPath}`,
                '--window-size=1280,800',
                `http://localhost:${port}`,
            ], { stdout: 'pipe', stderr: 'pipe' });
            await proc.exited;
            const file = Bun.file(screenshotPath);
            if (await file.exists()) {
                captured = true;
                break;
            }
        } catch {
            // try next browser
        }
    }
    if (!captured) return;

    try {
        const urlResult = await apiCall('/api/internal/agent/host/screenshot', { port, generation });
        const { uploadUrl, r2Key } = urlResult;
        const file = Bun.file(screenshotPath);
        const uploadResponse = await fetch(uploadUrl, {
            method: 'PUT',
            headers: { 'Content-Type': 'image/jpeg' },
            body: await file.arrayBuffer(),
        });
        if (!uploadResponse.ok) return;
        await apiCall('/api/internal/agent/host/screenshot/confirm', { port, r2Key, generation });
    } catch {
        // screenshot is best-effort
    }
}

/**
 * Everything that must happen but that the URL does not depend on, in a DETACHED
 * child, so `host <port>` can exit as soon as the URL is known.
 *
 * The screenshot only feeds the chat card and the "box is asleep" fallback page,
 * yet running it inline held the process open for ~2.9s (1.5s timer + headless
 * Chrome + R2 upload) AFTER the URL was printed and already serving traffic --
 * and `URL=$(host 8000)` waits for process EXIT, not for stdout. The firewall
 * cleanup is the same shape: re-hosting a port as private must drop the
 * world-open rule an earlier `--public` left behind, but nothing waits on it.
 * Detached + unref'd + stdio ignored is what lets bun exit while the child works.
 */
function spawnPostHostWork(port: number, publicAccess: boolean, generation: string): void {
    try {
        const proc = Bun.spawn([process.execPath, import.meta.path, '__after', String(port), publicAccess ? 'public' : 'private', generation], {
            stdio: ['ignore', 'ignore', 'ignore'],
            detached: true,
        });
        proc.unref();
    } catch {
        // best-effort
    }
}

interface HostOptions {
    protectedAccess?: boolean;
    publicAccess?: boolean;
    localhost?: boolean;
}

async function hostCommand(port: number, title: string | undefined, options: HostOptions): Promise<void> {
    // Wait for authorization before changing the firewall.
    const result = await apiCall('/api/internal/agent/host', {
        port,
        title: title ?? null,
        protectedAccess: options.protectedAccess === true,
        publicAccess: options.publicAccess === true,
        localhost: options.localhost === true,
    });

    // Older APIs have no HTTPS restrictions and omit openRawPort.
    const raw = options.publicAccess === true && result.openRawPort !== false;
    if (raw) {
        await openRawPortFirewall(port);
    } else if (options.publicAccess) {
        // A public port can belong to a customer-owned sandbox. Never grant access to other ports.
        await runUfw(['allow', 'from', PREVIEW_GATEWAY_SOURCE, 'to', 'any', 'port', String(port), 'proto', 'tcp']);
    } else {
        await ensureGatewayFirewall();
    }

    if (result.url) {
        // URL on stdout so it can be captured with $(host 8000)
        process.stdout.write(result.url + '\n');
    } else {
        process.stderr.write('Public URL not ready yet — run `host url ' + port + '` to wait.\n');
    }

    if (typeof result.publicationGeneration === 'string') {
        spawnPostHostWork(port, raw, result.publicationGeneration);
    }
}

async function hideCommand(port: number): Promise<void> {
    process.stderr.write(`Closing firewall for port ${port}...\n`);
    await closePortFirewall(port);

    process.stderr.write(`Unregistering public URL for port ${port}...\n`);
    await apiCall('/api/internal/agent/host/hide', { port });

    process.stdout.write(`Port ${port} is now private.\n`);
}

async function listCommand(): Promise<void> {
    const result = await apiCall('/api/internal/agent/host/list', {});
    const items: Array<{ port: number; url: string | null; title: string | null; isActive: boolean; isProtected: boolean; localhost?: boolean }> = result.ports ?? [];
    if (items.length === 0) {
        process.stdout.write('No public ports.\n');
        return;
    }
    process.stdout.write('port  url                                          title\n');
    for (const it of items) {
        const url = it.url ?? '(pending)';
        const gated = it.isProtected ? ' (gated)' : '';
        const inactive = (it.isActive ? '' : ' (down)') + (it.localhost ? ' (localhost)' : '');
        const title = it.title ?? '-';
        process.stdout.write(`${String(it.port).padEnd(5)} ${(url + gated + inactive).padEnd(44)} ${title}\n`);
    }
}

async function urlCommand(port: number, timeoutSec: number, options: HostOptions = {}): Promise<void> {
    const deadline = Date.now() + timeoutSec * 1000;
    const delay = (ms: number) => new Promise(resolve => setTimeout(resolve, ms));

    while (Date.now() < deadline) {
        try {
            const result = await apiCall('/api/internal/agent/host', {
                port,
                title: null,
                protectedAccess: options.protectedAccess === true,
                publicAccess: options.publicAccess === true,
                localhost: options.localhost === true,
            });
            const url = result.url as string | undefined;
            if (url) {
                process.stdout.write(url + '\n');
                return;
            }
        } catch (e) {
            // A network blip or a 5xx: retry. A 4xx refusal says why: show it and stop.
            const message = e instanceof Error ? e.message : String(e);
            if (/^API error \(4\d\d\)/.test(message)) {
                process.stderr.write(`Error: ${message}\n`);
                process.exit(1);
            }
        }
        await delay(2000);
    }
    process.stderr.write(`Error: HTTPS URL for port ${port} not ready after ${timeoutSec}s\n`);
    process.exit(1);
}

// --- Main ---

const args = process.argv.slice(2);
const command = args[0];
const rest = args.slice(1);

if (!command || command === 'help' || command === '--help' || command === '-h') {
    process.stdout.write(`Host CLI - Expose a local port on a public HTTPS URL.

Commands:
  host <port> [--title "X"] [--private|--public] [--localhost]   Expose <port>. Prints URL on stdout.
  host hide <port>                        Hide <port> and revoke its current links.
  host list                               Show currently public ports.
  host url <port> [--timeout 30] [--private|--public] [--localhost]   Block until HTTPS is ready, then print URL.

  --public      Publish without a token. The managed HTTPS allowlist still applies.
  --localhost   The service listens on localhost (127.0.0.1 or ::1) only.
                The sandbox relays the URL to it. Without it, bind to 0.0.0.0.

Examples:
  host 8000
  host 3000 --title "Login preview"
  host 3000 --private
  host 3000 --public
  host 5173 --localhost
  BACKEND_URL=$(host url 3001)
  host hide 3000
`);
    process.exit(0);
}

try {
    if (command === '__after') {
        // Internal: the detached child spawned by `host <port>`. Never called by hand.
        const port = parseInt(rest[0]);
        if (!isNaN(port)) {
            if (rest[1] !== 'public') {
                await runUfw(['delete', 'allow', `${port}/tcp`]);
                await runUfw(['delete', 'allow', String(port)]);
                await syncDockerFirewall();
            }
            await new Promise((r) => setTimeout(r, 1500));
            if (rest[2]) await captureAndUploadScreenshot(port, rest[2]).catch(() => {});
        }
    } else if (command === 'hide') {
        const port = parseInt(rest[0]);
        if (isNaN(port)) {
            process.stderr.write('Error: Port number is required\nUsage: host hide <port>\n');
            process.exit(1);
        }
        await hideCommand(port);
    } else if (command === 'list') {
        await listCommand();
    } else if (command === 'url') {
        const port = parseInt(rest[0]);
        if (isNaN(port)) {
            process.stderr.write('Error: Port number is required\nUsage: host url <port> [--timeout 30] [--private|--public]\n');
            process.exit(1);
        }
        const { flags } = parseFlags(rest.slice(1));
        const timeoutSec = typeof flags.timeout === 'string' ? parseInt(flags.timeout) : 30;
        if (flags.private && flags.public) {
            process.stderr.write('Error: --private and --public cannot be used together\n');
            process.exit(1);
        }
        await urlCommand(port, timeoutSec, {
            protectedAccess: flags.public === true ? false : true,
            publicAccess: flags.public === true,
            localhost: flags.localhost === true,
        });
    } else {
        // Bare `host <port>`
        const port = parseInt(command);
        if (isNaN(port)) {
            process.stderr.write(`Unknown command: ${command}\nRun "host help" for usage.\n`);
            process.exit(1);
        }
        const { flags } = parseFlags(rest);
        const title = typeof flags.title === 'string' ? flags.title : undefined;
        if (flags.private && flags.public) {
            process.stderr.write('Error: --private and --public cannot be used together\n');
            process.exit(1);
        }
        await hostCommand(port, title, {
            protectedAccess: flags.public === true ? false : true,
            publicAccess: flags.public === true,
            localhost: flags.localhost === true,
        });
    }
} catch (err: any) {
    process.stderr.write(`Error: ${err.message}\n`);
    process.exit(1);
}
