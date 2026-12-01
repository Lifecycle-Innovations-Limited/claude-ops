// Every named import between the plugin's own modules must exist (issue #982:
// the rotation daemon imported a function nobody exported and could never start).
// Links each module graph without evaluating it, so no daemon or CLI runs.
import { spawnSync } from 'node:child_process';
import { readFileSync, readdirSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import vm from 'node:vm';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');

if (!vm.SourceTextModule) {
  const child = spawnSync(process.execPath, ['--experimental-vm-modules', '--no-warnings', process.argv[1]], {
    stdio: 'inherit',
  });
  process.exit(child.status ?? 1);
}

const files = ['bin', 'lib', 'scripts'].flatMap((dir) =>
  readdirSync(join(root, dir), { recursive: true })
    .filter((name) => name.endsWith('.mjs') && !/node_modules|__tests__/.test(name))
    .map((name) => join(root, dir, name)),
);

const context = vm.createContext({});
const modules = new Map();

// Only imports between our own files are checked. Builtins and packages are
// stripped, so the test needs no installed dependencies.
const OUTSIDE =
  /^[ \t]*(?:import|export)\s[^;'"]*?from\s*['"](?![./])[^'"]+['"];?|^[ \t]*import\s*['"](?![./])[^'"]+['"];?/gm;

function load(path) {
  if (!modules.has(path)) {
    const source = readFileSync(path, 'utf8').replace(/^#!.*/, '').replace(OUTSIDE, '');
    modules.set(path, new vm.SourceTextModule(source, { context, identifier: pathToFileURL(path).href }));
  }
  return modules.get(path);
}

const failures = [];
for (const file of files) {
  modules.clear();
  try {
    await load(file).link((specifier, from) => load(fileURLToPath(new URL(specifier, from.identifier))));
  } catch (err) {
    failures.push(`${file.slice(root.length + 1)}: ${err.message}`);
  }
}

for (const failure of failures) console.error(`  FAIL: ${failure}`);
console.log(`${files.length - failures.length}/${files.length} modules link`);
process.exit(failures.length ? 1 : 0);
