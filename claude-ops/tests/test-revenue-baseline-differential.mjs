#!/usr/bin/env node
// Differential check for lib/revenue-baseline.mjs against cmark-gfm, GitHub's
// Markdown renderer. The fixture holds generated documents and, for each, the
// Revenue value and the last Agent cost cell as cmark-gfm rendered them (null
// when it rendered no single such cell). The expectations come from that
// renderer, not from the reader.
//
// The rule checked: the reader may decline to read a value, but when it reports
// a number, a private marker or UNKNOWN, cmark-gfm rendered exactly that.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { loadParser, readBaseline } from '../lib/revenue-baseline.mjs';

let parser;
try {
  parser = await loadParser();
} catch {
  console.error('FAIL: Markdown parser packages are not installed. Run `npm ci` in the plugin directory.');
  process.exit(1);
}

const fixture = new URL('./fixtures/revenue-baseline-differential.json', import.meta.url);
const { cases } = JSON.parse(readFileSync(fixture, 'utf8'));
const NUMBER = /^[0-9]+(\.[0-9]+)?$/;

let reported = 0;
let known = 0;
cases.forEach(({ markdown, revenue, cost }, index) => {
  const result = readBaseline(markdown, parser);
  for (const [side, rendered] of [
    [result.revenue, revenue],
    [result.cost, cost],
  ]) {
    const where = `case ${index}:\n${markdown}`;
    if (side.status === 'known') {
      assert.match(rendered ?? '', NUMBER, `reader reported ${side.value}, cmark-gfm rendered no number in ${where}`);
      assert.equal(side.value, rendered, where);
      known++;
    } else if (side.status === 'private') {
      assert.match(rendered ?? '', /^Measured privately \(.+\)$/, where);
    } else if (side.status === 'unknown') {
      assert.equal(rendered, 'UNKNOWN', where);
    } else {
      assert.equal(side.value, null, where);
      continue;
    }
    reported++;
  }
});

// A reader that declines everything would pass the rule above. These floors
// are below the counts measured when the fixture was generated.
assert.ok(cases.length >= 300, `fixture has ${cases.length} cases`);
assert.ok(known >= 100, `only ${known} known values read`);
assert.ok(reported >= 160, `only ${reported} values reported`);
console.log(
  `revenue baseline differential passed (${cases.length} documents, ${reported} values reported, ${known} of them numbers)`,
);
