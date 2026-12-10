/**
 * kaplan proxy - Cloudflare Worker  (v2: origin/referer passthrough)
 *
 * Deploy: dash.cloudflare.com -> Workers & Pages -> Create -> Worker
 *         edit code -> paste this whole file -> Deploy
 *         copy https://<name>.<you>.workers.dev
 *
 * Use:  <worker>?u=<encoded url>[&o=<origin>][&r=<referer>]
 *
 *   ?u         the url to fetch
 *   &o &r      for hosts that refuse without them (m3u8 cdn behind cloudflare)
 *
 * m3u8 playlists are rewritten so every segment, key and audio track also
 * comes back through here, carrying the same o/r.
 */

const UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

const CORS = {
  'access-control-allow-origin': '*',
  'access-control-allow-headers': '*',
  'access-control-allow-methods': 'GET,HEAD,OPTIONS',
  'access-control-expose-headers': 'content-length,content-range,accept-ranges',
};

export default {
  async fetch(request) {
    const here = new URL(request.url);

    if (request.method === 'OPTIONS') {
      return new Response(null, { status: 204, headers: CORS });
    }

    const target = here.searchParams.get('u');
    if (!target) {
      return new Response(
        'kaplan proxy\n\nusage:  ' + here.origin + '/?u=<encoded url>&o=<origin>&r=<referer>\n',
        { status: 200, headers: { 'content-type': 'text/plain; charset=utf-8', ...CORS } }
      );
    }

    let t;
    try { t = new URL(target); }
    catch { return new Response('bad url\n', { status: 400, headers: CORS }); }
    if (t.protocol !== 'http:' && t.protocol !== 'https:') {
      return new Response('bad scheme\n', { status: 400, headers: CORS });
    }

    const o = here.searchParams.get('o');
    const r = here.searchParams.get('r');

    const h = new Headers({
      'user-agent': UA,
      'referer': r || (t.origin + '/'),
      'origin': o || t.origin,
      'accept': '*/*',
      'accept-language': 'en-US,en;q=0.9',
    });
    const range = request.headers.get('range');
    if (range) h.set('range', range);

    let up;
    try {
      up = await fetch(t.toString(), { headers: h, redirect: 'follow' });
    } catch (e) {
      return new Response('upstream failed: ' + e.message + '\n', { status: 502, headers: CORS });
    }

    const ct = (up.headers.get('content-type') || '').toLowerCase();
    const out = new Headers(CORS);
    for (const k of ['content-type', 'content-length', 'content-range', 'accept-ranges', 'cache-control']) {
      const v = up.headers.get(k);
      if (v) out.set(k, v);
    }

    const isPlaylist =
      ct.includes('mpegurl') || ct.includes('m3u') || /\.m3u8?$/i.test(t.pathname);

    if (isPlaylist) {
      const body = await up.text();
      if (body.startsWith('#EXTM3U')) {
        const base = t.toString();
        const carry = (o ? '&o=' + encodeURIComponent(o) : '') + (r ? '&r=' + encodeURIComponent(r) : '');
        const rw = (uri) => here.origin + '/?u=' + encodeURIComponent(new URL(uri, base).toString()) + carry;

        const lines = body.split('\n').map((line) => {
          const s = line.trim();
          if (!s) return line;
          if (s.charAt(0) === '#') {
            if (/^#EXT-X-(KEY|MAP|MEDIA|I-FRAME-STREAM-INF|PART|SESSION-DATA)/i.test(s)) {
              return s.replace(/URI="([^"]+)"/g, (m, p1) => 'URI="' + rw(p1) + '"');
            }
            return line;
          }
          return rw(s);
        }).join('\n');

        out.set('content-type', 'application/vnd.apple.mpegurl');
        out.delete('content-length');
        return new Response(lines, { status: 200, headers: out });
      }
    }

    return new Response(request.method === 'HEAD' ? null : up.body, {
      status: up.status,
      headers: out,
    });
  },
};
