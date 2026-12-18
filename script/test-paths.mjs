import assert from 'node:assert/strict';
import test from 'node:test';
import { assertPortable, hasLocalPath } from './check-paths.mjs';

test('reject machine paths without printing source content', () => {
  const drive = ['D:', 'Users', 'example', 'project', 'Source.sol'];
  const paths = [drive.join('/'), drive.join('\\'), ['', 'home', 'example', 'src'].join('/'),
    ['', 'Users', 'example', 'src'].join('/'), 'file:' + '///private/cache'];
  for (const path of paths) {
    for (const input of [path, JSON.stringify({ [path]: path }), encodeURIComponent(path)]) {
      assert.throws(() => assertPortable(input), { message: 'Local filesystem path in compiler input' });
    }
  }
});

test('accept relative imports, URLs and contract identifiers', () => {
  for (const value of ['../lib/comet/contracts/', 'lib/comet/src', 'src/Token.sol:Token', 'https://example.org/api']) {
    assert.equal(hasLocalPath(value), false);
  }
});
