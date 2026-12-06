#!/usr/bin/env node
/**
 * revenue-baseline — revenue minus agent cost from one project baseline file
 * (`.planning/evidence/BASELINE-<project>.md`), read with a GFM parser.
 *
 * CLI (used by bin/ops-revenue-baseline):
 *   node revenue-baseline.mjs <baseline-file>
 * prints {"revenue":{…},"cost":{…},"net":{…}} and exits 0.
 *
 * Inputs:
 *   revenue — the Value cell of the single `Revenue` row of the single table
 *             under the single "Not covered" heading (columns Field, Value).
 *   cost    — the `Agent cost` cell of the last row of the single table under
 *             the single "Agent cost per period" heading. Rows are cumulative
 *             snapshots in read order, so the last row is the latest cost.
 *
 * Each input is exactly one of:
 *   known       — a plain decimal number (0 is a number, not missing)
 *   private     — `Measured privately (...)`: measured, withheld from the file
 *   unknown     — `UNKNOWN`: not measured
 *   unavailable — anything else: missing file, parser not installed, heading,
 *                 table, column or row missing or repeated, or a value cell
 *                 that is not plain text
 * net = revenue - cost, exact decimal arithmetic, only when both are known;
 * otherwise UNKNOWN. Nothing is substituted with zero, inferred or looked up,
 * and nothing here claims a saving.
 *
 * The file is parsed as GitHub Flavored Markdown, so headings and tables are
 * the ones a reader of the rendered file sees, and labels are compared as they
 * render. Where a rendering could still be read two ways, the reader does not
 * choose. A wanted heading or table nested in a list or quote, a row whose cell
 * count differs from the header's, and a value cell that is not plain text make
 * that value unavailable. Raw HTML other than a comment, and a table-shaped
 * line that is not part of a table (outside code and comments), make every
 * value in the file unavailable.
 */
import { readFileSync, realpathSync } from 'node:fs';
import { basename } from 'node:path';
import { fileURLToPath } from 'node:url';

const NUMBER = /^[0-9]+(\.[0-9]+)?$/;
const PRIVATE = /^Measured privately \(.+\)$/;
// `| --- | :-: |`, `--- | ---`, also behind list or quote markers.
const DELIMITER_LINE = /^[\s>*+\-\d.)]*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$/;
const PIPE_LED_LINE = /^\s*(?:(?:>|[*+-]|\d+[.)])\s*)*\|/;

const collapse = (text) => text.replace(/\s+/g, ' ').trim();
const unavailable = (reason) => ({ status: 'unavailable', reason });

function classify(cell) {
  if (NUMBER.test(cell)) return { status: 'known', value: cell };
  if (PRIVATE.test(cell)) return { status: 'private' };
  if (cell === 'UNKNOWN') return { status: 'unknown' };
  return unavailable('value is not a number, a private marker or UNKNOWN');
}

/** Exact a - b for non-negative decimal strings of any length. */
export function subtractDecimals(a, b) {
  const [ai, af = ''] = a.split('.');
  const [bi, bf = ''] = b.split('.');
  const scale = Math.max(af.length, bf.length);
  const diff = BigInt(ai + af.padEnd(scale, '0')) - BigInt(bi + bf.padEnd(scale, '0'));
  const digits = (diff < 0n ? -diff : diff).toString().padStart(scale + 1, '0');
  const whole = digits.slice(0, digits.length - scale);
  const fraction = scale ? '.' + digits.slice(digits.length - scale) : '';
  return (diff < 0n ? '-' : '') + whole + fraction;
}

function validDate(text) {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(text);
  if (!match) return false;
  const [year, month, day] = match.slice(1).map(Number);
  const date = new Date(Date.UTC(year, month - 1, day));
  return date.getUTCFullYear() === year && date.getUTCMonth() === month - 1 && date.getUTCDate() === day;
}

