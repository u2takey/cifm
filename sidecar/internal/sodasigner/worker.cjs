// Persistent bdms.node signer worker for macOS Qishui Music (SodaMusic).
// Protocol: NDJSON over stdin/stdout.
// Startup emits: {"ready":true,"device_id":"..."}
// Request line:  {"id":1,"url":"...","headers":{"User-Agent":"..."}}
// Response line: {"id":1,"ok":true,"headers":{"X-Helios":"...","X-Medusa":"..."}}
const fs = require('fs');
const readline = require('readline');

const bdmsPath = String(process.env.QISHUI_BDMS_PATH || '').trim();
const deviceId = String(process.env.QISHUI_DEVICE_ID || '').trim();

if (!bdmsPath || !fs.existsSync(bdmsPath)) {
  process.stderr.write('missing bdms.node: ' + bdmsPath + '\n');
  process.exit(1);
}
if (!deviceId) {
  process.stderr.write('missing QISHUI_DEVICE_ID\n');
  process.exit(1);
}

const bdms = require(bdmsPath);
bdms.init({ deviceId });

function writeLine(obj) {
  process.stdout.write(JSON.stringify(obj) + '\n');
}

writeLine({ ready: true, device_id: deviceId });

const rl = readline.createInterface({
  input: process.stdin,
  crlfDelay: Infinity,
});

rl.on('line', (line) => {
  const trimmed = line.trim();
  if (!trimmed) return;

  let req;
  try {
    req = JSON.parse(trimmed);
  } catch (err) {
    writeLine({ id: 0, ok: false, error: 'invalid json: ' + err.message });
    return;
  }

  const id = req.id || 0;
  try {
    const source = req.headers || {};
    const names = Object.keys(source).filter(
      (name) => name && source[name] !== undefined && source[name] !== null
    );
    const headerLines = names
      .map((name) => name + '\r\n' + String(source[name]))
      .join('\r\n');

    const raw = String(
      bdms.generateHttpSignatureHeaders(String(req.url || ''), headerLines) || ''
    );
    const fields = raw.split('\r\n').filter((item) => item.trim());
    const headers = {};
    for (let i = 0; i + 1 < fields.length; i += 2) {
      headers[fields[i]] = fields[i + 1];
    }
    if (!headers['X-Helios'] || !headers['X-Medusa']) {
      writeLine({
        id,
        ok: false,
        error: 'incomplete signature headers: ' + Object.keys(headers).join(','),
      });
      return;
    }
    writeLine({ id, ok: true, device_id: deviceId, headers });
  } catch (err) {
    writeLine({ id, ok: false, error: String((err && err.message) || err) });
  }
});

rl.on('close', () => {
  process.exit(0);
});
