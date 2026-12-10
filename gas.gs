/**
 * kaplan proxy - Google Apps Script
 *
 * Use this instead of the Cloudflare worker when cloudflare is blocked.
 * It runs on script.google.com, which a school that uses Google Workspace
 * almost never blocks, because Classroom lives there.
 *
 * Deploy, all from the browser:
 *   1. script.google.com  ->  New project
 *   2. delete whatever is in Code.gs, paste this whole file
 *   3. Deploy  ->  New deployment  ->  type: Web app
 *   4. Execute as: Me
 *      Who has access: Anyone
 *   5. Deploy  ->  copy the /exec URL
 *
 * Then in kaplan: gear -> proxy -> paste the /exec URL -> save.
 *
 * Same interface as the worker:   <exec-url>?u=<encoded url>
 *
 * Notes:
 *   playlists (m3u8) are rewritten line by line so segments also come through here
 *   this is good for playlists, json and small files
 *   big segments are slow here - it is a script, not a cdn
 */

var UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

function doOptions() {
  return ContentService.createTextOutput('').setMimeType(ContentService.MimeType.TEXT);
}

function doGet(e) {
  var target = e && e.parameter ? e.parameter.u : null;
  if (!target) {
    return ContentService
      .createTextOutput('kaplan proxy\n\nusage:  <this url>?u=<encoded url>\n')
      .setMimeType(ContentService.MimeType.TEXT);
  }

  var t;
  try { t = new URL(target); } catch (err) {
    return ContentService.createTextOutput('bad url\n').setMimeType(ContentService.MimeType.TEXT);
  }
  if (t.protocol !== 'http:' && t.protocol !== 'https:') {
    return ContentService.createTextOutput('bad scheme\n').setMimeType(ContentService.MimeType.TEXT);
  }

  var res;
  try {
    res = UrlFetchApp.fetch(t.toString(), {
      method: 'get',
      headers: {
        'User-Agent': UA,
        'Referer': t.origin + '/',
        'Accept': '*/*'
      },
      muteHttpExceptions: true,
      followRedirects: true
    });
  } catch (err) {
    return ContentService.createTextOutput('upstream failed: ' + err.message + '\n')
      .setMimeType(ContentService.MimeType.TEXT);
  }

  var code = res.getResponseCode();
  var body = res.getContentText() || '';
  var ct = '';
  try { ct = String(res.getHeaders()['Content-Type'] || '').toLowerCase(); } catch (err) {}

  var looksPlaylist = ct.indexOf('mpegurl') >= 0 || ct.indexOf('m3u') >= 0 ||
                      /\.m3u8?$/i.test(t.pathname);

  if (looksPlaylist && body.indexOf('#EXTM3U') === 0) {
    var base = t.toString();
    var here = ScriptApp.getService().getUrl();
    var rewrite = function (uri) {
      return here + '?u=' + encodeURIComponent(new URL(uri, base).toString());
    };
    var lines = body.split('\n').map(function (line) {
      var s = line.trim();
      if (!s) return line;
      if (s.charAt(0) === '#') {
        if (/^#EXT-X-(KEY|MAP|MEDIA|I-FRAME-STREAM-INF|PART)/i.test(s)) {
          return s.replace(/URI="([^"]+)"/g, function (m, p1) {
            return 'URI="' + rewrite(p1) + '"';
          });
        }
        return line;
      }
      return rewrite(s);
    });
    return ContentService
      .createTextOutput(lines.join('\n'))
      .setMimeType(ContentService.MimeType.TEXT);
  }

  if (code >= 400) {
    return ContentService.createTextOutput('upstream ' + code + '\n')
      .setMimeType(ContentService.MimeType.TEXT);
  }

  return ContentService.createTextOutput(body).setMimeType(ContentService.MimeType.TEXT);
}