/** HH:MM[:SS] as HH:MM:SS, or null. */
function normalTime(text) {
  const match = /^(\d{2}):(\d{2})(?::(\d{2}))?$/.exec(text);
  if (!match) return null;
  const [hour, minute, second] = [match[1], match[2], match[3] ?? '00'];
  if (Number(hour) > 23 || Number(minute) > 59 || Number(second) > 59) return null;
  return `${hour}:${minute}:${second}`;
}

/** A real date, `date time`, or `date time to [date] time` that does not end before it starts. */
export function validRead(text) {
  const range = text.split(' to ');
  if (range.length > 2) return false;
  const [date, time, ...rest] = range[0].split(' ');
  if (rest.length || !validDate(date)) return false;
  if (range.length === 1) return time === undefined || normalTime(time) !== null;
  const start = time === undefined ? null : normalTime(time);
  const endParts = range[1].split(' ');
  if (start === null || endParts.length > 2) return false;
  const endDate = endParts.length === 2 ? endParts[0] : date;
  const end = normalTime(endParts[endParts.length - 1]);
  if (end === null || !validDate(endDate)) return false;
  return `${endDate} ${end}` >= `${date} ${start}`;
}

// Check the original span without transforming it into new markup. A comment
// ends at its first closing delimiter, and only whitespace may separate comments.
function isCommentOnly(raw) {
  const whitespace = /\s*/y;
  let offset = 0;
  while (true) {
    whitespace.lastIndex = offset;
    whitespace.exec(raw);
    offset = whitespace.lastIndex;
    if (offset === raw.length) return true;
    if (!raw.startsWith('<!--', offset)) return false;
    const start = offset + 4;
    if (raw.startsWith('>', start) || raw.startsWith('->', start)) return false;
    const end = raw.indexOf('-->', start);
    if (end === -1 || raw.slice(start, end).includes('--!>')) return false;
    offset = end + 3;
  }
}

// Image alt attributes and HTML comments contribute no rendered label text.
const labelText = (node, parser) => collapse(parser.toString(node, { includeHtml: false, includeImageAlt: false }));

/**
 * Headings and tables in document order, as rendered.
 * `parser` is { fromMarkdown, gfmTable, gfmTableFromMarkdown, toString }.
 */
function outline(markdown, parser) {
  const tree = parser.fromMarkdown(markdown, {
    extensions: [parser.gfmTable()],
    mdastExtensions: [parser.gfmTableFromMarkdown()],
  });
  const headings = [];
  const tables = [];
  const tableLines = new Set();
  const inertSpans = [];
  let problem = null;
  const visit = (node, depth) => {
    if (node.type === 'code') {
      inertSpans.push(node.position);
    } else if (node.type === 'heading') {
      headings.push({ text: labelText(node, parser), depth });
    } else if (node.type === 'table') {
      for (let line = node.position.start.line; line <= node.position.end.line; line++) tableLines.add(line);
      tables.push({ heading: headings.length - 1, depth, rows: node.children });
    } else if (node.type === 'html') {
      const { start, end } = node.position;
      const raw = markdown.slice(start.offset, end.offset);
      if (isCommentOnly(raw)) inertSpans.push(node.position);
      else problem ??= 'raw HTML in the file';
    }
    for (const child of node.children ?? []) visit(child, depth + 1);
  };
  visit(tree, 0);

  // Mask only parsed code and comment spans. Keep line breaks and source offsets
  // so a comment beside a table-shaped line cannot hide the rest of that line.
  let offset = 0;
  const visible = [];
  for (const { start, end } of inertSpans) {
    visible.push(
      markdown.slice(offset, start.offset),
      markdown.slice(start.offset, end.offset).replace(/[^\r\n]/g, ' '),
    );
    offset = end.offset;
  }
  visible.push(markdown.slice(offset));
  visible
    .join('')
    .split(/\r\n|\n|\r/)
    .forEach((line, index) => {
      if (tableLines.has(index + 1)) return;
      const delimiter = line.includes('-') && line.includes('|') && DELIMITER_LINE.test(line);
      if (delimiter || PIPE_LED_LINE.test(line)) problem ??= 'line shaped like a table row outside a table';
    });
  return { headings, tables, problem };
}

