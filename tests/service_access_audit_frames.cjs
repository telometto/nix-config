// Run with Node >= 22: service_access_audit_frames.cjs SOURCE_DIR DASHBOARD_JSON
// Execute the pinned datasource and Grafana extraction code. Backend frame
// construction is modeled from its Go sources; this is not a browser test.
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const { stripTypeScriptTypes } = require('node:module');

const [, , sourceDir, dashboardPath] = process.argv;
const dashboard = JSON.parse(fs.readFileSync(dashboardPath, 'utf8'));
const read = name => fs.readFileSync(path.join(sourceDir, name), 'utf8');
function loadFunctions(name, bindings, exports) {
  const ts = read(name).replace(/^import\b[\s\S]*?;\s*/gm, '');
  const js = stripTypeScriptTypes(ts, { mode: 'strip' }).replace(/\bexport\s+/g, '');
  return new Function(...Object.keys(bindings), `${js}\nreturn {${exports.join(',')}};`)(...Object.values(bindings));
}
const FieldType = { time: 'time', number: 'number', string: 'string', other: 'other' };
const QueryType = { Instant: 'instant' };
const FrameField = { Labels: 'labels', Line: 'Line', DetectedLevel: 'detected_level' };
const annotationRef = read('transformer-types.ts').match(/ANNOTATIONS_REF_ID = '([^']+)'/)[1];
const frameUtils = loadFunctions('frameUtils.ts', { FieldType, QueryType }, ['getQueryMap', 'groupFrames', 'setFrameMeta', 'dataFrameHasError']);
const { getStreamFields } = loadFunctions('labelField.ts', { FieldType, FrameField }, ['getStreamFields']);
const { addLevelField } = loadFunctions('levelField.ts', {
  FieldType, FrameField, extractLevelFromLabels: () => undefined,
}, ['addLevelField']);
const { processStreamsFrames } = loadFunctions('streamFrameProcessor.ts', {
  ...frameUtils, getStreamFields, addLevelField, ANNOTATIONS_REF_ID: annotationRef,
  // Provisioning has no derived fields, log-level rules or packJson setting.
  getDerivedFields: () => [], getHighlighterExpressionsFromQuery: () => [],
  shouldPackLabelsToLine: () => false, packLabelsToLine: frame => frame,
}, ['processStreamsFrames']);
const noMetricFrames = frames => { assert.equal(frames.length, 0); return []; };
const { transformBackendResult } = loadFunctions('transformBackendResult.ts', {
  ...frameUtils, isDataFrame: frame => Array.isArray(frame.fields), processStreamsFrames,
  processHistogramFrames: noMetricFrames, processMetricInstantFrames: noMetricFrames,
  processMetricRangeFrames: noMetricFrames, improveError: error => error,
}, ['transformBackendResult']);
const { addExtractedFields } = loadFunctions('grafana-extract.ts', {
  DataTransformerID: { extractFields: 'extractFields' }, FieldType,
  FieldExtractorID: { JSON: 'json', Auto: 'auto' },
  // Only primitives and unique field names occur in these frames. The JSON
  // parser is unused for objects, which is how the Go backend returns labels.
  isString: value => typeof value === 'string',
  getFieldTypeFromValue: value => typeof value === 'string' ? FieldType.string : typeof value === 'number' ? FieldType.number : FieldType.other,
  findField: (frame, name) => frame.fields.find(field => field.name === name),
  fieldExtractors: { getIfExists: format => format === 'json' ? { getParser: () => JSON.parse } : undefined },
  get: () => { throw new Error('JSONPath not configured in this fixture'); },
}, ['addExtractedFields']);

// An instant query containing a LogsQL stats pipe still uses raw log frames.
assert.match(read('datasource.go'), /case QueryTypeStats:[\s\S]*?parseStatsResponse\(r, q\)[\s\S]*?default:\s*return parseInstantResponse\(newLogReader\(r\)\)/);
const constants = Object.fromEntries([...read('response.go').matchAll(/\b(g\w+Field)\s*=\s*"([^"]+)"/g)].map(m => [m[1], m[2]]));
const response = read('response_logs.go');
const frameVars = response.match(/frame := data.NewFrame\("", ([^)]+)\)/)[1].split(',').map(s => s.trim());
const fieldNames = frameVars.map(variable => constants[response.match(new RegExp(`${variable}\\.Name = (\\w+)`))[1]]);
assert.deepEqual(fieldNames, ['Time', 'Line', 'id', 'labels', 'streams', 'streamId']);
assert(read('log_reader.go').includes('value.Del(timeField)'));
assert(read('log_reader.go').includes('value.Del(messageField)'));

