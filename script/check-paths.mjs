import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

// Normalize common JSON, URI and Windows encodings before checking path roots.
export function hasLocalPath(value) {
  let text = value.replaceAll('\0', '');
  for (let i = 0; i < 2; i++) {
    text = text.replace(/%([0-9a-f]{2})|\\u00([0-9a-f]{2})|\\x([0-9a-f]{2})/gi,
      (_, uri, unicode, hex) => String.fromCharCode(parseInt(uri || unicode || hex, 16)));
  }
  text = text.replace(/\\+/g, '/');
  return /(?:^|[^a-z0-9])(?:[a-z]:[/]+[\w .-]+[/]|file:[/]+|[/](?:users|home|root|private[/]var[/]folders|mnt[/][a-z])[/]+[^/\s"']+[/])/i.test(text);
}

export function assertPortable(value) {
  assert(!hasLocalPath(value), 'Local filesystem path in compiler input');
}

function checkIndex() {
  const git = (args, input) => execFileSync('git', args, { input, maxBuffer: 256 * 1024 * 1024 });
  const entries = git(['ls-files', '--stage', '-z']).toString().split('\0').filter(Boolean);
  const files = new Map();
  for (const entry of entries) {
    const [mode, oid, stage] = entry.slice(0, entry.indexOf('\t')).split(' ');
    assert.equal(stage, '0', 'Resolve index conflicts first');
    const file = entry.slice(entry.indexOf('\t') + 1);
    assert(!hasLocalPath(file), 'Local path in tracked filename');
    if (mode !== '160000') files.set(oid, file);
  }
  assert(files.size, 'No indexed files');
  const data = git(['cat-file', '--batch'], [...files.keys()].join('\n') + '\n');
  let offset = 0;
  let failed = false;
  for (const [oid, file] of files) {
    const end = data.indexOf(10, offset);
    const [hash, type, length] = data.toString('ascii', offset, end).split(' ');
    assert(hash === oid && type === 'blob' && /^\d+$/.test(length), 'Unexpected Git object');
    offset = end + 1 + Number(length);
    assert.equal(data[offset++], 10);
    if (hasLocalPath(data.toString('utf8', end + 1, offset - 1))) {
      // Do not echo the offending line into CI logs.
      console.error('Local path detected in ' + JSON.stringify(file));
      failed = true;
    }
  }
  assert.equal(offset, data.length);
  if (failed) process.exitCode = 1;
  else console.log('Checked ' + files.size + ' indexed blobs for local paths.');
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) checkIndex();