/** The single top-level table under the single top-level heading `title`, or a reason. */
function tableUnder({ headings, tables }, title) {
  const matches = headings
    .map((heading, index) => ({ ...heading, index }))
    .filter((heading) => heading.text.toLowerCase() === title.toLowerCase());
  if (matches.length !== 1 || matches[0].text !== title) return { reason: 'heading missing or repeated' };
  if (matches[0].depth !== 1) return { reason: 'heading is not at the top level' };
  const under = tables.filter((table) => table.heading === matches[0].index);
  if (under.length !== 1) return { reason: 'no table or more than one table under the heading' };
  if (under[0].depth !== 1) return { reason: 'table is not at the top level' };
  const width = under[0].rows[0].children.length;
  if (under[0].rows.some((row) => row.children.length !== width))
    return { reason: 'row whose cell count differs from the header' };
  return { table: under[0] };
}

export function readBaseline(markdown, parser, project) {
  const text = (cell) => collapse(parser.toString(cell, { includeHtml: false }));
  const column = (table, name) => {
    const header = table.rows[0].children.map((cell) => labelText(cell, parser));
    const hits = header.filter((cell) => cell.toLowerCase() === name.toLowerCase());
    return hits.length === 1 && hits[0] === name ? header.indexOf(name) : -1;
  };
  // A value cell counts only when it is plain text, written as it renders.
  const value = (cell) => {
    if (!cell) return null;
    const plain = cell.children.every((child) => child.type === 'text');
    const rendered = text(cell);
    const written = cell.children.length
      ? collapse(
          markdown.slice(
            cell.children[0].position.start.offset,
            cell.children[cell.children.length - 1].position.end.offset,
          ),
        )
      : '';
    return plain && written === rendered ? rendered : null;
  };

  const doc = outline(markdown, parser);
  if (doc.problem) {
    const result = unavailable(`baseline file cannot be read safely: ${doc.problem}`);
    return finish(result, result);
  }

  let revenue;
  const notCovered = tableUnder(doc, 'Not covered');
  if (!notCovered.table) {
    revenue = unavailable(`Not covered table: ${notCovered.reason}`);
  } else {
    const field = column(notCovered.table, 'Field');
    const valueColumn = column(notCovered.table, 'Value');
    const rows = notCovered.table.rows
      .slice(1)
      .filter((row) => row.children[field] && labelText(row.children[field], parser).toLowerCase() === 'revenue');
    if (field < 0 || valueColumn < 0) revenue = unavailable('Not covered table: column missing or repeated');
    else if (rows.length === 0) revenue = unavailable('no Revenue row');
    else if (rows.length > 1) revenue = unavailable('more than one Revenue row');
    else if (labelText(rows[0].children[field], parser) !== 'Revenue')
      revenue = unavailable('Revenue row label in another letter case');
    else {
      const cell = value(rows[0].children[valueColumn]);
      revenue = cell === null ? unavailable('Revenue value is not plain text') : classify(cell);
    }
  }

  let cost;
  const costTable = tableUnder(doc, 'Agent cost per period');
  if (!costTable.table) {
    cost = unavailable(`Agent cost per period table: ${costTable.reason}`);
  } else {
    const read = column(costTable.table, 'Read (UTC)');
    const amount = column(costTable.table, 'Agent cost');
    const last = costTable.table.rows[costTable.table.rows.length - 1];
    if (read < 0 || amount < 0) cost = unavailable('Agent cost per period table: column missing or repeated');
    else if (costTable.table.rows.length < 2) cost = unavailable('no readings');
    else {
      const cell = value(last.children[amount]);
      cost = cell === null ? unavailable('Agent cost value is not plain text') : classify(cell);
      const when = value(last.children[read]);
      if (when !== null && validRead(when)) cost.read = when;
    }
  }
  // Scope is declared separately for the revenue amount and the latest cost
  // reading. A snapshot timestamp alone does not identify a reporting period.
  const scopeTable = tableUnder(doc, 'Reporting scope');
  const scope = (metric) => {
    const table = scopeTable.table;
    if (!table) return null;
    const fields = ['Metric', 'Project', 'Start (UTC)', 'End (UTC)', 'Currency'];
    const indexes = fields.map((field) => column(table, field));
    if (indexes.includes(-1)) return null;
    const rows = table.rows.slice(1).filter((row) => value(row.children[indexes[0]]) === metric);
    if (rows.length !== 1) return null;
    const [, key, start, end, currency] = indexes.map((index) => value(rows[0].children[index]));
    if (
      !project ||
      key !== project ||
      !validDate(start) ||
      !validDate(end) ||
      start >= end ||
      !/^[A-Z]{3}$/.test(currency)
    )
      return null;
    return { project, start, end, currency };
  };
  const revenueScope = scope('Revenue');
  const costScope = scope('Agent cost');
  const matched =
    revenueScope &&
    costScope &&
    revenueScope.start === costScope.start &&
    revenueScope.end === costScope.end &&
    revenueScope.currency === costScope.currency;
  return finish(revenue, cost, matched ? revenueScope : null);
}