const fixtures = [
  {
    panel: 2,
    rows: [
      { _time: '2026-12-10T00:00:00Z', service: 'immich@file', identity: 'unknown', source_ip: '198.51.100.9', first_seen: '2026-12-10T12:00:00Z', last_seen: '2026-12-10T12:00:02Z', requests: '2', failures: '1' },
      { _time: '2026-12-11T00:00:00Z', service: 'api@internal', identity: 'unknown', source_ip: '127.0.0.1', first_seen: '2026-12-11T12:00:00Z', last_seen: '2026-12-11T12:00:00Z', requests: '1', failures: '0' },
    ],
  },
  {
    panel: 3,
    rows: [
      { _time: '2026-12-10T12:00:00Z', event_id: 'a'.repeat(64), service: 'immich@file', identity: 'unknown', source_ip: '198.51.100.9', method: 'GET', path: '/photo', status: '200', authorization_result: 'unobserved' },
      { _time: '2026-12-10T12:00:01Z', event_id: 'b'.repeat(64), service: 'api@internal', identity: 'unknown', source_ip: '127.0.0.1', method: 'GET', path: '/', status: '403', authorization_result: 'unobserved' },
    ],
  },
  {
    panel: 4,
    rows: [
      { _time: '2026-12-11T12:00:01Z', event_id: 'c'.repeat(64), event: 'archive_watermark', host: 'blizzard' },
      { _time: '2026-12-10T12:00:00Z', event_id: 'd'.repeat(64), event: 'archive_gap', host: 'blizzard' },
    ],
  },
];
for (const fixture of fixtures) {
  const panel = dashboard.panels.find(panel => panel.id === fixture.panel);
  const target = panel.targets[0];
  assert.equal(target.queryType, 'instant');
  assert.equal(target.refId, 'A');
  const columns = { Time: [], Line: [], id: [], labels: [], streams: [], streamId: [] };
  for (const [i, row] of fixture.rows.entries()) {
    const { _time, _msg = '', ...labels } = row;
    columns.Time.push(Date.parse(_time)); columns.Line.push(_msg);
    columns.id.push(String(i)); columns.labels.push(labels);
    columns.streams.push(null); columns.streamId.push('');
  }
  const frame = {
    refId: target.refId, length: fixture.rows.length,
    fields: fieldNames.map(name => ({ name, type: name === 'Time' ? FieldType.time : ['labels', 'streams'].includes(name) ? FieldType.other : FieldType.string, config: {}, values: columns[name] })),
  };
  const request = { targets: [target], panelPluginId: 'table', range: { from: new Date('2026-12-10'), to: new Date('2026-12-12') } };
  const transformed = transformBackendResult({ data: [frame] }, request, [], [], value => value);
  let [table] = transformed.data;
  for (const transform of panel.transformations ?? []) {
    assert.equal(transform.id, 'extractFields');
    table = addExtractedFields(table, transform.options);
  }
  const fields = new Map(table.fields.map(field => [field.name, field.values]));
  assert.deepEqual(fields.get('Time'), columns.Time, 'preserve occurrence/day time and row order');
  for (const [i, row] of fixture.rows.entries()) {
    for (const [name, value] of Object.entries(row)) {
      if (name !== '_time') assert.equal(fields.get(name)?.[i], value, `panel ${panel.id}: missing or changed ${name}`);
    }
  }
  for (const name of ['Line', 'id', 'labels', 'streams', 'streamId', 'detected_level']) assert(!fields.has(name), `hide transport column ${name}`);
  assert.equal(panel.options.sortBy.length, 0, 'keep the backend query row order');
  if (panel.id === 2) {
    const link = panel.fieldConfig.overrides.find(override => override.matcher.id === 'byName' && override.matcher.options === 'service').properties.find(property => property.id === 'links').value[0];
    assert(fields.has('service'), 'service link matcher must match a table column');
    for (const name of ['identity', 'source_ip']) {
      assert(fields.has(name), `data link needs ${name} in the same row`);
      assert(link.url.includes(`${'\${__data.fields.'}${name}:percentencode}`));
    }
    assert(link.url.includes('from=${__from}&to=${__to}'), 'drill-down preserves the selected range');
  }
  console.log(`Panel ${panel.id}: ${[...fields.keys()].join(', ')}; values and row order passed`);
}