const DISPLAY = { private: 'PRIVATE', unknown: 'UNKNOWN', unavailable: 'UNAVAILABLE' };

function finish(revenue, cost, scope = null) {
  const shape = (side) => ({
    status: side.status,
    display: side.status === 'known' ? side.value : DISPLAY[side.status],
    value: side.value ?? null,
    reason: side.reason ?? null,
  });
  const result = { revenue: shape(revenue), cost: { ...shape(cost), read: cost.read ?? null } };
  result.scope = scope;
  if (scope && revenue.status === 'known' && cost.status === 'known') {
    const net = subtractDecimals(revenue.value, cost.value);
    result.net = { status: 'known', display: net, value: net, reason: null };
  } else {
    result.net = {
      status: 'unknown',
      display: 'UNKNOWN',
      value: null,
      reason: [!scope && 'missing or unmatched reporting scope', `revenue ${revenue.status}`, `cost ${cost.status}`]
        .filter(Boolean)
        .join('; '),
    };
  }
  return result;
}

/** Every value unavailable for one reason, in the output shape. */
export function unavailableResult(reason) {
  return finish(unavailable(reason), unavailable(reason));
}

export async function loadParser() {
  const [{ fromMarkdown }, { gfmTable }, { gfmTableFromMarkdown }, { toString }] = await Promise.all([
    import('mdast-util-from-markdown'),
    import('micromark-extension-gfm-table'),
    import('mdast-util-gfm-table'),
    import('mdast-util-to-string'),
  ]);
  return { fromMarkdown, gfmTable, gfmTableFromMarkdown, toString };
}

async function main(file) {
  let markdown;
  try {
    markdown = readFileSync(file, 'utf8');
  } catch (error) {
    const missing = error.code === 'ENOENT' || error.code === 'ENOTDIR';
    return unavailableResult(missing ? 'baseline file not found' : 'baseline file not readable');
  }
  let parser;
  try {
    parser = await loadParser();
  } catch {
    return unavailableResult('Markdown parser not installed: run npm ci in the plugin directory');
  }
  try {
    const project = /^BASELINE-(.+)\.md$/.exec(basename(file))?.[1];
    return readBaseline(markdown, parser, project);
  } catch {
    return unavailableResult('baseline file could not be parsed');
  }
}

const invokedPath = process.argv[1];
if (invokedPath && realpathSync(invokedPath) === realpathSync(fileURLToPath(import.meta.url))) {
  if (process.argv.length !== 3) {
    console.error('usage: revenue-baseline.mjs <baseline-file>');
    process.exit(64);
  }
  console.log(JSON.stringify(await main(process.argv[2])));
}
